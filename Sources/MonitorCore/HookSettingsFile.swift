import Darwin
import Foundation

struct HookSettingsFile: Sendable {
    let url: URL

    init(_ url: URL) {
        self.url = url.resolvingSymlinksInPath()
    }

    func read() throws -> (settings: [String: Any], bytes: Data?) {
        let bytes = try existingData()
        guard let bytes else { return ([:], nil) }
        guard let settings = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] else {
            throw MonitorError("Kullanıcı ayarı okunamadı. \(url.lastPathComponent) biçimini kontrol et.")
        }
        return (settings, bytes)
    }

    func write(_ settings: [String: Any], replacing bytes: Data?) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        var output = try JSONSerialization.data(
            withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        output.append(10)
        let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw MonitorError("Kullanıcı ayarının klasörü açılamadı.") }
        defer { close(descriptor) }
        let deadline = DispatchTime.now() + .milliseconds(250)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard (errno == EWOULDBLOCK || errno == EINTR), DispatchTime.now() < deadline else {
                throw MonitorError("Kullanıcı ayarı kilitli. Bağlantı işlemini tekrar dene.")
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        defer { flock(descriptor, LOCK_UN) }
        guard try existingData() == bytes else {
            throw MonitorError("Kullanıcı ayarı değişiyor. Bağlantı işlemini tekrar dene.")
        }
        try output.write(to: url, options: .atomic)
    }

    static func command(helper: URL, dataDirectory: String?) -> String {
        var arguments = [helper.path]
        if let dataDirectory { arguments += ["--data-dir", dataDirectory] }
        return arguments.map { "'" + $0.replacingOccurrences(of: "'", with: "'\"'\"'") + "'" }
            .joined(separator: " ")
    }

    private func existingData() throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }
}
