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
}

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
