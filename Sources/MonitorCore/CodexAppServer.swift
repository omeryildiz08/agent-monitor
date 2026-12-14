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

    /// İnceleme turunun son yanıtını Codex’in kendi kaydından okur.
    public func response(thread: UUID, turn turnID: String) throws -> String? {
        let server = try CodexAppServer(client: self, repository: FileManager.default.homeDirectoryForCurrentUser.path)
        let reply = try server.request("thread/read", ["threadId": thread.uuidString.lowercased(), "includeTurns": true])
        let turns = (reply["thread"] as? [String: Any])?["turns"] as? [[String: Any]] ?? []
        let items = turns.first { $0["id"] as? String == turnID }?["items"] as? [[String: Any]] ?? []
        let messages = items.filter { $0["type"] as? String == "agentMessage" }
        let answer = messages.last { $0["phase"] as? String == "final_answer" } ?? messages.last
        return (answer?["text"] as? String).flatMap { $0.isEmpty ? nil : $0 }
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
    private let connection: JSONLineProcess
    private var requestID = 0
    private var completed: [String: CodexTurnResult] = [:]

    init(client: CodexClient, repository: String) throws {
        connection = try JSONLineProcess(
            name: "Codex App Server", executable: client.executable,
            arguments: client.socket.map { ["app-server", "proxy", "--sock", $0] } ?? ["app-server", "--stdio"],
            directory: repository
        )
        try request("initialize", ["clientInfo": ["name": "agent_monitor", "title": "Agent Monitor", "version": "0.1.0"]])
        try connection.write(["method": "initialized"])
    }

    @discardableResult
    func request(_ method: String, _ params: [String: Any]? = nil) throws -> [String: Any] {
        requestID += 1
        var message: [String: Any] = ["method": method, "id": requestID]
        if let params { message["params"] = params }
        try connection.write(message)
        let deadline = DispatchTime.now() + .seconds(15)
        while true {
            let message = try connection.next(before: deadline)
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
            _ = receiveCompletion(try connection.next(before: deadline))
        }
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
}
