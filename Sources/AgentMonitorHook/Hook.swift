import Foundation
import MonitorCore

@main
enum Hook {
    static func main() {
        let process = ProcessInfo.processInfo
        do {
            let options = MonitorOptions()
            if process.arguments.contains("--vscode-only"),
               process.environment["CLAUDE_CODE_ENTRYPOINT"] != "claude-vscode" {
                return
            }
            let input = FileHandle.standardInput.readDataToEndOfFile()
            if process.arguments.contains("--agent-monitor-codex") {
                if let event = try CodexSessionEvent.decode(
                    input, originator: process.environment["CODEX_INTERNAL_ORIGINATOR_OVERRIDE"]
                ) {
                    let store = try MonitorStore(directory: options.dataDirectory)
                    try store.ingest(event)
                    // Onay akışında boş çıktı, kararı tamamen Codex’e ve kullanıcıya bırakır.
                    if event.isPermissionRequest { return }
                }
                print("{}")
                return
            }
            if process.arguments.contains("--agent-monitor-claude-quota") {
                let quota = try AccountQuota.claude(from: input)
                guard !quota.windows.isEmpty else { return }
                let store = try MonitorStore(directory: options.dataDirectory)
                try store.recordClaudeQuota(quota)
                let labels = quota.windows.map { window in
                    let period = window.durationMinutes == 300 ? "5 sa" : "7 gün"
                    return "\(period) %\(Int(window.remainingPercent.rounded())) kaldı"
                }
                print(labels.joined(separator: " · "))
                return
            }
            guard let event = try ClaudeSessionEvent.decode(
                input, entrypoint: process.environment["CLAUDE_CODE_ENTRYPOINT"]
            ) else { return }
            let store = try MonitorStore(directory: options.dataDirectory)
            try store.ingest(event)
        } catch {
            FileHandle.standardError.write(Data("Agent Monitor: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
