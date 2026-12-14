import Darwin
import Foundation

public enum ReviewScope: String, CaseIterable, Codable, Identifiable, Sendable {
    case workingTree, lastCommit

    public var id: Self { self }
    public var title: String {
        switch self {
        case .workingTree: "Commit edilmemiş değişiklikler"
        case .lastCommit: "Son commit"
        }
    }

    public var detail: String {
        switch self {
        case .workingTree: "Stage edilmiş, stage edilmemiş ve izlenmeyen dosyalar."
        case .lastCommit: "HEAD commit’inin getirdiği değişiklikler."
        }
    }
}

public struct GitContext: Equatable, Sendable {
    public let root: String
    public let branch: String
    public let head: String?
    public var name: String { URL(fileURLWithPath: root).lastPathComponent }

    public static func read(in cwd: String) throws -> GitContext {
        let git = URL(fileURLWithPath: "/usr/bin/git")
        let folder = URL(fileURLWithPath: cwd, isDirectory: true)
        func run(_ arguments: [String]) throws -> CommandOutput {
            try LocalCommand.run(git, arguments, cwd: folder, timeout: 5)
        }

        let root = try run(["rev-parse", "--show-toplevel"])
        guard root.status == 0, root.text.hasPrefix("/") else {
            throw MonitorError("Claude oturumunun klasöründe bir Git çalışma ağacı bulunamadı.")
        }
        let branch = try run(["symbolic-ref", "--quiet", "--short", "HEAD"])
        let head = try run(["rev-parse", "--verify", "--quiet", "HEAD"])
        guard branch.status == 0 || head.status == 0 else {
            throw MonitorError("Git branch bilgisi okunamadı.")
        }
        return GitContext(
            root: root.text.trimmingCharacters(in: .newlines),
            branch: branch.status == 0 ? branch.text.trimmingCharacters(in: .newlines) : "Detached HEAD",
            head: head.status == 0 ? head.text.trimmingCharacters(in: .newlines) : nil
        )
    }

    public func reviewMessage(scope: ReviewScope, reference: String) throws -> String {
        let scopeText: String
        switch scope {
        case .workingTree:
            scopeText = "İnceleme kapsamı commit edilmemiş değişikliklerdir. Stage edilmiş, stage edilmemiş ve izlenmeyen dosyaları kontrol et."
        case .lastCommit:
            guard let head else { throw MonitorError("Bu repoda incelenecek bir commit yok.") }
            scopeText = "Yalnızca \(head) commit’inin getirdiği değişiklikleri incele."
        }

        return """
        Agent Monitor · Review \(reference)
        Git çalışma ağacı: \(String(reflecting: root))
        Onaylanan branch: \(String(reflecting: branch))

        Bu çalışma ağacını ve branch’i doğrula. Branch farklıysa dur ve bildir.
        \(scopeText)
        Kod incelemesi yap. Dosyaları değiştirme. Bulguları önem, dosya ve satır bilgisiyle bildir.
        """
    }
}

public struct CodexClient: Sendable {
    public let executable: URL
    public let socket: String?

    public init(options: MonitorOptions) throws {
        let fm = FileManager.default
        if let path = options.codexExecutable {
            guard path.hasPrefix("/"), fm.isExecutableFile(atPath: path) else {
                throw MonitorError("Seçilen Codex CLI yürütülemiyor.")
            }
            executable = URL(fileURLWithPath: path)
        } else {
            let extensions = fm.homeDirectoryForCurrentUser.appending(path: ".vscode/extensions")
            let candidates = (try? fm.contentsOfDirectory(at: extensions, includingPropertiesForKeys: nil)) ?? []
            let binaries = candidates
                .filter { $0.lastPathComponent.hasPrefix("openai.chatgpt-") }
                .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }
                .map { $0.appending(path: "bin/macos-aarch64/codex") }
            guard let cli = binaries.first(where: { fm.isExecutableFile(atPath: $0.path) }) else {
                throw MonitorError("VS Code uzantısının ARM64 Codex CLI dosyası bulunamadı.")
            }
            executable = cli
        }
        if let path = options.codexSocket, !path.hasPrefix("/") {
            throw MonitorError("Codex soketi için mutlak bir dosya yolu gir.")
        }
        socket = options.codexSocket
    }

    public func queue(target: UUID, message: String, repository: String) throws -> UUID {
        var arguments = ["queue", "--thread", target.uuidString.lowercased(), "--message", message]
        if let socket { arguments += ["--remote", "unix://\(socket)"] }
        let result = try LocalCommand.run(
            executable, arguments, cwd: URL(fileURLWithPath: repository, isDirectory: true), timeout: 30
        )
        guard result.status == 0,
              let receipt = Self.receipt(in: result.text, target: target) else {
            let detail = result.text.split(whereSeparator: \.isNewline).last.map { String($0.prefix(240)) }
            let fallback = "Codex CLI beklenen kuyruk onayını döndürmedi."
            throw MonitorError(detail ?? fallback)
        }
        return receipt
    }

    static func receipt(in output: String, target: UUID) -> UUID? {
        return output.split(whereSeparator: \.isNewline).compactMap { line -> UUID? in
            let tokens = line.split(separator: " ")
            guard tokens.count == 6, tokens[0] == "Queued", tokens[1] == "message",
                  tokens[3] == "for", tokens[4] == "thread", tokens[5].last == ".",
                  UUID(uuidString: String(tokens[5].dropLast())) == target else { return nil }
            return UUID(uuidString: String(tokens[2]))
        }.first
    }
}

public struct ReviewDispatch: Sendable {
    public let store: MonitorStore
    public let options: MonitorOptions

    public init(store: MonitorStore, options: MonitorOptions) {
        self.store = store
        self.options = options
    }

    @discardableResult
    public func send(stop: ClaudeStop, target: UUID, preview: GitContext, scope: ReviewScope) throws -> Bool {
        let cli = try CodexClient(options: options)
        let message = try validatedMessage(stop: stop, preview: preview, scope: scope)
        guard let review = try store.claim(stopID: stop.id, target: target, repo: preview, scope: scope) else {
            return false
        }
        let receipt: UUID
        do {
            receipt = try cli.queue(target: target, message: message, repository: preview.root)
        } catch {
            try store.finish(review.stopID, receipt: nil, issue: error.localizedDescription)
            return true
        }
        try store.finish(review.stopID, receipt: receipt)
        return true
    }

    @discardableResult
    public func sendNew(stop: ClaudeStop, preview: GitContext, scope: ReviewScope) throws -> Bool {
        let cli = try CodexClient(options: options)
        let message = try validatedMessage(stop: stop, preview: preview, scope: scope)
        guard try store.claim(stopID: stop.id, target: nil, repo: preview, scope: scope) != nil else { return false }

        let result: CodexTurnResult
        do {
            result = try cli.runNewReview(message: message, repository: preview.root) { id in
                try store.assignNewThread(stop.id, threadID: id)
            } turnStarted: { id in
                try store.recordNewTurn(stop.id, turnID: id)
            }
        } catch {
            let state: ReviewState = error is CodexRequestError ? .failed : .unknown
            try store.finishNewReview(stop.id, state: state, issue: error.localizedDescription)
            return true
        }

        let state: ReviewState = result.status == "completed" ? .completed : .failed
        let issue = result.issue ?? (result.status == "interrupted" ? "Codex inceleme turunu kesti." : nil)
        try store.finishNewReview(stop.id, state: state, turnID: result.id, issue: issue.map { String($0.prefix(260)) })
        return true
    }

    private func validatedMessage(stop: ClaudeStop, preview: GitContext, scope: ReviewScope) throws -> String {
        guard try GitContext.read(in: stop.cwd) == preview else {
            throw MonitorError("Git bağlamı değişti. Yeni kapsamı kontrol edip tekrar onayla.")
        }
        return try preview.reviewMessage(scope: scope, reference: String(stop.id.prefix(12)))
    }
}

private struct CommandOutput {
    let status: Int32
    let text: String
}

private enum LocalCommand {
    static func run(_ executable: URL, _ arguments: [String], cwd: URL, timeout: Int) throws -> CommandOutput {
        let process = Process()
        let filename = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        guard FileManager.default.createFile(atPath: filename.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw MonitorError("Komut için geçici çıktı dosyası oluşturulamadı.")
        }
        defer { try? FileManager.default.removeItem(at: filename) }
        let output = try FileHandle(forUpdating: filename)
        defer { try? output.close() }
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = cwd
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        try process.run()

        let deadline = DispatchWorkItem {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(timeout), execute: deadline)
        defer { deadline.cancel() }

        process.waitUntilExit()
        try output.seek(toOffset: 0)
        let bytes = try output.read(upToCount: 65_536) ?? Data()
        if process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL {
            throw MonitorError("Komut zaman aşımına uğradı. Codex oturumundan sonucu kontrol et.")
        }
        return CommandOutput(status: process.terminationStatus, text: String(decoding: bytes, as: UTF8.self))
    }
}
