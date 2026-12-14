import Foundation

public struct CodexHookConfiguration: Sendable {
    public enum Status: Equatable, Sendable {
        case disconnected, installed, needsUpdate
    }

    private static let marker = " --agent-monitor-codex"
    private let file: HookSettingsFile
    private let helper: URL
    private let command: String

    public static var home: URL {
        let path = ProcessInfo.processInfo.environment["CODEX_HOME"]
        if let path, path.hasPrefix("/") { return URL(fileURLWithPath: path, isDirectory: true) }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex", directoryHint: .isDirectory)
    }

    public init(file: URL, helper: URL, dataDirectory: String? = nil) {
        self.file = HookSettingsFile(file)
        self.helper = helper
        self.command = HookSettingsFile.command(helper: helper, dataDirectory: dataDirectory) + Self.marker
    }

    public func status() throws -> Status {
        try status(in: file.read().settings)
    }

    public func setConnected(_ connect: Bool) throws {
        let original = try file.read()
        if connect {
            guard FileManager.default.isExecutableFile(atPath: helper.path) else {
                throw MonitorError("Codex hook yardımcı programı bulunamadı. Derlenen .app paketini aç.")
            }
            if try status(in: original.settings) == .installed { return }
        }

        var settings = original.settings
        var hooks = try groups(in: settings)
        for event in CodexSessionEvent.Kind.allCases {
            guard connect || hooks[event.rawValue] != nil else { continue }
            var entries = try entries(for: event, in: hooks)
            var installed = false
            var emptied: Set<Int> = []
            for index in entries.indices {
                guard let handlers = entries[index]["hooks"] as? [[String: Any]] else {
                    throw MonitorError("Codex kullanıcı hook grubundaki komutlar okunamadı.")
                }
                let next = handlers.compactMap { handler -> [String: Any]? in
                    guard Self.isOwned(handler) else { return handler }
                    guard connect && !installed else { return nil }
                    installed = true
                    return ["type": "command", "command": command, "timeout": 3]
                }
                if next.isEmpty && !handlers.isEmpty { emptied.insert(index) }
                entries[index]["hooks"] = next
            }
            // Codex trust keys include the group index.
            while !entries.isEmpty && emptied.contains(entries.count - 1) { entries.removeLast() }
            if connect && !installed {
                entries.append(["hooks": [["type": "command", "command": command, "timeout": 3]]])
            }
            hooks[event.rawValue] = entries.isEmpty ? nil : entries
        }
        settings["hooks"] = hooks.isEmpty ? nil : hooks
        if NSDictionary(dictionary: settings).isEqual(to: original.settings) { return }
        try file.write(settings, replacing: original.bytes)
    }

    private func status(in settings: [String: Any]) throws -> Status {
        let hooks = try groups(in: settings)
        var found = 0
        var current = 0
        for event in CodexSessionEvent.Kind.allCases {
            let owned = try entries(for: event, in: hooks)
                .flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }.filter(Self.isOwned)
            found += owned.count
            if owned.count == 1 && owned.first?["command"] as? String == command { current += 1 }
        }
        if current == CodexSessionEvent.Kind.allCases.count { return .installed }
        return found == 0 ? .disconnected : .needsUpdate
    }

    private func groups(in settings: [String: Any]) throws -> [String: Any] {
        guard let value = settings["hooks"] else { return [:] }
        guard let groups = value as? [String: Any] else {
            throw MonitorError("Codex kullanıcı ayarındaki hooks alanı okunamadı.")
        }
        return groups
    }

    private func entries(for event: CodexSessionEvent.Kind, in hooks: [String: Any]) throws -> [[String: Any]] {
        guard let value = hooks[event.rawValue] else { return [] }
        guard let entries = value as? [[String: Any]] else {
            throw MonitorError("Codex kullanıcı ayarındaki \(event.rawValue) olay listesi okunamadı.")
        }
        return entries
    }

    private static func isOwned(_ handler: [String: Any]) -> Bool {
        handler["type"] as? String == "command" &&
            (handler["command"] as? String)?.hasSuffix(marker) == true
    }
}
