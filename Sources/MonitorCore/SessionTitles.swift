import Foundation

/// Sohbet başlıklarını sağlayıcıların kendi kayıtlarından okur. Başlıklar veritabanına yazılmaz.
public actor SessionTitles {
    private struct Stamp: Equatable {
        let size: Int
        let modified: Date
    }

    private struct Entry {
        let file: URL
        var stamp: Stamp
        var title: String?
    }

    private let claudeHome: URL
    private let codexHome: URL
    private var claude: [String: Entry] = [:]
    private var codexStamp: Stamp?
    private var codex: [String: String] = [:]

    public init(claudeHome: URL = ClaudeTranscript.home, codexHome: URL = CodexHookConfiguration.home) {
        self.claudeHome = claudeHome
        self.codexHome = codexHome
    }

    public func labels(for sessions: [AgentSession]) -> [AgentSessionID: SessionLabel] {
        loadCodexIndex()
        return Dictionary(sessions.map { session in
            let title = switch session.id.provider {
            case .claude: claudeTitle(session.id.nativeID)
            case .codex: codex[session.id.nativeID]
            }
            return (session.id, SessionLabel(title: title, branch: ProjectContext.branch(for: session.cwd)))
        }, uniquingKeysWith: { first, _ in first })
    }

    private func claudeTitle(_ id: String) -> String? {
        guard UUID(uuidString: id) != nil,
              let file = claude[id]?.file ?? ClaudeTranscript.file(for: id, home: claudeHome),
              let stamp = Self.stamp(of: file) else {
            return claude.removeValue(forKey: id)?.title
        }
        if let entry = claude[id], entry.stamp == stamp { return entry.title }
        // Başlık satırları kaydın sonuna düzenli olarak yeniden yazılır. Bulunamazsa son bilinen başlık korunur.
        let title = Self.lastTitle(in: file) ?? claude[id]?.title
        claude[id] = Entry(file: file, stamp: stamp, title: title)
        return title
    }

    private static func lastTitle(in file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let limit: UInt64 = 262_144
        guard let end = try? handle.seekToEnd(),
              (try? handle.seek(toOffset: end > limit ? end - limit : 0)) != nil,
              let data = try? handle.readToEnd() else { return nil }
        var generated: String?
        for line in data.split(separator: 10).reversed() where line.count < 4_096 {
            guard let row = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else { continue }
            switch row["type"] as? String {
            case "custom-title":
                if let title = clean(row["customTitle"]) { return title }
            case "ai-title":
                if generated == nil { generated = clean(row["aiTitle"]) }
            default: continue
            }
        }
        return generated
    }

    private func loadCodexIndex() {
        let file = codexHome.appending(path: "session_index.jsonl")
        let stamp = Self.stamp(of: file)
        guard stamp != codexStamp else { return }
        codexStamp = stamp
        codex = [:]
        guard let data = try? Data(contentsOf: file) else { return }
        for line in data.split(separator: 10) {
            guard let row = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let id = row["id"] as? String, let title = Self.clean(row["thread_name"]) else { continue }
            codex[id.lowercased()] = title
        }
    }

    private static func stamp(of file: URL) -> Stamp? {
        guard let values = try? FileManager.default.attributesOfItem(atPath: file.path),
              let size = values[.size] as? Int, let modified = values[.modificationDate] as? Date else { return nil }
        return Stamp(size: size, modified: modified)
    }

    private static func clean(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let title = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return title.isEmpty ? nil : String(title.prefix(100))
    }
}

public struct SessionLabel: Equatable, Sendable {
    public let title: String?
    public let branch: String?
}
