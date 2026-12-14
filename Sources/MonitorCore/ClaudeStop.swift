import CryptoKit
import Foundation

public enum ClaudeLifecycleEvent: String, CaseIterable, Sendable {
    case sessionStart = "SessionStart"
    case promptSubmit = "UserPromptSubmit"
    case stop = "Stop"
    case interrupt = "Interrupt"
    case stopFailure = "StopFailure"
    case sessionEnd = "SessionEnd"
    case permissionRequest = "PermissionRequest"
    case elicitation = "Elicitation"
    case elicitationResult = "ElicitationResult"
    case toolSucceeded = "PostToolUse"
    case toolFailed = "PostToolUseFailure"

    var state: AgentSessionState {
        switch self {
        case .sessionStart: .opened
        case .promptSubmit: .running
        case .stop: .responseReady
        case .interrupt: .interrupted
        case .stopFailure: .failed
        case .sessionEnd: .ended
        case .permissionRequest, .elicitation: .waiting
        case .elicitationResult, .toolSucceeded, .toolFailed: .running
        }
    }

    /// Yalnızca bekleyen bir kararı kapatan olaylar.
    var resolvesWaiting: Bool {
        switch self {
        case .elicitationResult, .toolSucceeded, .toolFailed: true
        default: false
        }
    }
}

public struct ClaudeSessionEvent: Sendable {
    public let kind: ClaudeLifecycleEvent
    public let sessionID: UUID
    public let cwd: String
    public let surface: AgentSurface
    public let observedAt: Date
    public let stop: ClaudeStop?
    let tool: String?

    public static func decode(_ data: Data, entrypoint: String? = nil, now: Date = .now) throws -> Self? {
        let payload = try JSONDecoder().decode(ClaudeHookPayload.self, from: data)
        guard let kind = ClaudeLifecycleEvent(rawValue: payload.hookEventName) else { return nil }
        if kind == .sessionStart && payload.source == "compact" { return nil }
        guard let sessionID = payload.sessionID, let cwd = payload.cwd, cwd.hasPrefix("/") else {
            throw MonitorError("Claude olayı geçerli bir oturum kimliği ve çalışma klasörü içermiyor.")
        }

        let canonicalCWD = URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path
        let surface = AgentSurface(claudeEntrypoint: entrypoint)
        let stop = kind == .stop
            ? ClaudeStop(payload: payload, cwd: canonicalCWD, sessionID: sessionID, receivedAt: now, surface: surface)
            : nil
        return Self(
            kind: kind, sessionID: sessionID, cwd: canonicalCWD,
            surface: surface, observedAt: now, stop: stop,
            tool: kind == .elicitation || kind == .elicitationResult ? "Elicitation" : payload.toolName
        )
    }
}

private struct ClaudeHookPayload: Decodable {
    let hookEventName: String
    let sessionID: UUID?
    let cwd: String?
    let transcriptPath: String?
    let lastAssistantMessage: String?
    let source: String?
    let toolName: String?

    enum CodingKeys: String, CodingKey {
        case cwd, source
        case hookEventName = "hook_event_name"
        case sessionID = "session_id"
        case transcriptPath = "transcript_path"
        case lastAssistantMessage = "last_assistant_message"
        case toolName = "tool_name"
    }
}

public struct ClaudeStop: Sendable {
    public let id: String
    public let sessionID: UUID
    public let cwd: String
    public let receivedAt: Date
    public let surface: AgentSurface

    public static func decode(_ data: Data, now: Date = .now) throws -> ClaudeStop? {
        try ClaudeSessionEvent.decode(data, now: now)?.stop
    }

    init(id: String, sessionID: UUID, cwd: String, receivedAt: Date, surface: AgentSurface) {
        self.id = id
        self.sessionID = sessionID
        self.cwd = cwd
        self.receivedAt = receivedAt
        self.surface = surface
    }

    fileprivate init(payload: ClaudeHookPayload, cwd: String, sessionID: UUID, receivedAt: Date, surface: AgentSurface) {
        let turn = payload.transcriptPath.flatMap { Self.lastUserTurn(in: $0, sessionID: sessionID) }
        let key = [sessionID.uuidString, turn ?? "", payload.lastAssistantMessage ?? ""].joined(separator: "|")
        let id = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        self.init(id: id, sessionID: sessionID, cwd: cwd, receivedAt: receivedAt, surface: surface)
    }

    private static func lastUserTurn(in path: String, sessionID: UUID) -> String? {
        let url = URL(fileURLWithPath: path)
        guard path.hasPrefix("/"), url.pathExtension == "jsonl",
              UUID(uuidString: url.deletingPathExtension().lastPathComponent) == sessionID,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        guard let end = try? handle.seekToEnd() else { return nil }
        let limit: UInt64 = 4_194_304
        let start = end > limit ? end - limit : 0
        guard (try? handle.seek(toOffset: start)) != nil,
              let data = try? handle.read(upToCount: Int(end - start)) else { return nil }
        let lines = data.split(separator: 10).dropFirst(start == 0 ? 0 : 1)
        for line in lines.reversed() {
            guard let row = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  row["type"] as? String == "user",
                  row["isSidechain"] as? Bool != true,
                  row["isMeta"] as? Bool != true,
                  row["toolUseResult"] == nil,
                  let uuid = row["uuid"] as? String,
                  let message = row["message"] as? [String: Any] else { continue }
            if message["content"] is String { return uuid }
            if let blocks = message["content"] as? [[String: Any]],
               blocks.contains(where: { ["text", "image", "document"].contains($0["type"] as? String ?? "") }),
               !blocks.contains(where: { $0["type"] as? String == "tool_result" }) {
                return uuid
            }
        }
        return nil
    }

    public var projectName: String { ProjectContext.label(for: cwd) }

    public var vscodeURL: URL? { Self.vscodeURL(sessionID: sessionID.uuidString) }

    /// `prompt` mesaj kutusuna yazılır, gönderilmez. Uzantı, sohbet zaten açıksa metni uygulamaz.
    public static func vscodeURL(sessionID: String, prompt: String? = nil) -> URL? {
        var parts = URLComponents()
        parts.scheme = "vscode"
        parts.host = "anthropic.claude-code"
        parts.path = "/open"
        parts.queryItems = [URLQueryItem(name: "session", value: sessionID.lowercased())]
            + (prompt.map { [URLQueryItem(name: "prompt", value: $0)] } ?? [])
        // URLComponents artı işaretini kodlamaz. Uzantı onu boşluk sanabilir.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }
}

public struct MonitorError: LocalizedError, Sendable {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

public struct MonitorOptions: Sendable {
    public let dataDirectory: URL
    public let usesCustomDataDirectory: Bool
    public let claudeExecutable: String?
    public let codexExecutable: String?
    public let codexSocket: String?

    public init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        func value(_ option: String) -> String? {
            guard let index = arguments.firstIndex(of: option), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }

        let home = FileManager.default.homeDirectoryForCurrentUser
        let customDirectory = value("--data-dir")
        usesCustomDataDirectory = customDirectory != nil
        dataDirectory = customDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appending(path: "Library/Application Support/Agent Monitor", directoryHint: .isDirectory)
        claudeExecutable = value("--claude-cli")
        codexExecutable = value("--codex-cli")
        codexSocket = value("--codex-socket")
    }
}
