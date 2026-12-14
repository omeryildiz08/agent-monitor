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
