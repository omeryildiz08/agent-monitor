import MonitorCore
import SwiftUI

struct QuotaView: View {
    let model: MonitorModel
    @State private var provider: Provider = .codex
    @State private var snapshot: AccountQuota?
    @State private var claudeStatus: ClaudeHookConfiguration.QuotaStatus?
    @State private var error: String?
    @State private var loading = false
    @State private var editingClaude = false
    @State private var refreshVersion = 0

    private enum Provider: String, CaseIterable, Identifiable {
        case codex = "Codex"
        case claude = "Claude Code"
        case gemini = "Gemini"

        var id: Self { self }

        var usageURL: URL {
            switch self {
            case .codex: URL(string: "https://chatgpt.com/codex/settings/usage")!
            case .claude: URL(string: "https://claude.ai/settings/usage")!
            case .gemini: URL(string: "https://aistudio.google.com/rate-limit")!
            }
        }
    }

    private struct Request: Equatable {
        let provider: Provider
        let version: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Picker("Sağlayıcı", selection: $provider) {
                ForEach(Provider.allCases) { provider in
                    Text(provider.rawValue).tag(provider)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(provider == .gemini ? "Gemini kullanımı" : "Hesap kotası", systemImage: "gauge.with.dots.needle.33percent")
                        .font(.callout.weight(.semibold))
                    Spacer()
                    if provider != .gemini {
                        Button("Kotayı yenile", systemImage: "arrow.clockwise") { refreshVersion += 1 }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .disabled(loading)
                            .help("Kotayı yenile")
                    }
                }

                if let snapshot, !snapshot.windows.isEmpty {
                    ForEach(snapshot.windows) { window in
                        QuotaMeter(window: window)
                    }
                    Text("Son ölçüm \(snapshot.observedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                } else if loading {
                    ProgressView("Kota okunuyor…").controlSize(.small)
                } else if provider == .gemini {
                    Text("Gemini CLI hesap kotasını model bazında /stats model komutuyla gösterir.")
                        .font(.callout).foregroundStyle(.secondary)
                } else if let error {
                    Text(error).font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("\(provider.rawValue) bu hesap için gösterilecek bir kota penceresi döndürmedi.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .background(.primary.opacity(0.05), in: .rect(cornerRadius: 10))

            HStack {
                Link(provider == .gemini ? "Gemini API limitleri" : "Resmî kota ekranı", destination: provider.usageURL)
                    .font(.callout)
                Spacer()
                if provider == .claude && (claudeStatus == .connected || claudeStatus == .needsUpdate) {
                    Button("Durum satırını kaldır") { removeClaudeStatusLine() }
                        .help("Kota artık doğrudan okunuyor. Terminal’deki Agent Monitor durum satırını kaldırabilirsin.")
                        .buttonStyle(.borderless)
                        .disabled(editingClaude)
                }
            }
        }
        .task(id: Request(provider: provider, version: refreshVersion)) {
            await load(provider)
        }
    }

    private func load(_ service: Provider) async {
        snapshot = nil
        claudeStatus = nil
        loading = false
        error = nil
        switch service {
        case .codex:
            while !Task.isCancelled {
                loading = snapshot == nil
                do {
                    let value = try await model.codexAccountQuota()
                    guard !Task.isCancelled else { return }
                    snapshot = value
                    error = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    snapshot = nil
                    self.error = "Codex kotası alınamadı. ChatGPT ile Codex oturumunu ve kota ekranını kontrol et."
                }
                loading = false
                try? await Task.sleep(for: .seconds(180))
            }
        case .claude:
            while !Task.isCancelled {
                claudeStatus = try? model.claudeQuotaStatus()
                if snapshot == nil { snapshot = try? model.claudeAccountQuota() }
                loading = snapshot == nil
                do {
                    let value = try await model.liveClaudeQuota()
                    guard !Task.isCancelled else { return }
                    snapshot = value.windows.isEmpty ? nil : value
                    error = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    // Canlı sorgu çalışmazsa Terminal durum satırının son ölçümü kullanılır.
                    snapshot = try? model.claudeAccountQuota()
                    self.error = error.localizedDescription
                }
                loading = false
                try? await Task.sleep(for: .seconds(180))
            }
        case .gemini:
            break
        }
    }

    private func removeClaudeStatusLine() {
        editingClaude = true
        Task {
            defer { editingClaude = false }
            do {
                try await model.setClaudeQuotaEnabled(false)
                refreshVersion += 1
            } catch {
                if provider == .claude { self.error = error.localizedDescription }
            }
        }
    }
}

private struct QuotaMeter: View {
    let window: AccountQuota.Window

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(window.title).font(.callout.weight(.medium))
                Spacer()
                if window.hasCurrentValue(at: .now) {
                    Text("%\(Int(window.remainingPercent.rounded())) kaldı")
                        .font(.system(.callout, design: .monospaced).weight(.semibold))
                        .foregroundStyle(tint)
                } else {
                    Text("Yeni ölçüm bekleniyor")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if window.hasCurrentValue(at: .now) {
                ProgressView(value: window.remainingPercent, total: 100)
                    .tint(tint)
                    .accessibilityLabel(window.title)
                    .accessibilityValue("Yüzde \(Int(window.remainingPercent.rounded())) kaldı")
            }
            if let reset = window.resetsAt, reset > .now {
                Text("Sıfırlanma \(reset.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var tint: Color {
        switch window.alertThreshold {
        case 5: .red
        case 20: .orange
        default: .teal
        }
    }
}
