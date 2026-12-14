import Foundation

public enum AgentProvider: String, Codable, Sendable {
    case claude, codex

    public var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        }
    }
}

public struct AgentSessionID: Hashable, Sendable {
    public let provider: AgentProvider
    public let nativeID: String
}

public enum AgentSurface: String, Codable, Sendable {
    case vscode, terminal, unknown

    public var title: String {
        switch self {
        case .vscode: "VS Code"
        case .terminal: "Terminal"
        case .unknown: "İstemci bilinmiyor"
        }
    }

    init(claudeEntrypoint: String?) {
        switch claudeEntrypoint {
        case "claude-vscode": self = .vscode
        case "cli", "sdk-cli": self = .terminal
        default: self = .unknown
        }
    }
}

public enum AgentSessionState: String, Codable, Sendable {
    case opened, running, responseReady, interrupted, failed, ended

    public var title: String {
        switch self {
        case .opened: "Oturum açık"
        case .running: "Çalışıyor"
        case .responseReady: "Yanıt hazır"
        case .interrupted: "Kesildi"
        case .failed: "Hata"
        case .ended: "Oturum kapandı"
        }
    }
}

public struct AgentSession: Identifiable, Sendable {
    public let id: AgentSessionID
    public let surface: AgentSurface
    public let cwd: String
    public let state: AgentSessionState
    public let observedAt: Date
    public let latestResponse: Activity?

    public var projectName: String { ProjectContext.label(for: cwd) }
    public var canPrepareReview: Bool {
        id.provider == .claude && (state == .responseReady || state == .ended) &&
            latestResponse.map { $0.review == nil } == true
    }

    public var hasReadyResponse: Bool {
        id.provider == .codex ? state == .responseReady : canPrepareReview
    }
}

enum ProjectContext {
    static func label(for cwd: String) -> String {
        let start = URL(fileURLWithPath: cwd, isDirectory: true)
        var folder = start
        while folder.path != "/" {
            if FileManager.default.fileExists(atPath: folder.appending(path: ".git").path) {
                return folder.lastPathComponent
            }
            folder.deleteLastPathComponent()
        }
        return start.lastPathComponent.isEmpty ? cwd : start.lastPathComponent
    }
}
