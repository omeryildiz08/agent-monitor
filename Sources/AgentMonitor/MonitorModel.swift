import AppKit
import MonitorCore
import SwiftUI
import UserNotifications

enum ReviewDestination {
    case existing(UUID)
    case new
    case claude
}

@MainActor
@Observable
final class MonitorModel {
    nonisolated static let reviewNoticePrefix = "review:"
    private static let waitingNoticePrefix = "waiting:"
    private static let stalledNoticePrefix = "stalled:"

    private let options = MonitorOptions()
    private var store: MonitorStore?
    private var reviewWindow: NSWindow?
    private var loop: Task<Void, Never>?
    private var sending: Set<String> = []
    private var sessionNotices: Set<String> = []
    private var quotaLoop: Task<Void, Never>?
    private let titles = SessionTitles()
    private var labelsReadAt = Date.distantPast
    private var codexConnectedAt: Date?
    private var codexLastEvent: Date?

    private(set) var sessions: [AgentSession] = []
    private(set) var labels: [AgentSessionID: SessionLabel] = [:]
    private(set) var claudeConnection: ClaudeHookConfiguration.Status?
    private(set) var codexConnection: CodexHookConfiguration.Status?
    private(set) var changingConnection = false
    private(set) var changingCodexConnection = false
    private(set) var authorization: UNAuthorizationStatus = .notDetermined
    var feedback: String?
    /// Codex, kullanıcı onaylayana kadar yeni hook’ları çalıştırmaz.
    var codexAwaitsApproval: Bool {
        guard codexConnection == .installed else { return false }
        guard let codexLastEvent else { return true }
        return codexConnectedAt.map { codexLastEvent < $0 } ?? false
    }
    var canConfigureProviders: Bool { !options.usesCustomDataDirectory }

    private var claudeConfiguration: ClaudeHookConfiguration {
        ClaudeHookConfiguration(
            file: ClaudeTranscript.home.appending(path: "settings.json"),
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
                    await refreshLabels()
                    await deliverNotifications()
                } catch {
                    feedback = error.localizedDescription
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
        // Kota ekranı kapalıyken de eşikleri izler. Kurulu olmayan veya yanıt vermeyen sağlayıcı sessizce atlanır.
        quotaLoop = Task {
            while !Task.isCancelled {
                _ = try? await liveClaudeQuota()
                _ = try? await codexAccountQuota()
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }

    private func refreshLabels() async {
        let missing = sessions.contains { labels[$0.id] == nil }
        guard missing || Date.now.timeIntervalSince(labelsReadAt) >= 10 else { return }
        labelsReadAt = .now
        let updated = await titles.labels(for: sessions)
        if updated != labels { labels = updated }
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
                codexConnectedAt = connect ? .now : nil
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

    func open(_ session: AgentSession) {
        if session.id.provider == .codex, let thread = UUID(uuidString: session.id.nativeID) {
            openCodex(threadID: thread)
        } else if session.id.provider == .claude && session.surface == .vscode {
            openClaude(sessionID: session.id.nativeID)
        } else {
            copySessionID(session.id.nativeID)
        }
    }

    func openSession(notice: String) {
        let matches = sessions.first {
            notice == Self.notice(Self.waitingNoticePrefix, $0) || notice == Self.notice(Self.stalledNoticePrefix, $0)
        }
        if let matches { open(matches) }
    }

    func dismiss(_ session: AgentSession) {
        do {
            try store?.dismiss(session.id)
            try refresh()
        } catch { feedback = error.localizedDescription }
    }

    func dismissEnded() {
        do {
            try store?.dismissEnded()
            try refresh()
        } catch { feedback = error.localizedDescription }
    }

    /// Tek tıkla, uygun kapsamı seçerek Claude subagent incelemesi başlatır.
    func reviewWithClaude(_ id: String) {
        guard let stop = activity(id)?.stop else { return }
        feedback = nil
        Task {
            do {
                let (git, scope) = try await Task.detached(priority: .userInitiated) {
                    let git = try GitContext.read(in: stop.cwd)
                    return (git, try git.suggestedScope())
                }.value
                try await send(stop: stop, target: .claude, preview: git, scope: scope)
            } catch { feedback = error.localizedDescription }
        }
    }

    func discardFailedReview(_ id: String) throws {
        try store?.discardFailedReview(id)
        try refresh()
    }

    func reviewResult(_ review: StoredReview) async -> String? {
        guard review.hasReadableResult, let session = review.targetThreadID else { return nil }
        let options = options
        return await Task.detached(priority: .userInitiated) {
            switch review.reviewer {
            case .claude: ClaudeTranscript.lastResponse(session: session)
            case .codex:
                review.turnID.flatMap { try? CodexClient(options: options).response(thread: session, turn: $0) }
            }
        }.value
    }

    /// Bulguları panoya alır ve asıl oturumu açar. Mesajı göndermek her zaman kullanıcıya kalır.
    func forward(_ findings: String, review: StoredReview, to stop: ClaudeStop) -> String {
        let message = review.forwardMessage(findings: findings)
        copy(message)
        guard stop.surface == .vscode,
              let url = ClaudeStop.vscodeURL(sessionID: stop.sessionID.uuidString, prompt: message),
              NSWorkspace.shared.open(url) else {
            return "Mesaj panoda. Asıl Claude oturumuna yapıştırıp gönder."
        }
        return "VS Code’da oturum açılıyor. Mesaj kutusu boşsa ⌘V ile yapıştır, kontrol edip gönder."
    }

    /// Bildirimden gelen istek. VS Code dışındaki oturumlarda sonraki adımı review penceresi gösterir.
    func forwardFindings(_ id: String) async {
        guard let activity = activity(id), let review = activity.review, activity.stop.surface == .vscode,
              let findings = await reviewResult(review) else { return openReview(id) }
        _ = forward(findings, review: review, to: activity.stop)
    }

    func copySessionID(_ id: String) {
        copy(id.lowercased())
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        _ = NSPasteboard.general.setString(text, forType: .string)
    }

    func activity(_ id: String) -> Activity? {
        if let cached = sessions.lazy.compactMap(\.latestResponse).first(where: { $0.id == id }) { return cached }
        return try? store?.activity(id)
    }

    func isSending(_ id: String) -> Bool { sending.contains(id) }

    func codexAccountQuota() async throws -> AccountQuota {
        let options = options
        let quota = try await Task.detached(priority: .utility) {
            try CodexClient(options: options).accountQuota()
        }.value
        try store?.recordQuotaAlerts(quota, provider: .codex)
        return quota
    }

    func liveClaudeQuota() async throws -> AccountQuota {
        let options = options
        let quota = try await Task.detached(priority: .utility) {
            try ClaudeClient(options: options).accountQuota()
        }.value
        try store?.recordClaudeQuota(quota)
        try store?.recordQuotaAlerts(quota, provider: .claude)
        return quota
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
            case .claude: try dispatch.sendClaude(stop: stop, preview: preview, scope: scope)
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
        codexLastEvent = try store?.lastEvent(from: .codex)
    }

    private static func notice(_ prefix: String, _ session: AgentSession) -> String {
        "\(prefix)\(session.id.provider.rawValue):\(session.id.nativeID)"
    }

    private func name(of session: AgentSession) -> String {
        labels[session.id]?.title.map { "\(session.projectName) · \($0)" } ?? session.projectName
    }

    private func deliverNotifications() async {
        guard let store else { return }
        let center = UNUserNotificationCenter.current()
        authorization = await center.notificationSettings().authorizationStatus
        guard authorization == .authorized || authorization == .provisional else { return }

        let current = Set(sessions.compactMap { session -> String? in
            if session.state == .waiting { return Self.notice(Self.waitingNoticePrefix, session) }
            return session.isStalled() ? Self.notice(Self.stalledNoticePrefix, session) : nil
        })
        let resolved = sessionNotices.subtracting(current)
        if !resolved.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: Array(resolved))
            sessionNotices.subtract(resolved)
        }
        do {
            for session in try store.unnotifiedWaiting() {
                let content = UNMutableNotificationContent()
                content.title = "\(session.id.provider.title) seni bekliyor"
                content.body = "\(name(of: session)) · \(session.waitingMessage ?? session.state.title)"
                content.categoryIdentifier = "agent-waiting"
                content.sound = .default
                let notice = Self.notice(Self.waitingNoticePrefix, session)
                try await center.add(UNNotificationRequest(identifier: notice, content: content, trigger: nil))
                sessionNotices.insert(notice)
                try store.markWaitingNotified(session)
            }
            for session in try store.unnotifiedStalled() {
                let content = UNMutableNotificationContent()
                content.title = "\(session.id.provider.title) takılmış olabilir"
                content.body = "\(name(of: session)) · \(session.minutesIdle()) dakikadır hareket yok"
                content.categoryIdentifier = "agent-waiting"
                content.sound = .default
                let notice = Self.notice(Self.stalledNoticePrefix, session)
                try await center.add(UNNotificationRequest(identifier: notice, content: content, trigger: nil))
                sessionNotices.insert(notice)
                try store.markStalledNotified(session)
            }
            for alert in try store.unnotifiedQuotaAlerts() {
                let content = UNMutableNotificationContent()
                content.title = "\(alert.provider.title) kotası azaldı"
                let reset = alert.window.resetsAt.map {
                    " · Sıfırlanma \($0.formatted(.dateTime.day().month().hour().minute()))"
                } ?? ""
                content.body = "\(alert.window.title) pencerede %\(Int(alert.window.remainingPercent.rounded())) kaldı\(reset)"
                content.sound = .default
                try await center.add(UNNotificationRequest(
                    identifier: "quota:\(alert.provider.rawValue):\(alert.window.id)", content: content, trigger: nil
                ))
                try store.markQuotaNotified(alert)
            }
            for activity in try store.unnotifiedClaudeReviews() {
                let content = UNMutableNotificationContent()
                content.title = activity.review?.state == .completed ? "Claude incelemesi hazır" : "Claude incelemesi tamamlanamadı"
                content.body = "\(activity.stop.projectName) · Review \(activity.id.prefix(12))"
                content.categoryIdentifier = "claude-review-done"
                content.sound = .default
                try await center.add(UNNotificationRequest(
                    identifier: Self.reviewNoticePrefix + activity.id, content: content, trigger: nil
                ))
                try store.markReviewNotified(activity.id)
            }
            for event in try store.unnotified() {
                let content = UNMutableNotificationContent()
                content.title = "Claude yanıtı hazır"
                content.body = sessions.first { $0.latestResponse?.id == event.id }.map(name(of:))
                    ?? "\(event.projectName) · Oturum \(event.sessionID.uuidString.prefix(8).lowercased())"
                content.categoryIdentifier = event.surface == .vscode ? "claude-stop" : "claude-stop-id"
                content.sound = .default
                try await center.add(UNNotificationRequest(identifier: event.id, content: content, trigger: nil))
                try store.markNotified(event.id)
            }
            for event in try store.unnotifiedCodex() {
                let content = UNMutableNotificationContent()
                content.title = "Codex yanıtı hazır"
                content.body = sessions.first { $0.id.provider == .codex && $0.id.nativeID == event.sessionID }.map(name(of:))
                    ?? "\(event.projectName) · Oturum \(event.sessionID.prefix(8))"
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
