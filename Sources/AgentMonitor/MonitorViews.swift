import AppKit
import MonitorCore
import SwiftUI

private let accent = Color(nsColor: .controlAccentColor)

struct MonitorMenu: View {
    let model: MonitorModel
    @State private var tab: Tab = .sessions

    private enum Tab: Hashable { case sessions, quotas }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(nsImage: RobotMark.idle)
                    .foregroundStyle(.teal)
                    .frame(width: 35, height: 35)
                    .background(.teal.opacity(0.14), in: .rect(cornerRadius: 10))
                    .accessibilityHidden(true)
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

            Picker("Görünüm", selection: $tab) {
                Text("Oturumlar").tag(Tab.sessions)
                Text("Kota").tag(Tab.quotas)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if tab == .quotas {
                QuotaView(model: model)
            } else {
                sessionsTab
            }
        }
        .padding(16)
        .task {
            model.refreshClaudeConnection()
            model.refreshCodexConnection()
        }
    }

    private var sessionsTab: some View {
        VStack(alignment: .leading, spacing: 14) {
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
                    .fixedSize(horizontal: false, vertical: true)
            }

            if model.canConfigureProviders {
                claudeConnection
                codexConnection
            }

            if model.sessions.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "bubble.left").font(.title2).foregroundStyle(.secondary)
                    Text("Henüz oturum görünmüyor").fontWeight(.medium)
                    Text("Bağlı bir agent’ta yeni bir oturum aç veya mevcut bir sohbete mesaj gönder.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, minHeight: 106)
            } else {
                HStack {
                    Text("Oturumlar")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if model.sessions.contains(where: { $0.state == .ended }) {
                        Button("Kapananları kaldır", action: model.dismissEnded)
                            .buttonStyle(.borderless)
                            .font(.callout)
                            .help("Kapanan oturumları yalnızca bu listeden kaldırır.")
                    }
                }
                if model.sessions.count <= 3 {
                    sessionRows
                } else {
                    ScrollView { sessionRows }
                        .frame(height: 320)
                }
            }
        }
    }

    private var sessionRows: some View {
        VStack(spacing: 8) {
            ForEach(model.sessions) { session in
                SessionRow(session: session, model: model)
            }
        }
    }

    private var codexConnection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Label("Codex", systemImage: "link")
                    .font(.callout.weight(.medium))
                Spacer()
                if model.changingCodexConnection {
                    ProgressView().controlSize(.small)
                } else {
                    switch model.codexConnection {
                    case .installed:
                        Menu("Hook kurulu") {
                            Button("Bağlantıyı kaldır") { model.setCodexConnected(false) }
                        }
                        .fixedSize()
                    case .needsUpdate:
                        Button("Bağlantıyı güncelle") { model.setCodexConnected(true) }
                    case .disconnected:
                        Button("Bu Mac’e bağla") { model.setCodexConnected(true) }
                            .help("Codex kullanıcı ayarına yerel izleme hook’larını ekler.")
                    case nil:
                        Button("Ayarı denetle", action: model.refreshCodexConnection)
                    }
                }
            }
            if model.codexAwaitsApproval {
                Text("Son adım: Terminal’de Codex’i aç, /hooks yaz ve Agent Monitor komutlarını onayla. Onaylamazsan Codex oturumları ve bildirimleri eksik kalır.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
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
                Button { model.dismiss(session) } label: {
                    Image(systemName: "xmark").font(.caption)
                        .frame(width: 20, height: 18)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Listeden kaldır")
                .help("Listeden kaldır. Sohbet silinmez, yeni bir mesajla geri gelir.")
            }
            if let label = model.labels[session.id], let text = label.title ?? label.branch {
                Label(text, systemImage: label.title == nil ? "arrow.triangle.branch" : "text.bubble")
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(label.branch.map { "\(text)\nBranch: \($0)" } ?? text)
            }
            if session.isStalled() {
                Label("\(session.minutesIdle()) dakikadır hareket yok", systemImage: "zzz")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.orange)
                    .help("Agent kapanmış, uzun bir komut çalıştırıyor veya takılmış olabilir.")
            }
            if let message = session.waitingMessage {
                Label(message, systemImage: "hand.raised.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.orange)
            }
            HStack {
                Text(session.surface == .unknown ? session.id.provider.title : "\(session.id.provider.title) · \(session.surface.title)")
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
                        ReviewBadge(state: review.state, reviewer: review.reviewer)
                    } else if session.canPrepareReview {
                        Button("Claude’a incelet", systemImage: "sparkles") { model.reviewWithClaude(response.id) }
                            .buttonStyle(.bordered)
                            .disabled(model.isSending(response.id))
                            .help("Bu oturumun bağlamını taşıyan ayrı ve salt okunur bir Claude subagent’ı başlatır.")
                        Button("Review hazırla") { model.openReview(response.id) }
                            .buttonStyle(.bordered)
                            .help("Kapsamı ve hedefi seç.")
                    }
                }
                Spacer()
                if session.id.provider == .codex, let thread = UUID(uuidString: session.id.nativeID) {
                    Button("Codex sohbetini aç", systemImage: "arrow.up.right") {
                        model.openCodex(threadID: thread)
                    }
                    .buttonStyle(.borderless)
                    .labelStyle(.iconOnly)
                    .help("Codex sohbetini VS Code’da aç")
                } else if session.surface == .vscode {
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
        case .waiting, .interrupted, .failed: .orange
        case .opened, .ended: .secondary
        }
    }
}

struct ReviewView: View {
    let model: MonitorModel
    let stop: ClaudeStop
    @State private var git: GitContext?
    @State private var mode: DestinationMode = .existing
    @State private var targetID: UUID?
    @State private var threads: [CodexThread] = []
    @State private var nextCursor: String?
    @State private var historyError: String?
    @State private var loadingHistory = false
    @State private var scope: ReviewScope = .workingTree
    @State private var error: String?
    @State private var loading = false
    @State private var result: String?
    @State private var forwarded: String?

    private var review: StoredReview? { model.activity(stop.id)?.review }
    private var destination: ReviewDestination? {
        switch mode {
        case .existing: targetID.map(ReviewDestination.existing)
        case .new: .new
        case .claude: .claude
        }
    }

    private enum DestinationMode: Hashable {
        case existing, new, claude
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Kod incelemesi", systemImage: "checklist")
                    .font(.title3.weight(.semibold))
                Spacer()
                if let review {
                    ReviewBadge(state: review.state, reviewer: review.reviewer)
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
        .task {
            guard review == nil else { return }
            await loadGit()
            await loadThreads()
        }
        .task(id: review?.state) {
            forwarded = nil
            guard let review, review.hasReadableResult else { return result = nil }
            result = await model.reviewResult(review)
        }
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

            destinationPicker
            Divider()
            HStack {
                Button("Kapat") { NSApp.keyWindow?.close() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if model.isSending(stop.id) { ProgressView().controlSize(.small) }
                Button(sendTitle, action: send)
                    .buttonStyle(.borderedProminent)
                    .disabled(destination == nil || git == nil || model.isSending(stop.id) || (scope == .lastCommit && git?.head == nil))
            }
        }
    }

    private var sendTitle: String {
        switch mode {
        case .existing: "Kuyruğa gönder"
        case .new: "Yeni sohbette incele"
        case .claude: "Claude’a incelet"
        }
    }

    private var destinationPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Hedef", selection: $mode) {
                Text("Codex sohbeti").tag(DestinationMode.existing)
                Text("Yeni Codex").tag(DestinationMode.new)
                Text("Claude subagent").tag(DestinationMode.claude)
            }
            .pickerStyle(.segmented)

            if mode == .new {
                Text("İnceleme, bu çalışma ağacında ayrı ve salt okunur bir Codex sohbetinde çalışır.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if mode == .claude {
                Text("İnceleme, bu oturumun bağlamını taşıyan ayrı ve salt okunur bir Claude kopyasında çalışır. Asıl oturum değişmez, Claude kotan kullanılır.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                historyPicker
            }
        }
    }

    private var historyPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !threads.isEmpty {
                Picker("Sohbet", selection: $targetID) {
                    Text("Sohbet seç").tag(nil as UUID?)
                    ForEach(threads) { thread in
                        Text("\(thread.title) · \(thread.lastActivity.formatted(.dateTime.day().month().hour().minute()))")
                            .tag(Optional(thread.id))
                    }
                }
            } else if !loadingHistory && historyError == nil && git != nil {
                Text("Bu çalışma ağacında kayıtlı Codex sohbeti yok.")
                    .font(.callout).foregroundStyle(.secondary)
            }

            if let historyError {
                Label(historyError, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.orange)
            }

            HStack {
                if loadingHistory {
                    ProgressView("Sohbetler yükleniyor…").controlSize(.small)
                } else if git != nil {
                    Button("Yenile", systemImage: "arrow.clockwise") {
                        Task { await loadThreads() }
                    }
                    .buttonStyle(.borderless)
                    if let nextCursor {
                        Button("Daha eski sohbetler") {
                            Task { await loadThreads(cursor: nextCursor) }
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    private func submitted(_ review: StoredReview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            metadata("Repo", review.repository)
            metadata("Branch", review.branch)
            metadata("Kapsam", review.scope.title)
            metadata("Hedef", review.reviewer == .claude ? "Claude subagent" : review.newThread ? "Yeni Codex sohbeti" : "Mevcut Codex sohbeti")
            metadata("Review referansı", review.reference)

            if review.newThread {
                newReviewStatus(review)
            } else {
                existingReviewStatus(review)
            }

            if let issue = review.issue {
                Text(issue).font(.callout).foregroundStyle(.orange).textSelection(.enabled)
            }

            if let result {
                ScrollView {
                    Text(result).font(.callout).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 260)
                .padding(10)
                .background(.primary.opacity(0.05), in: .rect(cornerRadius: 8))
                HStack {
                    Button("Bulguları oturuma gönder", systemImage: "arrowshape.turn.up.left") {
                        forwarded = model.forward(result, review: review, to: stop)
                    }
                    .buttonStyle(.borderedProminent)
                    .help("Bulguları düzeltme isteğiyle birlikte asıl Claude oturumuna taşır. Mesajı sen gönderirsin.")
                    Button("Sonucu kopyala", systemImage: "doc.on.doc") { model.copy(result) }
                }
                if let forwarded {
                    Text(forwarded).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if review.reviewer == .claude {
                HStack {
                    if review.canRetry && !model.isSending(stop.id) {
                        Button("Yeniden dene", systemImage: "arrow.clockwise", action: retry)
                    }
                    if let id = review.targetThreadID, !model.isSending(stop.id) {
                        Button("İncelemeyi VS Code’da aç", systemImage: "arrow.up.right") {
                            model.openClaude(sessionID: id.uuidString)
                        }
                    }
                }
            } else if let id = review.targetThreadID, !review.newThread || !model.isSending(stop.id) {
                Button("Sohbeti VS Code’da aç", systemImage: "arrow.up.right") {
                    model.openCodex(threadID: id)
                }
            }
        }
    }

    @ViewBuilder
    private func newReviewStatus(_ review: StoredReview) -> some View {
        switch review.state {
        case .sending:
            ProgressView(review.reviewer == .claude ? "Claude subagent başlatılıyor…" : "Yeni Codex sohbeti açılıyor…").controlSize(.small)
        case .started:
            if model.isSending(stop.id) {
                ProgressView(review.reviewer == .claude ? "Claude subagent inceleme yapıyor…" : "Codex bu oturumda inceleme yapıyor…").controlSize(.small)
            } else {
                Text("Başlatılan incelemenin güncel durumunu \(review.reviewer.title) sohbetinden kontrol et.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        case .completed:
            Label("İnceleme hazır.", systemImage: "checkmark.circle.fill")
                .font(.callout).foregroundStyle(.secondary)
        case .failed, .unknown, .queued, .visible:
            EmptyView()
        }
    }

    @ViewBuilder
    private func existingReviewStatus(_ review: StoredReview) -> some View {
        switch review.state {
        case .sending:
            ProgressView("Codex kuyruk onayı bekleniyor…").controlSize(.small)
        case .queued, .unknown:
            Text("Aynı review referansını Codex sohbetinde gördüğünde teslimatı doğrula.")
                .font(.callout).foregroundStyle(.secondary)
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
        case .completed, .failed:
            EmptyView()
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

    private func retry() {
        do {
            try model.discardFailedReview(stop.id)
            model.reviewWithClaude(stop.id)
        } catch { self.error = error.localizedDescription }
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

    private func loadThreads(cursor: String? = nil) async {
        guard let git, !loadingHistory else { return }
        loadingHistory = true
        defer { loadingHistory = false }
        do {
            let page = try await model.codexThreads(repo: git, cwd: stop.cwd, cursor: cursor)
            guard !Task.isCancelled else { return }
            if cursor == nil {
                threads = page.threads
                if !threads.contains(where: { $0.id == targetID }) { targetID = nil }
            } else {
                let known = Set(threads.map(\.id))
                threads.append(contentsOf: page.threads.filter { !known.contains($0.id) })
            }
            nextCursor = page.nextCursor
            historyError = nil
        } catch {
            historyError = error.localizedDescription
        }
    }

    private func send() {
        guard let destination, let git else { return }
        let selectedScope = scope
        Task {
            do {
                try await model.send(stop: stop, target: destination, preview: git, scope: selectedScope)
                error = nil
            } catch {
                await loadGit()
                if self.git?.root != git.root { await loadThreads() }
                self.error = error.localizedDescription
            }
        }
    }

}

private struct ReviewBadge: View {
    let state: ReviewState
    let reviewer: Reviewer

    private var label: String {
        switch state {
        case .sending: "Gönderiliyor"
        case .queued: "Kuyruğa alındı"
        case .visible: "VS Code’da görüldü"
        case .started: reviewer == .claude ? "Claude inceliyor" : "Review başladı"
        case .completed: "Review tamamlandı"
        case .failed: "Review hatası"
        case .unknown: "Teslimat belirsiz"
        }
    }

    private var tint: Color {
        switch state {
        case .visible: accent
        case .queued, .sending: .secondary
        case .started, .completed: .green
        case .unknown, .failed: .orange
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
