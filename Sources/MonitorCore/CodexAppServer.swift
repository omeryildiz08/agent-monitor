import Darwin
import Foundation

public struct CodexThread: Decodable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let cwd: String
    public let name: String?
    public let preview: String?
    public let updatedAt: TimeInterval

    public var title: String {
        for value in [name, preview].compactMap({ $0 }) {
            let display = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !display.isEmpty { return String(display.prefix(100)) }
        }
        return "Codex sohbeti"
    }

    public var lastActivity: Date { Date(timeIntervalSince1970: updatedAt) }

    public static func vscodeURL(for id: UUID) -> URL? {
        var parts = URLComponents()
        parts.scheme = "vscode"
        parts.host = "openai.chatgpt"
        parts.path = "/local/\(id.uuidString.lowercased())"
        return parts.url
    }
}

public struct CodexThreadPage: Sendable {
    public let threads: [CodexThread]
    public let nextCursor: String?
}

extension CodexClient {
    public func accountQuota() throws -> AccountQuota {
        let server = try CodexAppServer(client: self, repository: FileManager.default.homeDirectoryForCurrentUser.path)
        let result = try server.request("account/rateLimits/read")
        return try AccountQuota.codex(from: JSONSerialization.data(withJSONObject: result))
    }

    public func threads(repo: GitContext, cwd: String, cursor: String? = nil) throws -> CodexThreadPage {
        let folders = Set([repo.root, cwd].flatMap { path in
            [path, URL(fileURLWithPath: path).resolvingSymlinksInPath().path]
        })
        var params: [String: Any] = [
            "cwd": folders.sorted(), "currentAccountOnly": true, "modelProviders": [String](),
            "sourceKinds": ["vscode", "cli", "appServer"], "limit": 25, "sortKey": "updated_at",
        ]
        if let cursor { params["cursor"] = cursor }

        let server = try CodexAppServer(client: self, repository: repo.root)
        let result = try server.request("thread/list", params)
        let data = try JSONSerialization.data(withJSONObject: result["data"] as? [Any] ?? [])
        let threads = try JSONDecoder().decode([CodexThread].self, from: data)
        return CodexThreadPage(
            threads: threads.filter { thread in
                folders.contains(URL(fileURLWithPath: thread.cwd).resolvingSymlinksInPath().path)
            },
            nextCursor: result["nextCursor"] as? String
        )
    }

    func runNewReview(
        message: String, repository: String, threadCreated: (UUID) throws -> Void,
        turnStarted: (String) throws -> Void
    ) throws -> CodexTurnResult {
        let server = try CodexAppServer(client: self, repository: repository)
        let created = try server.request("thread/start", [
            "cwd": repository, "sandbox": "read-only", "approvalPolicy": "never",
        ])
        guard let thread = created["thread"] as? [String: Any],
              let id = (thread["id"] as? String).flatMap(UUID.init(uuidString:)) else {
            throw MonitorError("Codex yeni sohbet kimliğini döndürmedi.")
        }
        let threadID = id.uuidString.lowercased()
        try threadCreated(id)

        let reply = try server.request("turn/start", [
            "threadId": threadID, "cwd": repository, "approvalPolicy": "never",
            "input": [["type": "text", "text": message]],
            "sandboxPolicy": ["type": "readOnly", "networkAccess": false],
        ])
        guard let rawTurn = reply["turn"] as? [String: Any],
              let turn = CodexTurnResult(rawTurn) else {
            throw MonitorError("Codex ilk inceleme turunu doğrulamadı.")
        }
        if turn.status != "inProgress" { return turn }
        try turnStarted(turn.id)
        return try server.waitForTurn(thread: threadID, turn: turn.id)
    }
}

struct CodexTurnResult {
    let id: String
    let status: String
    let issue: String?

    init?(_ turn: [String: Any]) {
        guard let id = turn["id"] as? String, let status = turn["status"] as? String else { return nil }
        self.id = id
        self.status = status
        self.issue = (turn["error"] as? [String: Any])?["message"] as? String
    }
}

struct CodexRequestError: LocalizedError {
    let errorDescription: String?
}

private final class CodexAppServer {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer = Data()
    private var requestID = 0
    private var completed: [String: CodexTurnResult] = [:]
    private var closed = false

    init(client: CodexClient, repository: String) throws {
        process.executableURL = client.executable
        process.arguments = client.socket.map { ["app-server", "proxy", "--sock", $0] } ?? ["app-server", "--stdio"]
        process.currentDirectoryURL = URL(fileURLWithPath: repository, isDirectory: true)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        do {
            try request("initialize", ["clientInfo": ["name": "agent_monitor", "title": "Agent Monitor", "version": "0.1.0"]])
            try write(["method": "initialized"])
        } catch {
            close()
            throw error
        }
    }

    deinit { close() }

    @discardableResult
    func request(_ method: String, _ params: [String: Any]? = nil) throws -> [String: Any] {
        requestID += 1
        var message: [String: Any] = ["method": method, "id": requestID]
        if let params { message["params"] = params }
        try write(message)
        let deadline = DispatchTime.now() + .seconds(15)
        while true {
            let message = try nextMessage(before: deadline)
            if receiveCompletion(message) { continue }
            guard message["id"] as? Int == requestID, message["method"] == nil else { continue }
            if let error = message["error"] as? [String: Any],
               let detail = error["message"] as? String {
                throw CodexRequestError(errorDescription: String(detail.prefix(260)))
            }
            guard let result = message["result"] as? [String: Any] else {
                throw MonitorError("Codex App Server geçerli bir yanıt vermedi.")
            }
            return result
        }
    }

    func waitForTurn(thread: String, turn: String) throws -> CodexTurnResult {
        let key = thread + ":" + turn
        let deadline = DispatchTime.now() + .seconds(1_200)
        while true {
            if let result = completed.removeValue(forKey: key) { return result }
            _ = receiveCompletion(try nextMessage(before: deadline))
        }
    }

    private func write(_ value: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: value)
        data.append(10)
        try input.fileHandleForWriting.write(contentsOf: data)
    }

    private func receiveCompletion(_ message: [String: Any]) -> Bool {
        guard message["method"] as? String == "turn/completed",
              let params = message["params"] as? [String: Any],
              let thread = params["threadId"] as? String,
              let rawTurn = params["turn"] as? [String: Any],
              let result = CodexTurnResult(rawTurn) else { return false }
        completed[thread.lowercased() + ":" + result.id] = result
        return true
    }

    private func nextMessage(before deadline: DispatchTime) throws -> [String: Any] {
        let fd = output.fileHandleForReading.fileDescriptor
        var chunk = [UInt8](repeating: 0, count: 8192)
        while DispatchTime.now() < deadline {
            if let newline = buffer.firstIndex(of: 10) {
                let row = buffer.prefix(upTo: newline)
                buffer.removeSubrange(...newline)
                if let message = (try? JSONSerialization.jsonObject(with: Data(row))) as? [String: Any] {
                    return message
                }
                continue
            }

            let now = DispatchTime.now().uptimeNanoseconds
            guard deadline.uptimeNanoseconds > now else { break }
            let milliseconds = (deadline.uptimeNanoseconds - now + 999_999) / 1_000_000
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, Int32(clamping: milliseconds))
            if ready < 0 && errno == EINTR { continue }
            if ready == 0 { break }
            guard ready > 0 else { throw MonitorError("Codex App Server bağlantısı okunamadı.") }
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw MonitorError("Codex App Server yanıt vermeden kapandı.") }
            buffer.append(contentsOf: chunk.prefix(count))
            guard buffer.count < 8_388_608 else { throw MonitorError("Codex App Server yanıtı çok büyük.") }
        }
        throw MonitorError("Codex App Server yanıtı zaman aşımına uğradı.")
    }

    private func close() {
        guard !closed else { return }
        closed = true
        try? input.fileHandleForWriting.close()
        let child = process
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(2)) {
            if child.isRunning { child.terminate() }
        }
    }
}
