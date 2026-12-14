import AppKit
import MonitorCore
import SwiftUI
import UserNotifications

enum ReviewDestination {
    case existing(UUID)
    case new
}

@MainActor
@Observable
final class MonitorModel {
    private let options = MonitorOptions()
    private var store: MonitorStore?
    private var reviewWindow: NSWindow?
    private var loop: Task<Void, Never>?
    private var sending: Set<String> = []

    private(set) var sessions: [AgentSession] = []
    private(set) var claudeConnection: ClaudeHookConfiguration.Status?
    private(set) var codexConnection: CodexHookConfiguration.Status?
    private(set) var changingConnection = false
    private(set) var changingCodexConnection = false
    private(set) var authorization: UNAuthorizationStatus = .notDetermined
    var feedback: String?
    var canConfigureProviders: Bool { !options.usesCustomDataDirectory }

    private var claudeConfiguration: ClaudeHookConfiguration {
        let fm = FileManager.default
        let directory = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].flatMap { path in
            path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : nil
        } ?? fm.homeDirectoryForCurrentUser.appending(path: ".claude", directoryHint: .isDirectory)
        return ClaudeHookConfiguration(
            file: directory.appending(path: "settings.json"),
            helper: Bundle.main.bundleURL.appending(path: "Contents/Helpers/agent-monitor-hook")
        )
    }

    private var codexConfiguration: CodexHookConfiguration {
        CodexHookConfiguration(
            file: CodexHookConfiguration.home.appending(path: "hooks.json"),
            helper: Bundle.main.bundleURL.appending(path: "Contents/Helpers/agent-monitor-hook")
        )
    }

    func start() {
        loop = Task {
            while !Task.isCancelled {
                do {
                    if store == nil { store = try MonitorStore(directory: options.dataDirectory) }
                    try store?.resolveInterruptedSends()
                    try refresh()
                    await deliverNotifications()
                } catch {
                    feedback = error.localizedDescription
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func requestNotifications() {
        Task {
            do {
                let center = UNUserNotificationCenter.current()
                _ = try await center.requestAuthorization(options: [.alert, .sound])
                authorization = await center.notificationSettings().authorizationStatus
            } catch {
                feedback = error.localizedDescription
            }
        }
    }

    func refreshClaudeConnection() {
        guard canConfigureProviders else { return }
        do { claudeConnection = try claudeConfiguration.status() }
        catch {
            claudeConnection = nil
            feedback = error.localizedDescription
        }
    }

    func setClaudeConnected(_ connect: Bool) {
        guard canConfigureProviders, !changingConnection else { return }
        changingConnection = true
        let configuration = claudeConfiguration
        Task {
            defer { changingConnection = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try configuration.setConnected(connect)
                }.value
                feedback = nil
                refreshClaudeConnection()
            } catch {
                feedback = error.localizedDescription
            }
        }
    }

    func refreshCodexConnection() {
        guard canConfigureProviders else { return }
        do { codexConnection = try codexConfiguration.status() }
        catch {
            codexConnection = nil
            feedback = error.localizedDescription
        }
    }

    func setCodexConnected(_ connect: Bool) {
        guard canConfigureProviders, !changingCodexConnection else { return }
        changingCodexConnection = true
        let configuration = codexConfiguration
        Task {
            defer { changingCodexConnection = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try configuration.setConnected(connect)
                }.value
                feedback = nil
                refreshCodexConnection()
            } catch {
                feedback = error.localizedDescription
            }
        }
    }

    func openReview(_ id: String) {
        guard let activity = activity(id) else { return }
        let view = ReviewView(model: self, stop: activity.stop)
        let controller = NSHostingController(rootView: view)
        let window = reviewWindow ?? NSWindow(contentViewController: controller)
        window.contentViewController = controller
        window.title = "Kod incelemesi"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        if reviewWindow == nil { window.center() }
        reviewWindow = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func openOrCopyClaude(fromStop id: String) {
        guard let stop = activity(id)?.stop else { return }
        switch stop.surface {
        case .vscode: openClaude(sessionID: stop.sessionID.uuidString)
        case .terminal, .unknown: copySessionID(stop.sessionID.uuidString)
        }
    }

    func openClaude(sessionID: String) {
        guard let url = ClaudeStop.vscodeURL(sessionID: sessionID) else { return }
        if !NSWorkspace.shared.open(url) {
            let alert = NSAlert()
            alert.messageText = "Claude oturumu açılamadı"
            alert.informativeText = "VS Code ve Claude Code uzantısının kurulu olduğunu kontrol et."
            NSApp.activate()
            alert.runModal()
        }
    }

    func copySessionID(_ id: String) {
        NSPasteboard.general.clearContents()
        _ = NSPasteboard.general.setString(id.lowercased(), forType: .string)
    }

    func activity(_ id: String) -> Activity? {
        if let cached = sessions.lazy.compactMap(\.latestResponse).first(where: { $0.id == id }) { return cached }
        return try? store?.activity(id)
    }

    func isSending(_ id: String) -> Bool { sending.contains(id) }

    func codexAccountQuota() async throws -> AccountQuota {
        let options = options
        return try await Task.detached(priority: .utility) {
            try CodexClient(options: options).accountQuota()
        }.value
    }

    func claudeAccountQuota() throws -> AccountQuota? {
        try store?.claudeQuota()
    }

    func claudeQuotaStatus() throws -> ClaudeHookConfiguration.QuotaStatus? {
        try canConfigureProviders ? claudeConfiguration.quotaStatus() : nil
    }

    func setClaudeQuotaEnabled(_ enabled: Bool) async throws {
        guard canConfigureProviders else { return }
        let configuration = claudeConfiguration
        try await Task.detached(priority: .userInitiated) {
            try configuration.setQuotaEnabled(enabled)
        }.value
    }

    func codexThreads(repo: GitContext, cwd: String, cursor: String?) async throws -> CodexThreadPage {
        let options = options
        return try await Task.detached(priority: .userInitiated) {
            try CodexClient(options: options).threads(repo: repo, cwd: cwd, cursor: cursor)
        }.value
    }

    func openCodex(threadID: UUID) {
        guard let url = CodexThread.vscodeURL(for: threadID), NSWorkspace.shared.open(url) else {
            feedback = "Codex sohbeti açılamadı. VS Code penceresindeki Codex geçmişini kontrol et."
            return
        }
    }

    func openCodexCompletion(_ id: String) {
        guard let completion = try? store?.codexCompletion(id) else { return }
        if let uuid = UUID(uuidString: completion.sessionID) {
            openCodex(threadID: uuid)
        } else {
            copySessionID(completion.sessionID)
        }
    }

    func send(stop: ClaudeStop, target: ReviewDestination, preview: GitContext, scope: ReviewScope) async throws {
        guard let store else { throw MonitorError("Yerel kayıtlar hazır değil.") }
        guard sending.insert(stop.id).inserted else { return }
        defer { sending.remove(stop.id) }
        let dispatch = ReviewDispatch(store: store, options: options)
        let sent = try await Task.detached(priority: .userInitiated) {
            switch target {
            case .existing(let id): try dispatch.send(stop: stop, target: id, preview: preview, scope: scope)
            case .new: try dispatch.sendNew(stop: stop, preview: preview, scope: scope)
            }
        }.value
        try refresh()
        if sent, case .existing(let id) = target, activity(stop.id)?.review?.state == .queued {
            openCodex(threadID: id)
        }
    }

    func confirm(_ id: String, state: ReviewState) throws {
        try store?.confirm(id, state: state)
        try refresh()
    }

    private func refresh() throws {
        sessions = try store?.sessions() ?? []
    }

    private func deliverNotifications() async {
        guard let store else { return }
        let center = UNUserNotificationCenter.current()
        authorization = await center.notificationSettings().authorizationStatus
        guard authorization == .authorized || authorization == .provisional else { return }
        do {
            for event in try store.unnotified() {
                let content = UNMutableNotificationContent()
                content.title = "Claude yanıtı hazır"
                content.body = "\(event.projectName) · Oturum \(event.sessionID.uuidString.prefix(8).lowercased())"
                content.categoryIdentifier = event.surface == .vscode ? "claude-stop" : "claude-stop-id"
                content.sound = .default
                try await center.add(UNNotificationRequest(identifier: event.id, content: content, trigger: nil))
                try store.markNotified(event.id)
            }
            for event in try store.unnotifiedCodex() {
                let content = UNMutableNotificationContent()
                content.title = "Codex yanıtı hazır"
                content.body = "\(event.projectName) · Oturum \(event.sessionID.prefix(8))"
                content.categoryIdentifier = "codex-stop"
                content.sound = .default
                try await center.add(UNNotificationRequest(identifier: event.id, content: content, trigger: nil))
                try store.markCodexNotified(event.id)
            }
        } catch {
            feedback = "Bildirim gönderilemedi. \(error.localizedDescription)"
        }
    }
}
