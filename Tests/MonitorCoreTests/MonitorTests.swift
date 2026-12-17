import Foundation
import MonitorCore
import Testing

struct MonitorTests {
    @Test func codexConnectionManagesOnlyItsLocalHooks() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let settings = fixture.root.appending(path: "hooks.json")
        let helper = try fixture.stub(receipt: UUID())
        let connection = CodexHookConfiguration(file: settings, helper: helper, dataDirectory: fixture.data.path)
        let custom = Data(#"{"description":"Kullanıcı hook’u","hooks":{"Stop":[{"hooks":[{"type":"command","command":"/usr/bin/true"}]}]}}"#.utf8)
        try custom.write(to: settings)
        #expect(try connection.status() == .disconnected)
        try connection.setConnected(true)
        #expect(try connection.status() == .installed)
        let installed = try Data(contentsOf: settings)
        try connection.setConnected(true)
        #expect(try Data(contentsOf: settings) == installed)
        try connection.setConnected(false)
        let restored = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? NSDictionary)
        let original = try #require(JSONSerialization.jsonObject(with: custom) as? [AnyHashable: Any])
        #expect(restored.isEqual(to: original))
    }

    @Test func codexTurnIsTrackedApartFromClaudeReviewAndNotifiedOnce() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = try MonitorStore(directory: fixture.data)
        let claude = try #require(try ClaudeStop.decode(fixture.payload(message: "Claude hazır.")))
        try store.ingest(claude)

        func event(_ name: String, seconds: TimeInterval) throws -> CodexSessionEvent {
            let bytes = try JSONSerialization.data(withJSONObject: [
                "hook_event_name": name, "session_id": claude.sessionID.uuidString, "turn_id": "codex-turn",
                "cwd": fixture.repo.path, "prompt": "Saklanmayan istek.",
            ])
            return try #require(try CodexSessionEvent.decode(
                bytes, originator: "codex_vscode", now: claude.receivedAt.addingTimeInterval(seconds)
            ))
        }

        try store.ingest(event("UserPromptSubmit", seconds: 1))
        #expect(try store.sessions().first(where: { $0.id.provider == .codex })?.state == .running)
        try store.ingest(event("Stop", seconds: 2))
        #expect(try !store.ingest(event("Stop", seconds: 3)))
        try store.ingest(event("UserPromptSubmit", seconds: 4))
        try store.ingest(event("Stop", seconds: 5))
        let sessions = try store.sessions()
        let codex = sessions.first(where: { $0.id.provider == .codex })
        #expect(sessions.count == 2)
        #expect(codex?.state == .responseReady)
        #expect(codex?.surface == .vscode)
        #expect(codex?.canPrepareReview == false)
        #expect(sessions.first(where: { $0.id.provider == .claude })?.canPrepareReview == true)
        let events = try store.unnotifiedCodex()
        #expect(events.count == 1)
        let pending = try #require(events.first)
        #expect(try store.codexCompletion(pending.id)?.sessionID == claude.sessionID.uuidString.lowercased())
        try store.markCodexNotified(pending.id)
        #expect(try store.unnotifiedCodex().isEmpty)
    }

    @Test func quotaWindowsKeepProviderDurationsAndLatestClaudeSample() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = try MonitorStore(directory: fixture.data)
        let codex = try CodexClient(options: MonitorOptions(arguments: [
            "--codex-cli", fixture.appServer(existingID: UUID(), newID: UUID()).path,
        ])).accountQuota()
        #expect(codex.windows.map(\.durationMinutes) == [300, 10_080])
        #expect(codex.windows.map(\.remainingPercent) == [72, 25])
        #expect(codex.windows[0].resetsAt == Date(timeIntervalSince1970: 1_900_000_000))

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let input = Data(#"{"rate_limits":{"five_hour":{"used_percentage":38.5,"resets_at":1900000000}},"context_window":{"used_percentage":99}}"#.utf8)
        let claude = try AccountQuota.claude(from: input, observedAt: now)
        #expect(claude.windows.map(\.remainingPercent) == [61.5])
        #expect(claude.windows.map(\.durationMinutes) == [300])
        let noQuota = try AccountQuota.claude(from: Data(#"{"context_window":{"used_percentage":99}}"#.utf8))
        #expect(noQuota.windows.isEmpty)
        try store.recordClaudeQuota(claude)
        try store.recordClaudeQuota(noQuota)
        try store.recordClaudeQuota(AccountQuota.claude(from: input, observedAt: now.addingTimeInterval(-20)))
        #expect(try store.claudeQuota() == claude)
        #expect(!claude.windows[0].hasCurrentValue(at: Date(timeIntervalSince1970: 1_900_000_000)))
    }

    @Test func claudeQuotaConnectionPreservesCustomStatusLine() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let settings = fixture.root.appending(path: "settings.json")
        let helper = try fixture.stub(receipt: UUID())
        let connection = ClaudeHookConfiguration(file: settings, helper: helper)
        #expect(try connection.quotaStatus() == .disconnected)
        try connection.setQuotaEnabled(true)
        #expect(try connection.quotaStatus() == .connected)
        try connection.setQuotaEnabled(false)
        #expect(try connection.quotaStatus() == .disconnected)

        let custom = Data(#"{"statusLine":{"type":"command","command":"echo custom"}}"#.utf8)
        try custom.write(to: settings)
        #expect(try connection.quotaStatus() == .custom)
        #expect(throws: MonitorError.self) { try connection.setQuotaEnabled(true) }
        try connection.setQuotaEnabled(false)
        #expect(try Data(contentsOf: settings) == custom)
    }

    @Test func codexHistoryFiltersTheWorkspaceAndNewReviewStartsOnce() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = try MonitorStore(directory: fixture.data)
        let stop = try #require(try ClaudeStop.decode(fixture.payload(message: "Hazır.")))
        try store.ingest(stop)
        let preview = try GitContext.read(in: fixture.repo.path)
        let existingID = UUID()
        let newID = UUID()
        let executable = try fixture.appServer(existingID: existingID, newID: newID)
        let options = MonitorOptions(arguments: ["--codex-cli", executable.path])
        let client = try CodexClient(options: options)

        let page = try client.threads(repo: preview, cwd: stop.cwd)
        #expect(page.threads.map(\.id) == [existingID])
        #expect(page.threads.first?.title == "Önceki inceleme")
        #expect(page.nextCursor == "older")
        let older = try client.threads(repo: preview, cwd: stop.cwd, cursor: "older")
        #expect(older.threads.isEmpty && older.nextCursor == nil)

        let dispatch = ReviewDispatch(store: store, options: options)
        async let first = dispatch.sendNew(stop: stop, preview: preview, scope: .workingTree)
        async let second = dispatch.sendNew(stop: stop, preview: preview, scope: .workingTree)
        let sends = try await [first, second]
        #expect(sends.count(where: { $0 }) == 1)
        let review = try store.activity(stop.id)?.review
        #expect(review?.newThread == true)
        #expect(review?.targetThreadID == newID)
        #expect(review?.turnID == "review-turn")
        #expect(review?.state == .completed)
        #expect(review?.receiptID == nil)
        #expect(review?.hasReadableResult == true)
        #expect(try client.response(thread: newID, turn: "review-turn") == "A.swift:1 hatalı.")
        #expect(try client.response(thread: newID, turn: "baska-tur") == nil)
        #expect(try String(contentsOf: fixture.repo.appending(path: "calls"), encoding: .utf8) == "start\n")
    }

    @Test func userConnectionPreservesExistingHooksAndRemovesOnlyItsOwn() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let settings = fixture.root.appending(path: "claude/settings.json")
        let helper = try fixture.stub(receipt: UUID())
        let connection = ClaudeHookConfiguration(file: settings, helper: helper)
        #expect(try connection.status() == .disconnected)
        try connection.setConnected(true)
        #expect(try connection.status() == .connected)
        try connection.setConnected(false)

        let existing = Data(#"{"theme":"dark","hooks":{"Stop":[{"hooks":[{"type":"command","command":"/usr/bin/true"}]}]}}"#.utf8)
        try existing.write(to: settings)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: settings.path)
        try connection.setConnected(true)
        let connected = try Data(contentsOf: settings)
        let mode = try FileManager.default.attributesOfItem(atPath: settings.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        try connection.setConnected(true)
        #expect(try Data(contentsOf: settings) == connected)
        try connection.setConnected(false)
        let restored = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: settings)) as? NSDictionary)
        let original = try #require(JSONSerialization.jsonObject(with: existing) as? [AnyHashable: Any])
        #expect(restored.isEqual(to: original))

        // Onay hook’larından önce kurulan bağlantı güncelleme ister.
        var older = try #require(JSONSerialization.jsonObject(with: connected) as? [String: Any])
        var hooks = try #require(older["hooks"] as? [String: Any])
        #expect(hooks["PermissionRequest"] != nil && hooks["PostToolUse"] != nil)
        hooks["PermissionRequest"] = nil
        older["hooks"] = hooks
        try JSONSerialization.data(withJSONObject: older).write(to: settings)
        #expect(try connection.status() == .needsUpdate)
        try connection.setConnected(true)
        #expect(try connection.status() == .connected)

        let malformed = Data("{ invalid".utf8)
        try malformed.write(to: settings)
        #expect(throws: MonitorError.self) { try connection.setConnected(true) }
        #expect(try Data(contentsOf: settings) == malformed)
    }

    @Test func threeClaudeSessionsRemainIndependentAcrossTwoProjects() throws {
        let first = try Fixture()
        defer { first.remove() }
        let second = try Fixture()
        defer { second.remove() }
        let store = try MonitorStore(directory: first.data)
        let extraSession = UUID()
        let time = Date(timeIntervalSince1970: 1_700_000_000)

        func event(_ kind: String, _ id: UUID, _ repo: URL, _ entrypoint: String, _ timeOffset: Double) throws -> ClaudeSessionEvent {
            let payload = try JSONSerialization.data(withJSONObject: [
                "hook_event_name": kind, "session_id": id.uuidString, "cwd": repo.path,
                "last_assistant_message": "Hazır.",
            ])
            return try #require(try ClaudeSessionEvent.decode(payload, entrypoint: entrypoint, now: time + timeOffset))
        }

        try store.ingest(event("SessionStart", first.session, first.repo, "claude-vscode", 0))
        try store.ingest(event("SessionStart", extraSession, first.repo, "cli", 1))
        try store.ingest(event("UserPromptSubmit", extraSession, first.repo, "cli", 1.5))
        try store.ingest(event("UserPromptSubmit", second.session, second.repo, "claude-vscode", 2))
        let completed = try event("Stop", first.session, first.repo, "claude-vscode", 3)
        try store.ingest(completed)
        try store.ingest(event("UserPromptSubmit", first.session, first.repo, "claude-vscode", 4))
        #expect(try !store.ingest(completed))
        try store.ingest(event("SessionEnd", extraSession, first.repo, "sdk-cli", 5))
        try store.ingest(event("Interrupt", second.session, second.repo, "claude-vscode", 6))
        #expect(try !store.ingest(event("SessionStart", second.session, second.repo, "claude-vscode", 1)))

        let sessions = try store.sessions()
        #expect(sessions.count == 3)
        #expect(Set(sessions.map(\.cwd)).count == 2)
        let byID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id.nativeID, $0) })
        let vscode = byID[first.session.uuidString.lowercased()]
        #expect(vscode?.state == .running)
        #expect(vscode?.latestResponse?.stop.id == completed.stop?.id)
        let terminal = byID[extraSession.uuidString.lowercased()]
        #expect(terminal?.state == .ended)
        #expect(terminal?.surface == .terminal)
        #expect(byID[second.session.uuidString.lowercased()]?.state == .interrupted)
        #expect(try store.unnotified().count == 1)
    }

    @Test func stopFromHelperDeduplicatesByTurnWithoutStoringResponse() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let text = "Özel yanıt içeriği"
        let firstPayload = try fixture.payload(message: text)
        let first = try #require(try ClaudeStop.decode(firstPayload))
        let store = try MonitorStore(directory: fixture.data)
        #expect(try store.ingest(first))
        #expect(try !MonitorStore(directory: fixture.data).ingest(first))
        let second = try #require(try ClaudeStop.decode(fixture.payload(message: text)))
        #expect(first.id != second.id)
        #expect(try store.ingest(second))
        #expect(try store.recent().count == 2)
        #expect(try store.unnotified().count == 2)
        try store.markNotified(first.id)
        #expect(try store.unnotified().map(\.id) == [second.id])
        let serialized = try Data(contentsOf: fixture.data.appending(path: "monitor.sqlite"))
        #expect(serialized.range(of: Data(text.utf8)) == nil)
        #expect(first.vscodeURL?.absoluteString == "vscode://anthropic.claude-code/open?session=\(fixture.session.uuidString.lowercased())")
        #expect(try ClaudeStop.decode(Data(#"{"hook_event_name":"SubagentStop"}"#.utf8)) == nil)
    }

    @Test func sendingConcurrentlyUsesOneClaimAndSeparatesDeliveryFromStart() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = try MonitorStore(directory: fixture.data)
        let event = try #require(try ClaudeStop.decode(fixture.payload(message: "Bitti.")))
        try store.ingest(event)
        let stub = try fixture.stub(receipt: UUID())
        let preview = try GitContext.read(in: fixture.repo.path)
        let dispatch = ReviewDispatch(store: store, options: MonitorOptions(arguments: ["--codex-cli", stub.path]))
        let target = UUID()
        let sends = try await withThrowingTaskGroup(of: Bool.self, returning: [Bool].self) { group in
            for _ in 0..<8 {
                group.addTask { try dispatch.send(stop: event, target: target, preview: preview, scope: .workingTree) }
            }
            var results = [Bool]()
            for try await sent in group { results.append(sent) }
            return results
        }
        #expect(sends.count(where: { $0 }) == 1)
        #expect(try String(contentsOf: fixture.repo.appending(path: "calls"), encoding: .utf8) == "call\n")
        #expect(try store.activity(event.id)?.review?.state == .queued)
        try store.confirm(event.id, state: .started)
        #expect(try store.activity(event.id)?.review?.state == .queued)
        try store.confirm(event.id, state: .visible)
        #expect(try store.activity(event.id)?.review?.state == .visible)
        try store.confirm(event.id, state: .started)
        #expect(try store.activity(event.id)?.review?.state == .started)
    }

    @Test func staleGitPreviewAndAmbiguousReceiptDoNotCreateDuplicateRequests() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = try MonitorStore(directory: fixture.data)
        let event = try #require(try ClaudeStop.decode(fixture.payload(message: "Tamam.")))
        try store.ingest(event)
        let stub = try fixture.stub(receipt: UUID(), replyThread: UUID())
        let dispatch = ReviewDispatch(store: store, options: MonitorOptions(arguments: ["--codex-cli", stub.path]))
        let preview = try GitContext.read(in: fixture.repo.path)
        try fixture.git("symbolic-ref", "HEAD", "refs/heads/other")
        let target = UUID()
        #expect(throws: MonitorError.self) {
            try dispatch.send(stop: event, target: target, preview: preview, scope: .workingTree)
        }
        #expect(try store.activity(event.id)?.review == nil)
        let current = try GitContext.read(in: fixture.repo.path)
        #expect(try dispatch.send(stop: event, target: target, preview: current, scope: .workingTree))
        #expect(try !dispatch.send(stop: event, target: target, preview: current, scope: .workingTree))
        #expect(try store.activity(event.id)?.review?.state == .unknown)
        #expect(try String(contentsOf: fixture.repo.appending(path: "calls"), encoding: .utf8) == "call\n")
    }

    @Test func claudeQuotaIsReadWithoutTerminalStatusLine() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let cli = try fixture.claude(fork: UUID())
        let quota = try ClaudeClient(options: MonitorOptions(arguments: ["--claude-cli", cli.path])).accountQuota()
        #expect(quota.windows.map(\.durationMinutes) == [300, 10_080])
        #expect(quota.windows.map(\.remainingPercent) == [80, 0])
        let reset = try #require(quota.windows[0].resetsAt)
        #expect(abs(reset.timeIntervalSince1970 - 1_900_000_000.5) < 0.01)
        let store = try MonitorStore(directory: fixture.data)
        try store.recordClaudeQuota(quota)
        #expect(try store.claudeQuota()?.windows.count == 2)

        let outdated = try fixture.claude(fork: UUID(), mode: "outdated")
        #expect(throws: MonitorError.self) {
            try ClaudeClient(options: MonitorOptions(arguments: ["--claude-cli", outdated.path])).accountQuota()
        }
    }

    @Test func dismissedSessionsStayHiddenUntilTheyNeedTheUserAgain() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = try MonitorStore(directory: fixture.data)
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        let other = UUID()
        func send(_ kind: String, _ id: UUID, _ offset: Double, tool: String? = nil) throws {
            try store.ingest(fixture.claudeEvent(kind, id, at: time + offset, tool: tool))
        }
        func visible() throws -> Set<String> { Set(try store.sessions().map(\.id.nativeID)) }
        let first = fixture.session.uuidString.lowercased()
        let second = other.uuidString.lowercased()

        try send("UserPromptSubmit", fixture.session, 0)
        try send("Stop", fixture.session, 1)
        try send("UserPromptSubmit", other, 2)
        let session = try #require(try store.sessions().first(where: { $0.id.nativeID == first }))
        try store.dismiss(session.id)
        #expect(try visible() == [second])
        try send("SessionEnd", fixture.session, 3)
        try send("SessionStart", fixture.session, 4)
        #expect(try visible() == [second])
        try send("UserPromptSubmit", fixture.session, 5)
        #expect(try visible() == [first, second])

        try send("SessionEnd", other, 6)
        try store.dismissEnded()
        #expect(try visible() == [first])
        try store.dismiss(session.id)
        try send("PermissionRequest", fixture.session, 7, tool: "Bash")
        #expect(try visible() == [first])
    }

    @Test func dismissedOrUnusedSessionsReturnOnlyForTheUser() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = try MonitorStore(directory: fixture.data)
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        let unused = UUID()
        func claude(_ kind: String, _ id: UUID, _ offset: Double, tool: String? = nil) throws {
            try store.ingest(fixture.claudeEvent(kind, id, at: time + offset, tool: tool))
        }
        func codex(_ kind: String, _ offset: Double, transcript: String? = nil) throws {
            var payload: [String: Any] = [
                "hook_event_name": kind, "session_id": fixture.session.uuidString, "turn_id": "turn-\(offset)",
                "cwd": fixture.repo.path, "tool_name": "Bash", "source": "resume",
            ]
            payload["transcript_path"] = transcript
            try store.ingest(#require(try CodexSessionEvent.decode(JSONSerialization.data(withJSONObject: payload), now: time + offset)))
        }
        func visible() throws -> [String] { try store.sessions().map { "\($0.id.provider.rawValue):\($0.state.rawValue)" } }

        // Açılıp mesaj almadan kapanan sohbet yer kaplamaz.
        try claude("SessionStart", unused, 0)
        try claude("SessionEnd", unused, 1)
        try codex("SessionStart", 0)
        #expect(try visible().isEmpty)

        let auto = fixture.root.appending(path: "auto.jsonl")
        try Data(#"{"payload":{"approvals_reviewer":"auto_review"}}"#.utf8).write(to: auto)
        try codex("UserPromptSubmit", 2)
        try codex("Stop", 3)
        #expect(try visible() == ["codex:responseReady"])
        try store.dismiss(#require(try store.sessions().first).id)

        // Kullanıcıya ihtiyaç duymayan hiçbir olay kaldırılan satırı geri getirmez.
        try codex("SessionStart", 4)
        try codex("PostToolUse", 5)
        try codex("PermissionRequest", 6, transcript: auto.path)
        try codex("Interrupt", 7)
        try codex("Stop", 8)
        try codex("SessionEnd", 9)
        #expect(try visible().isEmpty)
        // Gerçek bir onay isteği veya yeni mesaj geri getirir.
        try codex("PermissionRequest", 10)
        #expect(try visible() == ["codex:waiting"])
        try codex("Stop", 11)
        try store.dismiss(#require(try store.sessions().first).id)
        try codex("UserPromptSubmit", 12)
        #expect(try visible() == ["codex:running"])
    }

    @Test func claudeDecisionIsNotifiedOnceAndClosedByItsOwnTool() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = try MonitorStore(directory: fixture.data)
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        func send(_ kind: String, _ offset: Double, tool: String? = nil) throws -> Bool {
            try store.ingest(fixture.claudeEvent(kind, fixture.session, at: time + offset, tool: tool))
        }
        func current() throws -> AgentSession { try #require(try store.sessions().first) }

        _ = try send("UserPromptSubmit", 0)
        #expect(try !send("PostToolUse", 1, tool: "Read"))
        _ = try send("PermissionRequest", 2, tool: "Bash")
        #expect(try current().state == .waiting)
        #expect(try current().needsAttention)
        #expect(try current().waitingMessage == "Bash için iznini bekliyor")
        let pending = try #require(try store.unnotifiedWaiting().first)
        try store.markWaitingNotified(pending)
        #expect(try store.unnotifiedWaiting().isEmpty)

        #expect(try !send("PostToolUse", 3, tool: "Read"))
        #expect(try current().state == .waiting)
        #expect(try send("PostToolUse", 4, tool: "Bash"))
        #expect(try current().state == .running)
        #expect(try current().waitingMessage == nil)

        _ = try send("PermissionRequest", 5, tool: "AskUserQuestion")
        #expect(try store.unnotifiedWaiting().map(\.waitingMessage) == ["Sana bir soru sordu"])
        // Eski bildirimin işaretlenmesi yeni isteği susturmaz.
        try store.markWaitingNotified(pending)
        #expect(try store.unnotifiedWaiting().count == 1)
        _ = try send("Stop", 6)
        #expect(try store.unnotifiedWaiting().isEmpty)
        #expect(try !send("PostToolUse", 7, tool: "AskUserQuestion"))
        #expect(try current().state == .responseReady)

        _ = try send("Elicitation", 8)
        #expect(try current().state == .waiting)
        #expect(try send("ElicitationResult", 9))
        #expect(try current().state == .running)
        let serialized = try Data(contentsOf: fixture.data.appending(path: "monitor.sqlite"))
        #expect(serialized.range(of: Data("gizli-komut".utf8)) == nil)
    }

    @Test func codexApprovalWaitsAndDeniedTurnStillFinishes() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = try MonitorStore(directory: fixture.data)
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        func send(_ kind: String, _ offset: Double) throws {
            let bytes = try JSONSerialization.data(withJSONObject: [
                "hook_event_name": kind, "session_id": fixture.session.uuidString, "turn_id": "turn",
                "cwd": fixture.repo.path, "tool_name": "apply_patch", "tool_input": ["command": "gizli-komut"],
            ])
            try store.ingest(#require(try CodexSessionEvent.decode(bytes, now: time + offset)))
        }
        func state() throws -> AgentSessionState? { try store.sessions().first?.state }

        #expect(try store.lastEvent(from: .codex) == nil)
        try send("UserPromptSubmit", 0)
        try send("PermissionRequest", 1)
        #expect(try state() == .waiting)
        #expect(try store.unnotifiedWaiting().first?.id.provider == .codex)
        try send("PostToolUse", 2)
        #expect(try state() == .running)
        try send("Stop", 3)
        // Aynı turda süren işte reddedilen onay, ikinci Stop’u engellemez.
        try send("UserPromptSubmit", 4)
        try send("PermissionRequest", 5)
        try send("Stop", 6)
        #expect(try state() == .responseReady)
        #expect(try store.unnotifiedCodex().count == 1)
        // Satır kaldırılsa da Codex’in bağlı olduğu bilinir.
        try store.dismiss(#require(try store.sessions().first).id)
        #expect(try store.sessions().isEmpty)
        #expect(try store.lastEvent(from: .codex) == time + 6)
        #expect(try store.lastEvent(from: .claude) == nil)
    }

    @Test func codexAutoReviewIsNotReportedAsWaitingForTheUser() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = try MonitorStore(directory: fixture.data)
        let transcript = fixture.root.appending(path: "rollout.jsonl")
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        func write(_ reviewers: [String], padding: Int = 0) throws {
            var text = ""
            for reviewer in reviewers {
                text += #"{"type":"turn_context","payload":{"approval_policy":"on-request","approvals_reviewer":"\#(reviewer)"}}"# + "\n"
            }
            // Araç çıktısındaki kaçışlı metin ayar sayılmaz.
            text += #"{"type":"response_item","payload":{"output":"{\"approvals_reviewer\":\"user\"}"}}"# + "\n"
            text += String(repeating: #"{"type":"event_msg","payload":{"text":"uzun çıktı"}}"# + "\n", count: padding)
            try Data(text.utf8).write(to: transcript)
        }
        func send(_ kind: String, _ offset: Double, transcript path: String? = nil) throws -> CodexSessionEvent {
            var payload: [String: Any] = [
                "hook_event_name": kind, "session_id": fixture.session.uuidString, "turn_id": "turn",
                "cwd": fixture.repo.path, "tool_name": "Bash",
            ]
            payload["transcript_path"] = path ?? transcript.path
            let event = try #require(try CodexSessionEvent.decode(JSONSerialization.data(withJSONObject: payload), now: time + offset))
            try store.ingest(event)
            return event
        }
        func state() throws -> AgentSessionState? { try store.sessions().first?.state }

        _ = try send("UserPromptSubmit", 0)
        // Approve for me: Codex’in otomatik incelemesi karar verir.
        try write(["user", "auto_review"], padding: 30_000)
        let automatic = try send("PermissionRequest", 1)
        #expect(automatic.isPermissionRequest)
        #expect(try state() == .running)
        #expect(try store.unnotifiedWaiting().isEmpty)
        // Uzun komut sürerken bile oturum hareketli sayılır.
        #expect(try store.unnotifiedStalled(at: time + 1 + AgentSession.stallInterval - 1).isEmpty)

        // Ayar sohbet sırasında kullanıcıya döndü.
        try write(["auto_review", "user"])
        _ = try send("PermissionRequest", 2)
        #expect(try state() == .waiting)
        #expect(try store.unnotifiedWaiting().count == 1)
        _ = try send("PostToolUse", 3)
        #expect(try state() == .running)

        // Ayar okunamıyorsa kullanıcıya sormak güvenli varsayımdır.
        _ = try send("PermissionRequest", 4, transcript: fixture.root.appending(path: "yok.jsonl").path)
        #expect(try state() == .waiting)
        _ = try send("PostToolUse", 5)
        try Data("bozuk".utf8).write(to: transcript)
        _ = try send("PermissionRequest", 6)
        #expect(try state() == .waiting)
    }

    @Test func permissionHookLeavesTheDecisionToTheUser() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let helper = Bundle(for: BundleToken.self).bundleURL
            .deletingLastPathComponent().appending(path: "agent-monitor-hook")
        for mode in ["--agent-monitor-managed", "--agent-monitor-codex"] {
            let process = Process()
            let input = Pipe()
            let output = Pipe()
            process.executableURL = helper
            process.arguments = ["--data-dir", fixture.data.path, mode]
            process.standardInput = input
            process.standardOutput = output
            try process.run()
            try input.fileHandleForWriting.write(contentsOf: fixture.hookPayload("PermissionRequest", fixture.session, tool: "Bash"))
            try input.fileHandleForWriting.close()
            let printed = try output.fileHandleForReading.readToEnd() ?? Data()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
            #expect(printed.isEmpty)
        }
        let waiting = try MonitorStore(directory: fixture.data).unnotifiedWaiting()
        #expect(Set(waiting.map(\.id.provider)) == [.claude, .codex])
    }

    @Test func claudeSubagentReviewIsTrackedAndCanBeRetriedAfterFailure() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = try MonitorStore(directory: fixture.data)
        let stop = try #require(try ClaudeStop.decode(fixture.payload(message: "Hazır.")))
        try store.ingest(stop)
        let preview = try GitContext.read(in: fixture.repo.path)
        #expect(throws: MonitorError.self) { try preview.suggestedScope() }
        try Data("let x = 1\n".utf8).write(to: fixture.repo.appending(path: "A.swift"))
        #expect(try preview.suggestedScope() == .workingTree)
        try fixture.git("add", "A.swift")
        try Data("yeni".utf8).write(to: fixture.repo.appending(path: "izlenmeyen.txt"))

        let fork = UUID()
        let broken = try fixture.claude(fork: fork, mode: "failed")
        let failing = ReviewDispatch(store: store, options: MonitorOptions(arguments: ["--claude-cli", broken.path]))
        #expect(try failing.sendClaude(stop: stop, preview: preview, scope: .workingTree))
        let failed = try #require(try store.activity(stop.id)?.review)
        #expect(failed.state == .failed && failed.canRetry)
        #expect(failed.issue == "No conversation found")
        #expect(try !failing.sendClaude(stop: stop, preview: preview, scope: .workingTree))
        try store.discardFailedReview(stop.id)

        let cli = try fixture.claude(fork: fork)
        let dispatch = ReviewDispatch(store: store, options: MonitorOptions(arguments: ["--claude-cli", cli.path]))
        async let first = dispatch.sendClaude(stop: stop, preview: preview, scope: .workingTree)
        async let second = dispatch.sendClaude(stop: stop, preview: preview, scope: .workingTree)
        let sends = try await [first, second]
        #expect(sends.count(where: { $0 }) == 1)
        let review = try #require(try store.activity(stop.id)?.review)
        #expect(review.reviewer == .claude)
        #expect(review.state == .completed)
        #expect(review.targetThreadID == fork)
        #expect(review.turnID == fork.uuidString.lowercased())
        #expect(review.hasReadableResult && !failed.hasReadableResult)

        // Bulgular, asıl oturuma tek bir bağlantıyla ve bozulmadan ulaşır.
        let findings = "  1. `a + b` & c=d %20 #1\n2. Türkçe ğüş?\n"
        let message = review.forwardMessage(findings: findings)
        #expect(message.contains("<review-bulgulari>\n1. `a + b` & c=d %20 #1\n2. Türkçe ğüş?\n</review-bulgulari>"))
        #expect(message.contains(review.reference) && message.contains("Claude incelemesinden"))
        let url = try #require(ClaudeStop.vscodeURL(sessionID: stop.sessionID.uuidString, prompt: message))
        #expect(url.absoluteString.hasPrefix("vscode://anthropic.claude-code/open?session=\(stop.sessionID.uuidString.lowercased())&prompt="))
        #expect(url.fragment == nil && url.query(percentEncoded: true)?.contains("+") == false)
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(items?.count == 2 && items?.last?.value == message)
        try store.discardFailedReview(stop.id)
        #expect(try store.unnotifiedClaudeReviews().map(\.id) == [stop.id])
        try store.markReviewNotified(stop.id)
        #expect(try store.unnotifiedClaudeReviews().isEmpty)
    }

    @Test func claudeReviewResultComesFromItsTranscript() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let folder = fixture.root.appending(path: "projects/-repo")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let rows = [
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Ara not"}]}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Bulgu A.swift:1"}]}}"#,
            #"{"type":"assistant","isSidechain":true,"message":{"content":[{"type":"text","text":"Alt görev"}]}}"#,
            #"{"type":"user","message":{"content":"son"}}"#,
        ].joined(separator: "\n")
        try Data(rows.utf8).write(to: folder.appending(path: fixture.session.uuidString.lowercased() + ".jsonl"))
        #expect(ClaudeTranscript.lastResponse(session: fixture.session, home: fixture.root) == "Bulgu A.swift:1")
        #expect(ClaudeTranscript.lastResponse(session: UUID(), home: fixture.root) == nil)
    }

    @Test func quotaAlertsFireOncePerThresholdAndWindow() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = try MonitorStore(directory: fixture.data)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func measure(_ used: Double, reset: TimeInterval?, after offset: TimeInterval = 0) throws {
            var window: [String: Any] = ["usedPercent": used, "windowDurationMins": 300]
            window["resetsAt"] = reset.map { now.timeIntervalSince1970 + $0 }
            let data = try JSONSerialization.data(withJSONObject: ["rateLimits": ["primary": window]])
            try store.recordQuotaAlerts(.codex(from: data, observedAt: now + offset), provider: .codex)
        }
        func pending() throws -> [Int] { try store.unnotifiedQuotaAlerts(at: now).map(\.threshold) }
        func deliver() throws { for alert in try store.unnotifiedQuotaAlerts(at: now) { try store.markQuotaNotified(alert) } }

        try measure(79, reset: 3_600)
        #expect(try pending().isEmpty)
        try measure(80, reset: 3_600)
        let alert = try #require(try store.unnotifiedQuotaAlerts(at: now).first)
        #expect(alert.provider == .codex && alert.threshold == 20 && alert.window.title == "5 saat")
        try deliver()
        // Aynı pencerede sıfırlanma anı biraz oynasa da uyarı tekrarlanmaz.
        try measure(85, reset: 3_601)
        #expect(try pending().isEmpty)
        try measure(96, reset: 3_600)
        #expect(try pending() == [5])
        try deliver()
        try measure(99, reset: 3_600)
        #expect(try pending().isEmpty)
        // Yeni pencerede eşikler yeniden çalışır.
        try measure(10, reset: 21_600)
        try measure(82, reset: 21_600)
        #expect(try pending() == [20])
        // Süresi dolan ölçüm uyarı üretmez.
        #expect(try store.unnotifiedQuotaAlerts(at: now + 21_601).isEmpty)
        // İlk ölçüm zaten %5’in altındaysa tek uyarı gelir.
        try measure(99, reset: 50_000)
        #expect(try pending() == [5])
        try measure(99, reset: nil)
        try deliver()
        try measure(99, reset: nil)
        #expect(try pending().isEmpty)
        try measure(10, reset: nil)
        try measure(90, reset: nil)
        #expect(try pending() == [20])
    }

    @Test func silentSessionIsReportedOncePerPause() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = try MonitorStore(directory: fixture.data)
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        let minute: TimeInterval = 60
        func send(_ kind: String, _ offset: Double, tool: String? = nil) throws {
            try store.ingest(fixture.claudeEvent(kind, fixture.session, at: time + offset, tool: tool))
        }
        func stalled(_ offset: Double) throws -> [AgentSession] { try store.unnotifiedStalled(at: time + offset) }

        try send("UserPromptSubmit", 0)
        #expect(try stalled(19 * minute).isEmpty)
        // Araç kullanan uzun bir tur takılmış sayılmaz.
        try send("PostToolUse", 15 * minute, tool: "Read")
        #expect(try stalled(30 * minute).isEmpty)
        let session = try #require(try stalled(36 * minute).first)
        #expect(session.isStalled(at: time + 36 * minute) && !session.isStalled(at: time + 30 * minute))
        #expect(session.minutesIdle(at: time + 36 * minute) == 21)
        #expect(session.observedAt == time)
        try store.markStalledNotified(session)
        #expect(try stalled(40 * minute).isEmpty)

        try send("PostToolUseFailure", 41 * minute, tool: "Bash")
        #expect(try stalled(62 * minute).count == 1)
        // Eski duraklamanın işareti yenisini susturmaz.
        try store.markStalledNotified(session)
        #expect(try stalled(62 * minute).count == 1)
        #expect(try stalled(41 * minute + 86_401).isEmpty)

        // Onay beklemek veya bitmiş olmak takılma değildir.
        try send("PermissionRequest", 63 * minute, tool: "Bash")
        #expect(try stalled(90 * minute).isEmpty)
        try send("PostToolUse", 91 * minute, tool: "Bash")
        #expect(try stalled(100 * minute).isEmpty)
        #expect(try stalled(112 * minute).count == 1)
        try store.dismiss(session.id)
        #expect(try stalled(112 * minute).isEmpty)
        try send("PostToolUse", 113 * minute, tool: "Bash")
        #expect(try store.sessions().isEmpty)
        try send("Stop", 114 * minute)
        #expect(try stalled(150 * minute).isEmpty)
    }

    @Test func titlesComeFromProviderRecordsAndPreferTheUsersName() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let store = try MonitorStore(directory: fixture.data)
        try store.ingest(fixture.claudeEvent("UserPromptSubmit", fixture.session, at: .now))
        let codexID = UUID()
        try store.ingest(#require(try CodexSessionEvent.decode(fixture.hookPayload("UserPromptSubmit", codexID))))
        let sessions = try store.sessions()
        let claude = try #require(sessions.first { $0.id.provider == .claude }).id
        let codex = try #require(sessions.first { $0.id.provider == .codex }).id
        let titles = SessionTitles(claudeHome: fixture.root, codexHome: fixture.root)

        let empty = await titles.labels(for: sessions)
        #expect(empty[claude]?.title == nil && empty[claude]?.branch == "review-test")

        let folder = fixture.root.appending(path: "projects/-repo")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let transcript = folder.appending(path: fixture.session.uuidString.lowercased() + ".jsonl")
        let padding = String(repeating: #"{"type":"user","message":{"content":"gizli istek"}}"# + "\n", count: 8_000)
        try Data((padding + #"{"type":"ai-title","aiTitle":"Kota  ekranını\n düzelt"}"# + "\n").utf8).write(to: transcript)
        try Data((#"{"id":"\#(codexID.uuidString.lowercased())","thread_name":"Eski ad"}"# + "\n"
            + #"{"id":"\#(codexID.uuidString.lowercased())","thread_name":"Ödeme hatası"}"# + "\n").utf8)
            .write(to: fixture.root.appending(path: "session_index.jsonl"))
        let generated = await titles.labels(for: sessions)
        #expect(generated[claude]?.title == "Kota ekranını düzelt")
        #expect(generated[codex]?.title == "Ödeme hatası")

        func append(_ text: String) throws {
            let handle = try FileHandle(forWritingTo: transcript)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
            try handle.close()
        }
        try append(#"{"type":"custom-title","customTitle":"Benim adım"}"# + "\n" + #"{"type":"ai-title","aiTitle":"Otomatik"}"# + "\n")
        #expect(await titles.labels(for: sessions)[claude]?.title == "Benim adım")
        // Başlık okunan bölümün dışında kalırsa son bilinen ad korunur.
        try append(padding)
        #expect(await titles.labels(for: sessions)[claude]?.title == "Benim adım")
    }

    @Test func branchIsReadFromLinkedWorktrees() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        try fixture.git("-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-q", "--allow-empty", "-m", "ilk")
        let linked = fixture.root.appending(path: "linked")
        try fixture.git("worktree", "add", "-q", "-b", "ozellik/kota", linked.path)
        let payload = try JSONSerialization.data(withJSONObject: [
            "hook_event_name": "UserPromptSubmit", "session_id": UUID().uuidString, "cwd": linked.path,
        ])
        let store = try MonitorStore(directory: fixture.data)
        try store.ingest(#require(try ClaudeSessionEvent.decode(payload)))
        let labels = await SessionTitles(claudeHome: fixture.root, codexHome: fixture.root).labels(for: try store.sessions())
        #expect(labels.values.map(\.branch) == ["ozellik/kota"])
    }
}

private final class BundleToken {}

private struct Fixture {
    let root: URL
    let repo: URL
    let data: URL
    let session = UUID()

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "agent-monitor-test-\(UUID())")
        repo = root.appending(path: "review repo")
        data = root.appending(path: "data")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git("init", "-q", "-b", "review-test")
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func git(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = repo
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw MonitorError("Test reposu oluşturulamadı.") }
    }

    func payload(message: String) throws -> Data {
        let transcript = root.appending(path: "\(session.uuidString).jsonl")
        let entries: [[String: Any]] = [
            ["type": "user", "uuid": UUID().uuidString, "message": ["content": "Review örneği"]],
            ["type": "user", "uuid": UUID().uuidString, "message": ["content": [["type": "tool_result"]]]],
        ]
        let jsonl = try entries.map { try JSONSerialization.data(withJSONObject: $0) }
            .reduce(into: Data()) { buffer, line in buffer.append(line); buffer.append(10) }
        try jsonl.write(to: transcript, options: .atomic)
        return try JSONSerialization.data(withJSONObject: [
            "hook_event_name": "Stop", "session_id": session.uuidString, "cwd": repo.path,
            "transcript_path": transcript.path, "last_assistant_message": message,
        ])
    }

    func hookPayload(_ kind: String, _ id: UUID, tool: String? = nil) throws -> Data {
        var payload: [String: Any] = [
            "hook_event_name": kind, "session_id": id.uuidString, "cwd": repo.path,
            "last_assistant_message": "Hazır.", "tool_input": ["command": "gizli-komut"],
        ]
        if let tool { payload["tool_name"] = tool }
        return try JSONSerialization.data(withJSONObject: payload)
    }

    func claudeEvent(_ kind: String, _ id: UUID, at time: Date, tool: String? = nil) throws -> ClaudeSessionEvent {
        try #require(try ClaudeSessionEvent.decode(hookPayload(kind, id, tool: tool), entrypoint: "claude-vscode", now: time))
    }

    func claude(fork: UUID, mode: String = "ok") throws -> URL {
        let file = root.appending(path: "claude-\(mode)")
        let script = """
        #!/usr/bin/python3
        import json, sys
        args = sys.argv[1:]
        mode = "\(mode)"
        assert args[args.index("--setting-sources") + 1] == "" and "--strict-mcp-config" in args
        def emit(value):
            print(json.dumps(value), flush=True)
        for line in sys.stdin:
            message = json.loads(line)
            if message["type"] == "control_request":
                reply = {"subtype": "success", "request_id": message["request_id"], "response": {}}
                if message["request"]["subtype"] == "get_usage":
                    assert "--no-session-persistence" in args
                    if mode == "outdated":
                        reply = {"subtype": "error", "request_id": message["request_id"], "error": "unknown"}
                    else:
                        reply["response"] = {"rate_limits_available": True, "rate_limits": {
                            "five_hour": {"utilization": 20, "resets_at": "2030-03-17T17:46:40.500000+00:00"},
                            "seven_day": {"utilization": 104, "resets_at": None}, "seven_day_opus": None
                        }}
                emit({"type": "control_response", "response": reply})
                continue
            assert args[args.index("--resume") + 1] == "\(session.uuidString.lowercased())"
            assert "--fork-session" in args
            assert args[args.index("--tools") + 1] == "Read,Grep,Glob,Bash"
            assert args[args.index("--permission-mode") + 1] == "dontAsk"
            text = message["message"]["content"]
            assert text.startswith("Agent Monitor · Review ") and "subagent" in text
            assert "+let x = 1" in text and "?? izlenmeyen.txt" in text
            if mode == "failed":
                emit({"type": "result", "is_error": True, "errors": ["No conversation found"]})
                break
            emit({"type": "system", "subtype": "init", "session_id": "\(fork.uuidString.lowercased())"})
            emit({"type": "result", "is_error": False, "result": "Bulgu yok."})
            break
        """
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file
    }

    func stub(receipt: UUID, replyThread: UUID? = nil) throws -> URL {
        let file = root.appending(path: "codex")
        let target = replyThread?.uuidString ?? "$3"
        let script = """
        #!/bin/sh
        set -eu
        test "$1" = queue && test "$2" = --thread && test "$4" = --message
        case "$5" in
          'Agent Monitor · Review '*) ;;
          *) exit 2 ;;
        esac
        printf 'call\\n' >> calls
        printf 'Queued message %s for thread %s.\\n' '\(receipt.uuidString)' "\(target)"
        """
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file
    }

    func appServer(existingID: UUID, newID: UUID) throws -> URL {
        let file = root.appending(path: "codex-app-server")
        let script = """
        #!/usr/bin/python3
        import json, os, sys
        assert sys.argv[1:] == ["app-server", "--stdio"]
        cwd = os.getcwd()
        def emit(value):
            print(json.dumps(value), flush=True)
        for line in sys.stdin:
            request = json.loads(line)
            method = request["method"]
            params = request.get("params", {})
            if method == "initialized":
                continue
            elif method == "initialize":
                response = {}
            elif method == "account/rateLimits/read":
                assert "params" not in request
                response = {
                    "rateLimits": {"primary": {"usedPercent": 90, "windowDurationMins": 15}},
                    "rateLimitsByLimitId": {"codex": {
                        "primary": {"usedPercent": 28, "windowDurationMins": 300, "resetsAt": 1900000000},
                        "secondary": {"usedPercent": 75, "windowDurationMins": 10080}
                    }}
                }
            elif method == "thread/list":
                assert cwd in params["cwd"] and params["currentAccountOnly"]
                response = {"data": []}
                if "cursor" not in params:
                    response = {"data": [
                        {"id": "\(existingID)", "cwd": cwd, "name": " Önceki    inceleme ", "updatedAt": 42},
                        {"id": "\(UUID())", "cwd": "/another-workspace", "name": "Başka proje", "updatedAt": 43}
                    ], "nextCursor": "older"}
            elif method == "thread/read":
                assert params == {"threadId": "\(newID.uuidString.lowercased())", "includeTurns": True}
                response = {"thread": {"turns": [
                    {"id": "review-turn", "items": [
                        {"type": "userMessage"},
                        {"type": "agentMessage", "phase": "final_answer", "text": "A.swift:1 hatalı."},
                        {"type": "agentMessage", "phase": "commentary", "text": "Ara not"}
                    ]},
                    {"id": "sonraki", "items": [{"type": "agentMessage", "phase": "final_answer", "text": "Başka yanıt"}]}
                ]}}
            elif method == "thread/start":
                assert params["cwd"] == cwd and params["sandbox"] == "read-only"
                assert params["approvalPolicy"] == "never"
                with open("calls", "a") as calls:
                    calls.write("start\\n")
                response = {"thread": {"id": "\(newID.uuidString.lowercased())"}}
            elif method == "turn/start":
                assert params["threadId"] == "\(newID.uuidString.lowercased())"
                assert params["sandboxPolicy"] == {"type": "readOnly", "networkAccess": False}
                assert params["input"][0]["text"].startswith("Agent Monitor · Review ")
                turn = {"id": "review-turn", "status": "inProgress"}
                emit({"method": "turn/completed", "params": {
                    "threadId": params["threadId"], "turn": {**turn, "status": "completed"}
                }})
                response = {"turn": turn}
            else:
                raise AssertionError(method)
            emit({"id": request["id"], "result": response})
        """
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file
    }
}
