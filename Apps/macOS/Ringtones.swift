import AVFoundation
import AppKit
import SoftphoneKit
import SwiftUI
import UniformTypeIdentifiers

/// The Mac's ringtone: one of the Linphone SDK's sounds or the user's own file. The iPhone rings through
/// CallKit with the ringtone set in iOS Settings.
@MainActor
final class Ringtones: ObservableObject {
    struct Choice: Identifiable, Hashable {
        let id: String
        let title: String
        let path: String?
    }

    static let defaultID = "default"
    static let customID = "custom"
    /// Longest part of a chosen file that is kept: it repeats while the call rings.
    static let maxSeconds: Double = 30

    /// SDK sound file => name shown, in menu order.
    private static let named: [(file: String, title: String)] = [
        ("oldphone-mono.wav", "Classic Phone"),
        ("dont_wait_too_long.mkv", "Don't Wait Too Long"),
        ("four_hands_together.mkv", "Four Hands Together"),
        ("house_keeping.mkv", "House Keeping"),
        ("its_a_game.mkv", "It's a Game"),
        ("leaving_dreams.mkv", "Leaving Dreams"),
        ("soft_as_snow.mkv", "Soft as Snow"),
        ("toy-mono.wav", "Toy"),
    ]

    @Published private(set) var choices: [Choice] = []
    @Published var selectedID: String {
        didSet {
            defaults.set(selectedID, forKey: Self.selectionKey)
            apply()
        }
    }
    @Published private(set) var previewing = false
    @Published var error: String?

    private let engine: SIPEngine
    private let defaults: UserDefaults
    private var previewEnd: Task<Void, Never>?
    private static let selectionKey = "ringtone.selection"
    private static let customNameKey = "ringtone.customName"

    init(engine: SIPEngine, defaults: UserDefaults = .standard) {
        self.engine = engine
        self.defaults = defaults
        selectedID = defaults.string(forKey: Self.selectionKey) ?? Self.defaultID
        rebuildChoices()
        if !choices.contains(where: { $0.id == selectedID }) { selectedID = Self.defaultID }
        apply()
    }

    private static var customURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Ringtones", isDirectory: true).appendingPathComponent("custom.wav")
    }

    private func rebuildChoices() {
        let bundled = SIPEngine.bundledRingtones
        var list = [Choice(id: Self.defaultID, title: "Notes of the Optimistic (default)", path: nil)]
        list += Self.named.compactMap { item in bundled[item.file].map { Choice(id: item.file, title: item.title, path: $0) } }
        if FileManager.default.fileExists(atPath: Self.customURL.path) {
            let name = defaults.string(forKey: Self.customNameKey) ?? "Custom sound"
            list.append(Choice(id: Self.customID, title: "\(name) (your file)", path: Self.customURL.path))
        }
        choices = list
    }

    private var selectedPath: String? {
        choices.first(where: { $0.id == selectedID })?.path
    }

    private func apply() {
        engine.ringtonePath = selectedPath
    }

    func togglePreview() {
        if previewing {
            stopPreview()
            return
        }
        guard let path = selectedPath ?? SIPEngine.bundledRingtones["notes_of_the_optimistic.mkv"] else { return }
        engine.previewRingtone(path)
        previewing = true
        previewEnd?.cancel()
        previewEnd = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.maxSeconds))
            if !Task.isCancelled { self?.previewing = false }
        }
    }

    func stopPreview() {
        previewEnd?.cancel()
        engine.stopRingtonePreview()
        previewing = false
    }

    /// Pick an audio file; it is converted to WAV and kept in the app's own folder, so it keeps working
    /// if the original moves.
    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a sound for incoming calls. Up to \(Int(Self.maxSeconds)) seconds is used."
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        stopPreview()
        do {
            try Self.convert(url, to: Self.customURL)
            defaults.set(url.deletingPathExtension().lastPathComponent, forKey: Self.customNameKey)
            rebuildChoices()
            if selectedID == Self.customID { apply() } else { selectedID = Self.customID }
        } catch {
            self.error = "That file can't be used as a ringtone. Try a WAV, AIFF, M4A or MP3 file."
        }
    }

    /// Any audio file Core Audio reads, as 16-bit PCM WAV at its own rate and channels, first 30 s.
    nonisolated static func convert(_ source: URL, to destination: URL) throws {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        guard format.channelCount <= 2, input.length > 0 else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            let output = try AVAudioFile(forWriting: temporary, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: format.channelCount,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ], commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            let end = min(input.length, AVAudioFramePosition(format.sampleRate * maxSeconds))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else { throw CocoaError(.fileWriteUnknown) }
            while input.framePosition < end {
                try input.read(into: buffer, frameCount: AVAudioFrameCount(min(8192, end - input.framePosition)))
                if buffer.frameLength == 0 { break }
                try output.write(from: buffer)
            }
        } // output closes here
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
    }
}

/// The Mac panel's Settings page.
struct MacSettingsView: View {
    @ObservedObject var model: MacPhoneModel
    @ObservedObject var ringtones: Ringtones

    var body: some View {
        Form {
            Section("Ringtone") {
                Picker("Incoming calls", selection: $ringtones.selectedID) {
                    ForEach(ringtones.choices) { Text($0.title).tag($0.id) }
                }
                HStack {
                    Button(ringtones.previewing ? "Stop" : "Play") { ringtones.togglePreview() }
                        .disabled(!model.calls.isEmpty)
                    Button("Choose a Sound File…") { ringtones.chooseFile() }
                }
                if let error = ringtones.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }
            Section {
                Toggle("Open at Login", isOn: Binding(get: { model.launchesAtLogin }, set: { model.launchesAtLogin = $0 }))
            }
        }
        .formStyle(.grouped)
        .onDisappear { ringtones.stopPreview() }
    }
}
