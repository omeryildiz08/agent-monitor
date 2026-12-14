import AppKit
import MonitorCore
import SwiftUI
import UserNotifications

@main
struct AgentMonitorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MonitorMenu(model: delegate.model)
                .frame(width: 354)
        } label: {
            let attention = delegate.model.sessions.contains(where: \.needsAttention)
            Image(nsImage: attention ? RobotMark.attentive : RobotMark.idle)
                .accessibilityLabel(attention ? "Agent Monitor, ilgini bekleyen oturum var" : "Agent Monitor")
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let model = MonitorModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: "claude-stop",
                actions: [
                    UNNotificationAction(identifier: "claude-review", title: "Claude’a incelet"),
                    UNNotificationAction(identifier: "prepare-review", title: "Codex’e gönder", options: .foreground),
                    UNNotificationAction(identifier: "open-claude", title: "Oturumu aç", options: .foreground),
                ],
                intentIdentifiers: []
            ),
            UNNotificationCategory(
                identifier: "claude-stop-id",
                actions: [
                    UNNotificationAction(identifier: "claude-review", title: "Claude’a incelet"),
                    UNNotificationAction(identifier: "prepare-review", title: "Codex’e gönder", options: .foreground),
                    UNNotificationAction(identifier: "copy-claude", title: "Oturum kimliğini kopyala", options: .foreground),
                ],
                intentIdentifiers: []
            ),
            UNNotificationCategory(
                identifier: "codex-stop",
                actions: [
                    UNNotificationAction(identifier: "open-codex", title: "Codex sohbetini aç", options: .foreground),
                ],
                intentIdentifiers: []
            ),
            UNNotificationCategory(
                identifier: "agent-waiting",
                actions: [
                    UNNotificationAction(identifier: "open-waiting", title: "Oturumu aç", options: .foreground),
                ],
                intentIdentifiers: []
            ),
            UNNotificationCategory(
                identifier: "claude-review-done",
                actions: [
                    UNNotificationAction(identifier: "forward-findings", title: "Bulguları oturuma gönder", options: .foreground),
                    UNNotificationAction(identifier: "show-review", title: "Sonucu göster", options: .foreground),
                ],
                intentIdentifiers: []
            ),
        ])
        model.start()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let stopID = response.notification.request.identifier
        let category = response.notification.request.content.categoryIdentifier
        if category == "agent-waiting" || category == "claude-review-done" {
            guard response.actionIdentifier != UNNotificationDismissActionIdentifier else { return }
            if category == "agent-waiting" { await model.openSession(notice: stopID) }
            else {
                let id = String(stopID.dropFirst(MonitorModel.reviewNoticePrefix.count))
                if response.actionIdentifier == "forward-findings" { await model.forwardFindings(id) }
                else { await model.openReview(id) }
            }
            return
        }
        if category == "codex-stop" {
            if response.actionIdentifier == "open-codex" || response.actionIdentifier == UNNotificationDefaultActionIdentifier {
                await model.openCodexCompletion(stopID)
            }
            return
        }
        switch response.actionIdentifier {
        case "claude-review": await model.reviewWithClaude(stopID)
        case "prepare-review": await model.openReview(stopID)
        case "open-claude", "copy-claude", UNNotificationDefaultActionIdentifier:
            await model.openOrCopyClaude(fromStop: stopID)
        default: break
        }
    }
}
