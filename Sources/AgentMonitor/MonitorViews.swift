import AppKit
import MonitorCore
import SwiftUI

private let accent = Color(nsColor: .controlAccentColor)

struct MonitorMenu: View {
    let model: MonitorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "bell.badge")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 35, height: 35)
                    .background(accent.opacity(0.12), in: .rect(cornerRadius: 10))
                Text("Agent Monitor").font(.system(size: 17, weight: .semibold))
                Spacer()
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Image(systemName: "power").frame(width: 24, height: 24)
                }
                .buttonStyle(.borderless)
                .help("Agent Monitor’dan çık")
                .accessibilityLabel("Çık")
            }

            if model.authorization == .notDetermined {
                Button("Bildirimleri etkinleştir", systemImage: "bell", action: model.requestNotifications)
                    .buttonStyle(.bordered)
            } else if model.authorization == .denied {
                Label("Bildirimleri Sistem Ayarları’ndan aç.", systemImage: "bell.slash")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if let feedback = model.feedback {
                Label(feedback, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            if model.canConfigureClaude {
                claudeConnection
            }

            if model.sessions.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "bubble.left").font(.title2).foregroundStyle(.secondary)
                    Text("Henüz oturum görünmüyor").fontWeight(.medium)
                    Text(model.claudeConnection == .connected
                         ? "Claude Code’da yeni bir oturum aç veya mevcut bir oturuma mesaj gönder."
                         : "Claude Code’u bu Mac için bir kez bağla.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 106)
            } else {
                Text("Oturumlar")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(model.sessions) { session in
                            SessionRow(session: session, model: model)
                        }
                    }
                }
                .frame(maxHeight: 410)
            }
        }
        .padding(16)
        .task { model.refreshClaudeConnection() }
    }

    private var claudeConnection: some View {
        HStack(spacing: 8) {
            Label("Claude Code", systemImage: "link")
                .font(.callout.weight(.medium))
            Spacer()
            if model.changingConnection {
                ProgressView().controlSize(.small)
            } else {
                switch model.claudeConnection {
                case .connected:
                    Menu("Bağlı") {
                        Button("Bağlantıyı kaldır") { model.setClaudeConnected(false) }
                    }
                    .fixedSize()
                case .needsUpdate:
                    Button("Bağlantıyı güncelle") { model.setClaudeConnected(true) }
                case .disconnected:
                    Button("Bu Mac’e bağla") { model.setClaudeConnected(true) }
                        .help("Claude Code kullanıcı ayarına yerel izleme hook’larını ekler.")
                case .disabled:
                    Text("Hook’lar kapalı").foregroundStyle(.secondary)
                case nil:
                    Button("Ayarı denetle", action: model.refreshClaudeConnection)
                }
            }
        }
    }
}

private struct SessionRow: View {
    let session: AgentSession
    let model: MonitorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(session.projectName)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .help(session.cwd)
                Spacer(minLength: 4)
                Text(session.state.title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(tint)
                    .help("Son gözlenen oturum durumu")
            }
            HStack {
                Text("\(session.id.provider.title) · \(session.surface.title)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 6)
                Text(session.observedAt, style: .time)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(session.id.nativeID.prefix(8))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .help(session.id.nativeID)
            }
            HStack {
                if let response = session.latestResponse {
                    if let review = response.review {
                        Button("Review ayrıntıları") { model.openReview(response.id) }
                            .buttonStyle(.bordered)
                        ReviewBadge(state: review.state)
                    } else if session.canPrepareReview {
                        Button("Review hazırla") { model.openReview(response.id) }
                            .buttonStyle(.bordered)
                    }
                }
                Spacer()
                if session.surface == .vscode {
                    Button("Oturumu aç", systemImage: "arrow.up.right") {
                        model.openClaude(sessionID: session.id.nativeID)
                    }
                    .buttonStyle(.borderless)
                    .labelStyle(.iconOnly)
                    .help("Claude oturumunu VS Code’da aç")
                } else {
                    Button("Oturum kimliğini kopyala", systemImage: "doc.on.doc") {
                        model.copySessionID(session.id.nativeID)
                    }
                    .buttonStyle(.borderless)
                    .labelStyle(.iconOnly)
                    .help("Oturum kimliğini kopyala")
                }
            }
        }
        .padding(11)
        .background(.primary.opacity(0.055), in: .rect(cornerRadius: 10))
    }

    private var tint: Color {
        switch session.state {
        case .responseReady: accent
        case .running: .green
        case .interrupted, .failed: .orange
        case .opened, .ended: .secondary
        }
    }
}

struct ReviewView: View {
    let model: MonitorModel
    let stop: ClaudeStop
    @State private var git: GitContext?
    @State private var target = ""
    @State private var scope: ReviewScope = .workingTree
    @State private var error: String?
    @State private var loading = false

    private var review: StoredReview? { model.activity(stop.id)?.review }
    private var targetID: UUID? { UUID(uuidString: target.trimmingCharacters(in: .whitespacesAndNewlines)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Kod incelemesi", systemImage: "checklist")
                    .font(.title3.weight(.semibold))
                Spacer()
                if let review {
                    ReviewBadge(state: review.state)
                } else {
                    Text("Review’a hazır").font(.callout).foregroundStyle(.secondary)
                }
            }

            if let review {
                submitted(review)
            } else {
                form
            }

            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        }
        .padding(20)
        .frame(width: 450)
        .fixedSize(horizontal: false, vertical: true)
        .task { if review == nil { await loadGit() } }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let git {
                metadata("Repo", git.root)
                metadata("Branch", git.branch)
                if scope == .lastCommit, let head = git.head { metadata("Commit", String(head.prefix(12))) }
            } else if loading {
                ProgressView("Git bağlamı okunuyor…").controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 5) {
                Picker("İnceleme kapsamı", selection: $scope) {
                    ForEach(ReviewScope.allCases) { item in
                        Text(item.title).tag(item)
                            .disabled(item == .lastCommit && git?.head == nil)
                    }
                }
                Text(scope.detail).font(.callout).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 5) {
                TextField("Codex oturum kimliği", text: $target, prompt: Text("Oturum UUID’sini yapıştır"))
                    .textFieldStyle(.roundedBorder)
                Text("VS Code’da aynı proje için açık olan Codex sohbetinin kimliğini gir.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Button("Kapat") { NSApp.keyWindow?.close() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if model.isSending(stop.id) { ProgressView().controlSize(.small) }
                Button("Kuyruğa gönder", action: send)
                    .buttonStyle(.borderedProminent)
                    .disabled(targetID == nil || git == nil || model.isSending(stop.id) || (scope == .lastCommit && git?.head == nil))
            }
        }
    }

    private func submitted(_ review: StoredReview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            metadata("Repo", review.repository)
            metadata("Branch", review.branch)
            metadata("Kapsam", review.scope.title)
            metadata("Codex oturumu", review.targetID)
            metadata("Review referansı", review.reference)

            switch review.state {
            case .sending:
                ProgressView("Codex kuyruk onayı bekleniyor…").controlSize(.small)
            case .queued, .unknown:
                Text("VS Code sohbetinde aynı review referansını gördüğünde teslimatı doğrula.")
                    .font(.callout).foregroundStyle(.secondary)
                if let issue = review.issue {
                    Text(issue).font(.callout).foregroundStyle(.orange).textSelection(.enabled)
                }
                Button("İsteği VS Code’da gördüm") { confirm(.visible) }
                    .buttonStyle(.borderedProminent)
            case .visible:
                Text("Codex bu istek için çalışmaya başladığında durumu doğrula.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Review’ın başladığını gördüm") { confirm(.started) }
                    .buttonStyle(.borderedProminent)
            case .started:
                Label("Başlangıcı VS Code’da doğruladın.", systemImage: "checkmark.circle.fill")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func metadata(_ label: String, _ value: String) -> some View {
        LabeledContent(label) {
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }

    private func confirm(_ state: ReviewState) {
        do { try model.confirm(stop.id, state: state) }
        catch { self.error = error.localizedDescription }
    }

    private func loadGit() async {
        let cwd = stop.cwd
        loading = true
        defer { loading = false }
        do {
            git = try await Task.detached(priority: .userInitiated) { try GitContext.read(in: cwd) }.value
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func send() {
        guard let targetID, let git else { return }
        let selectedScope = scope
        Task {
            do {
                try await model.send(stop: stop, target: targetID, preview: git, scope: selectedScope)
                error = nil
            } catch {
                await loadGit()
                self.error = error.localizedDescription
            }
        }
    }
}

private struct ReviewBadge: View {
    let state: ReviewState

    private var label: String {
        switch state {
        case .sending: "Gönderiliyor"
        case .queued: "Kuyruğa alındı"
        case .visible: "VS Code’da görüldü"
        case .started: "Review başladı"
        case .unknown: "Teslimat belirsiz"
        }
    }

    private var tint: Color {
        switch state {
        case .visible: accent
        case .queued, .sending: .secondary
        case .started: .green
        case .unknown: .orange
        }
    }

    var body: some View {
        Text(label)
            .font(.caption.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tint.opacity(0.12), in: .capsule)
    }
}
