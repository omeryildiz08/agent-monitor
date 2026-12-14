import Darwin
import Foundation

public struct ClaudeHookConfiguration: Sendable {
    public enum Status: Equatable, Sendable {
        case disconnected, connected, needsUpdate, disabled
    }

    public enum QuotaStatus: Equatable, Sendable {
        case disconnected, connected, needsUpdate, custom
    }

    private static let managedArgument = "--agent-monitor-managed"
    private static let quotaArgument = "--agent-monitor-claude-quota"
    private let file: URL
    private let helper: URL
    private let dataDirectory: String?

    public init(file: URL, helper: URL, dataDirectory: String? = nil) {
        self.file = file.resolvingSymlinksInPath()
        self.helper = helper
        self.dataDirectory = dataDirectory
    }

    public func status() throws -> Status {
        try status(in: read().settings)
    }

    public func quotaStatus() throws -> QuotaStatus {
        quotaStatus(in: try read().settings)
    }

    public func setQuotaEnabled(_ enabled: Bool) throws {
        let original = try read()
        var settings = original.settings
        let previous = quotaStatus(in: settings)
        if enabled {
            if previous == .connected { return }
            guard previous != .custom else {
                throw MonitorError("Claude Code’da özel bir durum satırı zaten tanımlı.")
            }
            guard FileManager.default.isExecutableFile(atPath: helper.path) else {
                throw MonitorError("Kota yardımcı programı bulunamadı. Derlenen .app paketini aç.")
            }
            settings["statusLine"] = ["type": "command", "command": quotaCommand]
        } else {
            guard previous == .connected || previous == .needsUpdate else { return }
            settings.removeValue(forKey: "statusLine")
        }
        try write(settings, replacing: original.bytes)
    }

    public func setConnected(_ connected: Bool) throws {
        let original = try read()
        let previous = try status(in: original.settings)
        if connected {
            guard previous != .disabled else {
                throw MonitorError("Claude Code ayarındaki disableAllHooks açık.")
            }
            guard FileManager.default.isExecutableFile(atPath: helper.path) else {
                throw MonitorError("Hook yardımcı programı bulunamadı. Derlenen .app paketini aç.")
            }
            if previous == .connected { return }
        }

        var settings = original.settings
        var hooks = try hookDictionary(in: settings)
        for event in ClaudeLifecycleEvent.allCases {
            let before = try groups(for: event, in: hooks)
            var after: [[String: Any]] = []
            for var group in before {
                guard let handlers = group["hooks"] as? [[String: Any]] else {
                    throw MonitorError("Claude Code hook ayarındaki bir grup okunamadı.")
                }
                let preserved = handlers.filter { !Self.isManaged($0) }
                if preserved.count < handlers.count {
                    guard !preserved.isEmpty else { continue }
                    group["hooks"] = preserved
                }
                after.append(group)
            }
            if connected { after.append(handlerGroup) }
            if connected || before.contains(where: Self.hasManagedHandler) {
                hooks[event.rawValue] = after.isEmpty ? nil : after
            }
        }

        if hooks.isEmpty { settings.removeValue(forKey: "hooks") }
        else { settings["hooks"] = hooks }
        if NSDictionary(dictionary: settings).isEqual(to: original.settings) { return }
        try write(settings, replacing: original.bytes)
    }

    private func write(_ settings: [String: Any], replacing bytes: Data?) throws {
        let directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let output = try Self.json(settings)
        let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw MonitorError("Claude Code kullanıcı ayarının klasörü açılamadı.")
        }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0,
              try Self.existingData(at: file) == bytes else {
            throw MonitorError("Claude Code ayarı değişiyor. Bağlantı işlemini tekrar dene.")
        }
        try Data((output + "\n").utf8).write(to: file, options: .atomic)
    }

    private var quotaCommand: String {
        Self.command(helper: helper, dataDirectory: dataDirectory) + " " + Self.quotaArgument
    }

    private func quotaStatus(in settings: [String: Any]) -> QuotaStatus {
        guard let line = settings["statusLine"] else { return .disconnected }
        guard let setting = line as? [String: Any], setting["type"] as? String == "command",
              let command = setting["command"] as? String, command.hasSuffix(" " + Self.quotaArgument) else {
            return .custom
        }
        return command == quotaCommand ? .connected : .needsUpdate
    }

    private var handlerGroup: [String: Any] {
        let command = Self.command(helper: helper, dataDirectory: dataDirectory) + " " + Self.managedArgument
        let handler: [String: Any] = ["type": "command", "command": command, "timeout": 5]
        return ["hooks": [handler]]
    }

    private func status(in settings: [String: Any]) throws -> Status {
        let disabled = settings["disableAllHooks"] as? Bool == true
        if disabled { return .disabled }
        let hooks = try hookDictionary(in: settings)
        let expected = (handlerGroup["hooks"] as? [[String: Any]])?.first?["command"] as? String
        var matches = 0
        var anyManaged = false
        for event in ClaudeLifecycleEvent.allCases {
            let groups = try groups(for: event, in: hooks)
            let managed = groups.flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }.filter(Self.isManaged)
            anyManaged = anyManaged || !managed.isEmpty
            if managed.count == 1, managed[0]["command"] as? String == expected { matches += 1 }
        }
        if matches == ClaudeLifecycleEvent.allCases.count { return .connected }
        return anyManaged ? .needsUpdate : .disconnected
    }

    private func read() throws -> (settings: [String: Any], bytes: Data?) {
        let data = try Self.existingData(at: file)
        guard let data else { return ([:], nil) }
        guard let settings = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw MonitorError("Claude Code kullanıcı ayarı okunamadı. settings.json biçimini kontrol et.")
        }
        return (settings, data)
    }

    private func hookDictionary(in settings: [String: Any]) throws -> [String: Any] {
        guard let value = settings["hooks"] else { return [:] }
        guard let hooks = value as? [String: Any] else {
            throw MonitorError("Claude Code kullanıcı ayarındaki hooks alanı okunamadı.")
        }
        return hooks
    }

    private func groups(for event: ClaudeLifecycleEvent, in hooks: [String: Any]) throws -> [[String: Any]] {
        guard let value = hooks[event.rawValue] else { return [] }
        guard let groups = value as? [[String: Any]] else {
            throw MonitorError("Claude Code kullanıcı ayarındaki \(event.rawValue) hook listesi okunamadı.")
        }
        return groups
    }

    private static func existingData(at file: URL) throws -> Data? {
        do { return try Data(contentsOf: file) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    private static func hasManagedHandler(_ group: [String: Any]) -> Bool {
        (group["hooks"] as? [[String: Any]])?.contains(where: isManaged) == true
    }

    private static func isManaged(_ handler: [String: Any]) -> Bool {
        handler["type"] as? String == "command" &&
            (handler["command"] as? String)?.hasSuffix(" " + managedArgument) == true
    }

    private static func command(helper: URL, dataDirectory: String?) -> String {
        var arguments = [helper.path]
        if let dataDirectory { arguments += ["--data-dir", dataDirectory] }
        return arguments.map { "'" + $0.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }
            .joined(separator: " ")
    }

    private static func json(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        return String(decoding: data, as: UTF8.self)
    }
}
