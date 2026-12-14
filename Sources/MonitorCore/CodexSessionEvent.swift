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
        return Self(
            sessionID: AgentSessionID(provider: .codex, nativeID: identity), cwd: cwd,
            surface: surface, state: kind.state, observedAt: now, completion: completion, turnID: payload.turnID,
            tool: payload.toolName, resolvesWaiting: kind == .tool
        )
    }

    private struct Payload: Decodable {
        let hookEventName: String
        let sessionID: String?
        let turnID: String?
        let cwd: String?
        let source: String?
        let toolName: String?

        enum CodingKeys: String, CodingKey {
            case hookEventName = "hook_event_name"
            case sessionID = "session_id"
            case turnID = "turn_id"
            case toolName = "tool_name"
            case cwd, source
        }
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
