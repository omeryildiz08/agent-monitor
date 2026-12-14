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
    case opened, running, waiting, responseReady, interrupted, failed, ended

    public var title: String {
        switch self {
        case .opened: "Oturum açık"
        case .running: "Çalışıyor"
        case .waiting: "Onay bekliyor"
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
    public let waitingTool: String?
    public let lastActivityAt: Date

    /// Bu süre boyunca hiçbir araç veya yanıt olayı gelmeyen çalışan oturum takılmış olabilir.
    public static let stallInterval: TimeInterval = 20 * 60

    public func isStalled(at date: Date = .now) -> Bool {
        state == .running && date.timeIntervalSince(lastActivityAt) >= Self.stallInterval
    }

    public func minutesIdle(at date: Date = .now) -> Int {
        Int(date.timeIntervalSince(lastActivityAt) / 60)
    }

    public var projectName: String { ProjectContext.label(for: cwd) }
    public var needsAttention: Bool { state == .waiting || hasReadyResponse || isStalled() }

    public var waitingMessage: String? {
        guard state == .waiting else { return nil }
        return switch waitingTool {
        case "AskUserQuestion", "Elicitation": "Sana bir soru sordu"
        case "ExitPlanMode": "Planı onaylamanı bekliyor"
        case let tool?: "\(tool) için iznini bekliyor"
        case nil: "Kararını bekliyor"
        }
    }

    public var canPrepareReview: Bool {
        id.provider == .claude && (state == .responseReady || state == .ended) &&
            latestResponse.map { $0.review == nil } == true
    }

    public var hasReadyResponse: Bool {
        id.provider == .codex ? state == .responseReady : canPrepareReview
    }
}

enum ProjectContext {
    private static func root(of cwd: String) -> URL? {
        var folder = URL(fileURLWithPath: cwd, isDirectory: true)
        while folder.path != "/" {
            if FileManager.default.fileExists(atPath: folder.appending(path: ".git").path) { return folder }
            folder.deleteLastPathComponent()
        }
        return nil
    }

    static func branch(for cwd: String) -> String? {
        guard let root = root(of: cwd) else { return nil }
        var git = root.appending(path: ".git")
        // Bağlı worktree’lerde .git, asıl dizini gösteren bir dosyadır.
        if let link = try? String(contentsOf: git, encoding: .utf8), link.hasPrefix("gitdir: ") {
            let path = link.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines)
            git = path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appending(path: path)
        }
        guard let head = try? String(contentsOf: git.appending(path: "HEAD"), encoding: .utf8),
              head.hasPrefix("ref: refs/heads/") else { return nil }
        return head.dropFirst(16).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func label(for cwd: String) -> String {
        if let root = root(of: cwd) { return root.lastPathComponent }
        let start = URL(fileURLWithPath: cwd, isDirectory: true)
        return start.lastPathComponent.isEmpty ? cwd : start.lastPathComponent
    }
}
