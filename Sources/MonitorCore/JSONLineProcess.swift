import Darwin
import Foundation

/// Satır başına bir JSON nesnesi konuşan yerel alt süreç.
final class JSONLineProcess {
    private let name: String
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer = Data()
    private var closed = false

    init(name: String, executable: URL, arguments: [String], directory: String) throws {
        self.name = name
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
    }

    deinit { close() }

    func write(_ value: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: value)
        data.append(10)
        try input.fileHandleForWriting.write(contentsOf: data)
    }

    func next(before deadline: DispatchTime) throws -> [String: Any] {
        let fd = output.fileHandleForReading.fileDescriptor
        var chunk = [UInt8](repeating: 0, count: 8192)
        while DispatchTime.now() < deadline {
            if let newline = buffer.firstIndex(of: 10) {
                let row = buffer.prefix(upTo: newline)
                buffer.removeSubrange(...newline)
                if let message = (try? JSONSerialization.jsonObject(with: Data(row))) as? [String: Any] {
                    return message
                }
                continue
            }

            let now = DispatchTime.now().uptimeNanoseconds
            guard deadline.uptimeNanoseconds > now else { break }
            let milliseconds = (deadline.uptimeNanoseconds - now + 999_999) / 1_000_000
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, Int32(clamping: milliseconds))
            if ready < 0 && errno == EINTR { continue }
            if ready == 0 { break }
            guard ready > 0 else { throw MonitorError("\(name) bağlantısı okunamadı.") }
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw MonitorError("\(name) yanıt vermeden kapandı.") }
            buffer.append(contentsOf: chunk.prefix(count))
            guard buffer.count < 8_388_608 else { throw MonitorError("\(name) yanıtı çok büyük.") }
        }
        throw MonitorError("\(name) yanıtı zaman aşımına uğradı.")
    }

    func close() {
        guard !closed else { return }
        closed = true
        try? input.fileHandleForWriting.close()
        let child = process
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(2)) {
            if child.isRunning { child.terminate() }
        }
    }
}
