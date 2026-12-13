import SwiftUI
import AVFoundation
import SoftphoneCore
import SoftphoneKit

/// Plays one voicemail at a time.
@MainActor
final class VoicemailPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var playingID: String?
    @Published private(set) var loadingID: String?
    @Published private(set) var progress: Double = 0
    @Published var error: String?
    private var player: AVAudioPlayer?
    private var timer: Timer?

    var isPlaying: Bool { player?.isPlaying ?? false }

    func toggle(_ entry: VoicemailEntry, service: VoicemailService) {
        if playingID == entry.id, let player {
            if player.isPlaying { player.pause() } else { player.play() }
            objectWillChange.send()
            return
        }
        stop()
        loadingID = entry.id
        Task {
            defer { loadingID = nil }
            do {
                let file = try await service.audioFile(for: entry)
                let player = try AVAudioPlayer(data: Data(contentsOf: file))
                #if os(iOS)
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
                try? AVAudioSession.sharedInstance().setActive(true)
                #endif
                player.delegate = self
                player.play()
                self.player = player
                playingID = entry.id
                startTimer()
                await service.setHeard(entry, true)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func seek(to fraction: Double) {
        guard let player else { return }
        player.currentTime = fraction * player.duration
        progress = fraction
    }

    func stop() {
        player?.stop()
        player = nil
        playingID = nil
        progress = 0
        timer?.invalidate()
        timer = nil
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let player = self.player, player.duration > 0 else { return }
                self.progress = player.currentTime / player.duration
            }
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        MainActor.assumeIsolated { self.stop() }
    }
}

/// Every account's voicemail, newest first (R8).
struct VoicemailList: View {
    @ObservedObject var model: PhoneModel
    @ObservedObject var voicemail: VoicemailService
    @StateObject private var player = VoicemailPlayer()
    @State private var expanded: String?
    @State private var deleteError: String?

    var body: some View {
        Group {
            if voicemail.entries.isEmpty {
                ContentUnavailableView {
                    Label(voicemail.refreshing ? "Loading" : "No Voicemail", systemImage: "recordingtape")
                } description: {
                    Text(model.store.accounts.isEmpty ? "Add an account to see its voicemail." : "New voicemails appear here.")
                }
            } else {
                List {
                    if !voicemail.unreachable.isEmpty {
                        Label("Some accounts could not be reached. Showing what was last loaded.", systemImage: "wifi.exclamationmark")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    ForEach(voicemail.entries) { entry in
                        VoicemailRow(model: model, entry: entry, showAccount: model.store.accounts.count > 1,
                                     expanded: expanded == entry.id, player: player, service: voicemail,
                                     onDelete: { delete(entry) })
                            .contentShape(Rectangle())
                            .onTapGesture { withAnimation { expanded = expanded == entry.id ? nil : entry.id } }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { delete(entry) } label: { Label("Delete", systemImage: "trash") }
                            }
                            .swipeActions(edge: .leading) {
                                Button { Task { await voicemail.setHeard(entry, !entry.message.heard) } } label: {
                                    Label(entry.message.heard ? "Unheard" : "Heard",
                                          systemImage: entry.message.heard ? "envelope.badge" : "envelope.open")
                                }
                                .tint(.blue)
                            }
                            .contextMenu {
                                Button(entry.message.heard ? "Mark as Unheard" : "Mark as Heard") {
                                    Task { await voicemail.setHeard(entry, !entry.message.heard) }
                                }
                                Button("Delete", role: .destructive) { delete(entry) }
                            }
                    }
                }
                .listStyle(.plain)
            }
        }
        .refreshable { await voicemail.refresh() }
        .task { await voicemail.refresh() }
        .onChange(of: model.requestedVoicemail) { _, id in
            guard let id else { return }
            expanded = id
            model.requestedVoicemail = nil
        }
        .onAppear {
            if let id = model.requestedVoicemail { expanded = id; model.requestedVoicemail = nil }
        }
        .onDisappear { player.stop() }
        .alert(player.error ?? deleteError ?? "", isPresented: Binding(
            get: { player.error != nil || deleteError != nil },
            set: { if !$0 { player.error = nil; deleteError = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }

    private func delete(_ entry: VoicemailEntry) {
        if player.playingID == entry.id { player.stop() }
        Task {
            do { try await voicemail.delete(entry) } catch { deleteError = error.localizedDescription }
            model.updateBadge()
        }
    }
}

struct VoicemailRow: View {
    @ObservedObject var model: PhoneModel
    let entry: VoicemailEntry
    let showAccount: Bool
    let expanded: Bool
    @ObservedObject var player: VoicemailPlayer
    let service: VoicemailService
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Circle().fill(entry.message.heard ? .clear : Color.accentColor).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(PhoneFormat.display(entry.message.caller)).font(.body.weight(entry.message.heard ? .regular : .semibold)).lineLimit(1)
                    HStack(spacing: 6) {
                        if entry.message.caller_name.trimmingCharacters(in: .whitespaces) != "" && !entry.message.caller_number.isEmpty {
                            Text(PhoneFormat.display(entry.message.caller_number))
                        }
                        if showAccount { Text(entry.accountLabel) }
                    }
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    if let date = entry.message.received_at {
                        Text(date, format: Calendar.current.isDateInToday(date)
                             ? .dateTime.hour().minute() : .dateTime.month(.abbreviated).day())
                    }
                    Text(Self.duration(entry.message.duration))
                }
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            if expanded {
                if let text = entry.message.transcription {
                    Text(text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                HStack(spacing: 14) {
                    Button { player.toggle(entry, service: service) } label: {
                        if player.loadingID == entry.id {
                            ProgressView().controlSize(.small).frame(width: 28, height: 28)
                        } else {
                            Image(systemName: player.playingID == entry.id && player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 28))
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(!model.calls.isEmpty)
                    .accessibilityLabel(player.playingID == entry.id && player.isPlaying ? "Pause" : "Play")
                    Slider(value: Binding(get: { player.playingID == entry.id ? player.progress : 0 },
                                          set: { player.seek(to: $0) }))
                        .disabled(player.playingID != entry.id)
                    if let account = model.store.account(id: entry.accountID), !entry.message.caller_number.isEmpty {
                        Button { model.placeCall(entry.message.caller_number, from: account) } label: {
                            Image(systemName: "phone.fill")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Call back")
                    }
                    Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Delete")
                }
            }
        }
        .padding(.vertical, 4)
    }

    static func duration(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
