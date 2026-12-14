import Foundation

public struct ClaudeClient: Sendable {
    public let executable: URL

    public init(options: MonitorOptions) throws {
        let fm = FileManager.default
        if let path = options.claudeExecutable {
            guard path.hasPrefix("/"), fm.isExecutableFile(atPath: path) else {
                throw MonitorError("Seçilen Claude Code CLI yürütülemiyor.")
            }
            executable = URL(fileURLWithPath: path)
            return
        }
        let home = fm.homeDirectoryForCurrentUser
        func newest(in folder: String, prefix: String, binary: String) -> [URL] {
            let entries = (try? fm.contentsOfDirectory(at: home.appending(path: folder), includingPropertiesForKeys: nil)) ?? []
            return entries
                .filter { $0.lastPathComponent.hasPrefix(prefix) }
                .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }
                .map { $0.appending(path: binary) }
        }
        let candidates = newest(
            in: ".vscode/extensions", prefix: "anthropic.claude-code-", binary: "resources/native-binary/claude"
        ) + [
            home.appending(path: ".local/bin/claude"),
            URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
            URL(fileURLWithPath: "/usr/local/bin/claude"),
        ]
        guard let cli = candidates.first(where: { fm.isExecutableFile(atPath: $0.path) }) else {
            throw MonitorError("Claude Code CLI bulunamadı. VS Code uzantısını veya Claude Code’u kur.")
        }
        executable = cli
    }

    // ⚠️ Boş setting-sources, hook’ların bu yardımcı oturumları listeye eklemesini ve kullanıcının izin kurallarını önler.
    private static let isolated = [
        "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
        "--setting-sources", "", "--strict-mcp-config",
    ]

    /// Hesap kotasını model çağrısı yapmadan CLI’ın kendi oturumuyla okur.
    public func accountQuota() throws -> AccountQuota {
        let cli = try JSONLineProcess(
            name: "Claude Code", executable: executable, arguments: Self.isolated + ["--no-session-persistence"],
            directory: FileManager.default.homeDirectoryForCurrentUser.path
        )
        defer { cli.close() }
        try cli.write(["type": "control_request", "request_id": "init", "request": ["subtype": "initialize"]])
        try cli.write([
            "type": "control_request", "request_id": "usage",
            "request": ["subtype": "get_usage", "skip_behaviors": true],
        ])
        let deadline = DispatchTime.now() + .seconds(20)
        while true {
            let message = try cli.next(before: deadline)
            guard message["type"] as? String == "control_response",
                  let reply = message["response"] as? [String: Any],
                  reply["request_id"] as? String == "usage" else { continue }
            guard reply["subtype"] as? String == "success", let usage = reply["response"] as? [String: Any] else {
                throw MonitorError("Claude Code hesap kotasını döndürmedi. Claude Code’u güncelle.")
            }
            return try AccountQuota.claudeUsage(from: JSONSerialization.data(withJSONObject: usage))
        }
    }

    /// Oturumun bağlamını kopyalayan ayrı ve salt okunur bir subagent çalıştırır. Asıl oturum değişmez.
    func runReview(
        session: UUID, message: String, cwd: String, repository: String, started: (UUID) throws -> Void
    ) throws -> ClaudeReviewResult {
        let cli = try JSONLineProcess(
            name: "Claude subagent", executable: executable,
            arguments: Self.isolated + [
                "--resume", session.uuidString.lowercased(), "--fork-session",
                "--add-dir", repository,
                "--tools", "Read,Grep,Glob,Bash", "--permission-mode", "dontAsk",
            ],
            directory: cwd
        )
        defer { cli.close() }
        try cli.write(["type": "user", "message": ["role": "user", "content": message]])
        let deadline = DispatchTime.now() + .seconds(1_200)
        var reported = false
        while true {
            let event = try cli.next(before: deadline)
            switch event["type"] as? String {
            case "system" where event["subtype"] as? String == "init" && !reported:
                guard let id = (event["session_id"] as? String).flatMap(UUID.init(uuidString:)) else { continue }
                reported = true
                try started(id)
            case "result":
                let failed = event["is_error"] as? Bool ?? true
                let detail = (event["errors"] as? [String])?.first ?? event["result"] as? String
                return ClaudeReviewResult(
                    failed: failed, issue: failed ? detail ?? "Claude subagent incelemeyi tamamlayamadı." : nil
                )
            default: continue
            }
        }
    }
}

struct ClaudeReviewResult {
    let failed: Bool
    let issue: String?
}

public enum ClaudeTranscript {
    public static var home: URL {
        let path = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
        if let path, path.hasPrefix("/") { return URL(fileURLWithPath: path, isDirectory: true) }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude", directoryHint: .isDirectory)
    }

    static func file(for session: String, home: URL) -> URL? {
        let projects = home.appending(path: "projects")
        let folders = (try? FileManager.default.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        return folders.map { $0.appending(path: session + ".jsonl") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Son yanıtı Claude’un kendi kaydından okur. Metin Agent Monitor veritabanına yazılmaz.
    public static func lastResponse(session: UUID, home: URL = home) -> String? {
        guard let file = file(for: session.uuidString.lowercased(), home: home),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        for line in data.split(separator: 10).reversed() {
            guard let row = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  row["type"] as? String == "assistant", row["isSidechain"] as? Bool != true,
                  let message = row["message"] as? [String: Any],
                  let blocks = message["content"] as? [[String: Any]] else { continue }
            let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }
                .joined(separator: "\n\n")
            if !text.isEmpty { return text }
        }
        return nil
    }
}
