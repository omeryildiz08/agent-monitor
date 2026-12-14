import Foundation
import GRDB

public enum ReviewState: String, Codable, Sendable {
    case sending, queued, visible, started, completed, failed, unknown
}

public struct Activity: Identifiable, Sendable {
    public let stop: ClaudeStop
    public let review: StoredReview?
    public var id: String { stop.id }
}

public struct StoredReview: Codable, FetchableRecord, PersistableRecord, Sendable {
    public static let databaseTableName = "reviews"
    public let stopID: String
    public let targetID: String
    public let newThread: Bool
    public let repository: String
    public let branch: String
    public let scope: ReviewScope
    public let createdAt: Date
    public var state: ReviewState
    public var receiptID: String?
    public var turnID: String?
    public var issue: String?
    public var reference: String { String(stopID.prefix(12)) }
    public var targetThreadID: UUID? { UUID(uuidString: targetID) }
}

public final class MonitorStore: Sendable {
    private let db: DatabaseQueue

    public init(directory: URL) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        var configuration = Configuration()
        configuration.busyMode = .timeout(3)
        db = try DatabaseQueue(path: directory.appending(path: "monitor.sqlite").path, configuration: configuration)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("stop-and-review") { db in
            try db.create(table: "stops") { table in
                table.primaryKey("id", .text)
                table.column("sessionID", .text).notNull()
                table.column("cwd", .text).notNull()
                table.column("receivedAt", .datetime).notNull().indexed()
                table.column("notifiedAt", .datetime)
            }
            try db.create(table: "reviews") { table in
                table.primaryKey("stopID", .text).references("stops", onDelete: .cascade)
                table.column("targetID", .text).notNull()
                table.column("repository", .text).notNull()
                table.column("branch", .text).notNull()
                table.column("scope", .text).notNull()
                table.column("createdAt", .datetime).notNull()
                table.column("state", .text).notNull()
                table.column("receiptID", .text)
                table.column("issue", .text)
            }
        }
        migrator.registerMigration("agent-sessions") { db in
            try db.alter(table: "stops") { table in
                table.add(column: "surface", .text).notNull().defaults(to: AgentSurface.vscode.rawValue)
            }
            try db.create(table: "agentSessions") { table in
                table.column("provider", .text).notNull()
                table.column("nativeID", .text).notNull()
                table.column("surface", .text).notNull()
                table.column("cwd", .text).notNull()
                table.column("state", .text).notNull()
                table.column("observedAt", .datetime).notNull().indexed()
                table.column("lastStopID", .text).references("stops", onDelete: .setNull)
                table.primaryKey(["provider", "nativeID"])
            }
            try db.execute(sql: """
                INSERT INTO agentSessions (provider, nativeID, surface, cwd, state, observedAt, lastStopID)
                SELECT ?, nativeID, surface, cwd, ?, receivedAt, id
                FROM (
                    SELECT lower(sessionID) AS nativeID, surface, cwd, receivedAt, id,
                           row_number() OVER (PARTITION BY lower(sessionID) ORDER BY receivedAt DESC, id DESC) AS position
                    FROM stops
                )
                WHERE position = 1
                """, arguments: [AgentProvider.claude.rawValue, AgentSessionState.responseReady.rawValue])
        }
        migrator.registerMigration("review-destinations") { db in
            try db.alter(table: "reviews") { table in
                table.add(column: "newThread", .boolean).notNull().defaults(to: false)
                table.add(column: "turnID", .text)
            }
        }
        migrator.registerMigration("claude-account-quota") { db in
            try db.create(table: "claudeQuota") { table in
                table.primaryKey("id", .integer)
                table.column("observedAt", .datetime).notNull()
                table.column("snapshot", .blob).notNull()
            }
        }
        migrator.registerMigration("codex-sessions") { db in
            try db.alter(table: "agentSessions") { $0.add(column: "turnID", .text) }
            try db.create(table: "codexCompletions") { table in
                table.primaryKey("id", .text)
                table.column("sessionID", .text).notNull()
                table.column("cwd", .text).notNull()
                table.column("surface", .text).notNull()
                table.column("observedAt", .datetime).notNull()
                table.column("notifiedAt", .datetime)
            }
        }
        try migrator.migrate(db)
    }

    public func recordClaudeQuota(_ quota: AccountQuota) throws {
        guard !quota.windows.isEmpty else { return }
        let bytes = try JSONEncoder().encode(quota)
        try db.write { db in
            try db.execute(sql: """
                INSERT INTO claudeQuota (id, observedAt, snapshot) VALUES (1, ?, ?)
                ON CONFLICT (id) DO UPDATE SET observedAt = excluded.observedAt, snapshot = excluded.snapshot
                WHERE excluded.observedAt >= claudeQuota.observedAt
                """, arguments: [quota.observedAt, bytes])
        }
    }

    public func claudeQuota() throws -> AccountQuota? {
        try db.read { db in
            guard let bytes = try Data.fetchOne(db, sql: "SELECT snapshot FROM claudeQuota WHERE id = 1") else { return nil }
            return try JSONDecoder().decode(AccountQuota.self, from: bytes)
        }
    }

    @discardableResult
    public func ingest(_ event: ClaudeStop) throws -> Bool {
        try db.write { db in
            guard try Self.insertStop(event, in: db) else { return false }
            try Self.recordSession(
                in: db, id: AgentSessionID(provider: .claude, nativeID: event.sessionID.uuidString.lowercased()),
                cwd: event.cwd, surface: event.surface,
                state: .responseReady, observedAt: event.receivedAt, stopID: event.id
            )
            return true
        }
    }

    @discardableResult
    public func ingest(_ event: ClaudeSessionEvent) throws -> Bool {
        if let stop = event.stop { return try ingest(stop) }
        return try db.write { db in
            try Self.recordSession(
                in: db, id: AgentSessionID(provider: .claude, nativeID: event.sessionID.uuidString.lowercased()),
                cwd: event.cwd, surface: event.surface,
                state: event.kind.state, observedAt: event.observedAt, stopID: nil
            )
            return db.changesCount == 1
        }
    }

    @discardableResult
    public func ingest(_ event: CodexSessionEvent) throws -> Bool {
        try db.write { db in
            if let completion = event.completion {
                try db.execute(sql: """
                    INSERT OR IGNORE INTO codexCompletions (id, sessionID, cwd, surface, observedAt) VALUES (?, ?, ?, ?, ?)
                    """, arguments: [
                        completion.id, completion.sessionID, completion.cwd, completion.surface.rawValue, completion.observedAt,
                    ])
                if db.changesCount == 0 {
                    // ⚠️ A Stop continuation may submit another prompt under the same turn ID.
                    let resumed = try Bool.fetchOne(db, sql: """
                        SELECT 1 FROM agentSessions WHERE provider = ? AND nativeID = ? AND state = ? AND turnID = ?
                        """, arguments: [
                            event.sessionID.provider.rawValue, event.sessionID.nativeID, AgentSessionState.running.rawValue, event.turnID,
                        ]) ?? false
                    guard resumed else { return false }
                }
            }
            try Self.recordSession(
                in: db, id: event.sessionID, cwd: event.cwd, surface: event.surface,
                state: event.state, observedAt: event.observedAt, stopID: nil, turnID: event.turnID
            )
            return db.changesCount == 1
        }
    }

    public func unnotifiedCodex() throws -> [CodexCompletion] {
        try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM codexCompletions WHERE notifiedAt IS NULL ORDER BY observedAt LIMIT 20
                """).map(Self.codexCompletion)
        }
    }

    public func codexCompletion(_ id: String) throws -> CodexCompletion? {
        try db.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM codexCompletions WHERE id = ?", arguments: [id])
                .map(Self.codexCompletion)
        }
    }

    public func markCodexNotified(_ id: String) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE codexCompletions SET notifiedAt = ? WHERE id = ?", arguments: [Date.now, id])
        }
    }

    public func sessions() throws -> [AgentSession] {
        try db.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT * FROM agentSessions
                ORDER BY (state = 'ended'), observedAt DESC LIMIT 60
                """)
            return try rows.compactMap { row in
                guard let provider = AgentProvider(rawValue: row["provider"]),
                      let surface = AgentSurface(rawValue: row["surface"]),
                      let state = AgentSessionState(rawValue: row["state"]) else { return nil }
                let stopID: String? = row["lastStopID"]
                let activity = try stopID.flatMap { try Self.activity($0, in: db) }
                return AgentSession(
                    id: AgentSessionID(provider: provider, nativeID: row["nativeID"]), surface: surface,
                    cwd: row["cwd"], state: state, observedAt: row["observedAt"], latestResponse: activity
                )
            }
        }
    }

    public func recent() throws -> [Activity] {
        try db.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM stops ORDER BY receivedAt DESC LIMIT 40")
            return try rows.map { row in
                let stop = try Self.stop(from: row)
                return Activity(stop: stop, review: try StoredReview.fetchOne(db, key: stop.id))
            }
        }
    }

    public func activity(_ id: String) throws -> Activity? {
        try db.read { db in try Self.activity(id, in: db) }
    }

    public func unnotified() throws -> [ClaudeStop] {
        try db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT stops.* FROM stops LEFT JOIN reviews ON reviews.stopID = stops.id
                WHERE notifiedAt IS NULL AND reviews.stopID IS NULL
                ORDER BY receivedAt LIMIT 20
                """).map(Self.stop(from:))
        }
    }

    public func markNotified(_ id: String) throws {
        try db.write { db in
            try db.execute(sql: "UPDATE stops SET notifiedAt = ? WHERE id = ?", arguments: [Date.now, id])
        }
    }

    public func claim(stopID: String, target: UUID?, repo: GitContext, scope: ReviewScope) throws -> StoredReview? {
        try db.write { db in
            let review = StoredReview(
                stopID: stopID, targetID: target?.uuidString.lowercased() ?? "", newThread: target == nil, repository: repo.root,
                branch: repo.branch, scope: scope, createdAt: .now,
                state: .sending, receiptID: nil, turnID: nil, issue: nil
            )
            try review.insert(db, onConflict: .ignore)
            return db.changesCount == 1 ? review : nil
        }
    }

    func assignNewThread(_ stopID: String, threadID: UUID) throws {
        try db.write { db in
            try db.execute(
                sql: "UPDATE reviews SET targetID = ? WHERE stopID = ? AND newThread AND state = ?",
                arguments: [threadID.uuidString.lowercased(), stopID, ReviewState.sending.rawValue]
            )
            guard db.changesCount == 1 else { throw MonitorError("Yeni sohbetin inceleme kaydı etkin değil.") }
        }
    }

    func recordNewTurn(_ stopID: String, turnID: String) throws {
        try db.write { db in
            try db.execute(
                sql: "UPDATE reviews SET turnID = ?, state = ? WHERE stopID = ? AND newThread AND state = ?",
                arguments: [turnID, ReviewState.started.rawValue, stopID, ReviewState.sending.rawValue]
            )
        }
    }

    func finishNewReview(_ stopID: String, state: ReviewState, turnID: String? = nil, issue: String? = nil) throws {
        try db.write { db in
            try db.execute(sql: """
                UPDATE reviews SET state = ?, turnID = COALESCE(?, turnID), issue = ?
                WHERE stopID = ? AND newThread AND state IN (?, ?)
                """, arguments: [
                    state.rawValue, turnID, issue, stopID, ReviewState.sending.rawValue, ReviewState.started.rawValue,
                ])
        }
    }

    public func finish(_ stopID: String, receipt: UUID?, issue: String? = nil) throws {
        try db.write { db in
            try db.execute(
                sql: "UPDATE reviews SET state = ?, receiptID = ?, issue = ? WHERE stopID = ? AND state = ?",
                arguments: [
                    receipt == nil ? ReviewState.unknown.rawValue : ReviewState.queued.rawValue,
                    receipt?.uuidString.lowercased(), issue, stopID, ReviewState.sending.rawValue,
                ]
            )
        }
    }

    public func resolveInterruptedSends() throws {
        try db.write { db in
            try db.execute(
                sql: """
                    UPDATE reviews SET state = ? WHERE (state = ? AND createdAt < ?)
                    OR (newThread AND state = ? AND createdAt < ?)
                    """,
                arguments: [
                    ReviewState.unknown.rawValue, ReviewState.sending.rawValue, Date.now.addingTimeInterval(-60),
                    ReviewState.started.rawValue, Date.now.addingTimeInterval(-1_260),
                ]
            )
        }
    }

    public func confirm(_ stopID: String, state: ReviewState) throws {
        let from: [ReviewState]
        switch state {
        case .visible: from = [.queued, .unknown]
        case .started: from = [.visible]
        default: return
        }
        try db.write { db in
            let allowed = from.map(\.rawValue)
            try db.execute(
                sql: """
                    UPDATE reviews SET state = ?, issue = NULL
                    WHERE stopID = ? AND NOT newThread AND state IN (\(databaseQuestionMarks(count: allowed.count)))
                    """,
                arguments: StatementArguments([state.rawValue, stopID] + allowed)
            )
        }
    }

    private static func activity(_ id: String, in db: Database) throws -> Activity? {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM stops WHERE id = ?", arguments: [id]) else {
            return nil
        }
        return Activity(stop: try stop(from: row), review: try StoredReview.fetchOne(db, key: id))
    }

    private static func insertStop(_ event: ClaudeStop, in db: Database) throws -> Bool {
        try db.execute(
            sql: "INSERT OR IGNORE INTO stops (id, sessionID, cwd, receivedAt, surface) VALUES (?, ?, ?, ?, ?)",
            arguments: [event.id, event.sessionID.uuidString, event.cwd, event.receivedAt, event.surface.rawValue]
        )
        return db.changesCount == 1
    }

    private static func recordSession(
        in db: Database, id: AgentSessionID, cwd: String, surface: AgentSurface,
        state: AgentSessionState, observedAt: Date, stopID: String?, turnID: String? = nil
    ) throws {
        try db.execute(sql: """
            INSERT INTO agentSessions (provider, nativeID, surface, cwd, state, observedAt, lastStopID, turnID)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT (provider, nativeID) DO UPDATE SET
                surface = CASE WHEN excluded.surface = 'unknown' THEN agentSessions.surface ELSE excluded.surface END,
                cwd = excluded.cwd, state = excluded.state, observedAt = excluded.observedAt,
                lastStopID = COALESCE(excluded.lastStopID, agentSessions.lastStopID), turnID = excluded.turnID
            WHERE excluded.observedAt >= agentSessions.observedAt
            """, arguments: [
                id.provider.rawValue, id.nativeID, surface.rawValue,
                cwd, state.rawValue, observedAt, stopID, turnID,
            ])
    }

    private static func codexCompletion(from row: Row) -> CodexCompletion {
        CodexCompletion(
            id: row["id"], sessionID: row["sessionID"], cwd: row["cwd"],
            surface: AgentSurface(rawValue: row["surface"]) ?? .unknown, observedAt: row["observedAt"]
        )
    }

    private static func stop(from row: Row) throws -> ClaudeStop {
        guard let session = UUID(uuidString: row["sessionID"]) else {
            throw MonitorError("Veritabanındaki Claude oturum kimliği geçersiz.")
        }
        let surface = AgentSurface(rawValue: row["surface"]) ?? .unknown
        return ClaudeStop(
            id: row["id"], sessionID: session, cwd: row["cwd"], receivedAt: row["receivedAt"], surface: surface
        )
    }
}
