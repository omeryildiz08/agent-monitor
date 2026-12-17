import Foundation

public struct CodexSessionEvent: Sendable {
    enum Kind: String, CaseIterable {
        case start = "SessionStart"
        case prompt = "UserPromptSubmit"
        case stop = "Stop"
        case interrupt = "Interrupt"
        case end = "SessionEnd"
        case permission = "PermissionRequest"
        case tool = "PostToolUse"

        var state: AgentSessionState {
            switch self {
            case .start: .opened
            case .prompt, .tool: .running
            case .permission: .waiting
            case .stop: .responseReady
            case .interrupt: .interrupted
            case .end: .ended
            }
        }
    }

    public let sessionID: AgentSessionID
    public let cwd: String
    public let surface: AgentSurface
    public let state: AgentSessionState
    public let observedAt: Date
    public let completion: CodexCompletion?
    let turnID: String?
    let tool: String?
    let resolvesWaiting: Bool
    /// Codex’in onay isteği. Hook bu olayda hiçbir çıktı vermemeli.
    public let isPermissionRequest: Bool

    public static func decode(_ bytes: Data, originator: String? = nil, now: Date = .now) throws -> Self? {
        let payload = try JSONDecoder().decode(Payload.self, from: bytes)
        guard let kind = Kind(rawValue: payload.hookEventName) else { return nil }
        if kind == .start && payload.source == "compact" { return nil }
        guard let nativeID = payload.sessionID, !nativeID.isEmpty,
              let folder = payload.cwd, folder.hasPrefix("/") else {
            throw MonitorError("Codex olayı geçerli bir oturum kimliği ve çalışma klasörü içermiyor.")
        }
        let cwd = URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
        let identity = UUID(uuidString: nativeID)?.uuidString.lowercased() ?? nativeID
        let surface: AgentSurface = switch originator {
        case "codex_vscode": .vscode
        case "codex_cli_rs": .terminal
        default: .unknown
        }
        let completion: CodexCompletion?
        if kind == .stop, let turnID = payload.turnID, !turnID.isEmpty {
            completion = CodexCompletion(
                id: "codex:\(identity):\(turnID)", sessionID: identity, cwd: cwd, surface: surface, observedAt: now
            )
        } else {
            completion = nil
        }
        // "Approve for me" açıkken isteği kullanıcı değil Codex’in otomatik incelemesi karara bağlar.
        let automatic = kind == .permission
            && payload.transcriptPath.flatMap(CodexTranscript.approvalsReviewer(in:)).map { $0 != "user" } == true
        return Self(
            sessionID: AgentSessionID(provider: .codex, nativeID: identity), cwd: cwd,
            surface: surface, state: automatic ? .running : kind.state, observedAt: now, completion: completion,
            turnID: payload.turnID, tool: payload.toolName, resolvesWaiting: kind == .tool || automatic,
            isPermissionRequest: kind == .permission
        )
    }

    private struct Payload: Decodable {
        let hookEventName: String
        let sessionID: String?
        let turnID: String?
        let cwd: String?
        let source: String?
        let toolName: String?
        let transcriptPath: String?

        enum CodingKeys: String, CodingKey {
            case hookEventName = "hook_event_name"
            case sessionID = "session_id"
            case turnID = "turn_id"
            case toolName = "tool_name"
            case transcriptPath = "transcript_path"
            case cwd, source
        }
    }
}

enum CodexTranscript {
    private static let marker = Data(#""approvals_reviewer":""#.utf8)

    /// Oturum kaydındaki en son onay sorumlusu: kullanıcı için "user", otomatik inceleme için "auto_review".
    /// Ayar sohbet sırasında değişebilir. Kayıt sondan geriye doğru parça parça okunur.
    static func approvalsReviewer(in path: String) -> String? {
        let url = URL(fileURLWithPath: path)
        guard path.hasPrefix("/"), url.pathExtension == "jsonl",
              let handle = try? FileHandle(forReadingFrom: url),
              var end = try? handle.seekToEnd() else { return nil }
        defer { try? handle.close() }
        let chunk: UInt64 = 1_048_576
        let budget: UInt64 = 64 * chunk
        var scanned: UInt64 = 0
        while end > 0 && scanned < budget {
            let start = end > chunk ? end - chunk : 0
            // Parçalar örtüşür. Böylece sınıra denk gelen değer kaçmaz.
            let stop = scanned == 0 ? end : end + 64
            guard (try? handle.seek(toOffset: start)) != nil,
                  let data = try? handle.read(upToCount: Int(stop - start)) else { return nil }
            if let found = data.range(of: marker, options: .backwards) {
                let value = data[found.upperBound...].prefix { $0 != UInt8(ascii: "\"") && $0 != 10 }
                let text = String(decoding: value, as: UTF8.self)
                return text.isEmpty ? nil : text
            }
            scanned += end - start
            end = start
        }
        return nil
    }
}

public struct CodexCompletion: Sendable {
    public let id: String
    public let sessionID: String
    public let cwd: String
    public let surface: AgentSurface
    public let observedAt: Date

    public var projectName: String { ProjectContext.label(for: cwd) }
}
