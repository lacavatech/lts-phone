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

    /// Sound file => name shown, in menu order. The melodies are WAV copies of the SDK's Opus files,
    /// made by scripts/make-ringtones.sh and bundled in the app's Ringtones folder.
    private static let named: [(file: String, title: String)] = [
        ("oldphone-mono.wav", "Classic Phone"),
        ("dont_wait_too_long.wav", "Don't Wait Too Long"),
        ("four_hands_together.wav", "Four Hands Together"),
        ("house_keeping.wav", "House Keeping"),
        ("its_a_game.wav", "It's a Game"),
        ("leaving_dreams.wav", "Leaving Dreams"),
        ("soft_as_snow.wav", "Soft as Snow"),
        ("toy-mono.wav", "Toy"),
    ]

    /// The app's own WAV melodies plus the SDK's WAV sounds, by file name.
    private static var available: [String: String] {
        var found = SIPEngine.bundledRingtones
        for path in Bundle.main.paths(forResourcesOfType: "wav", inDirectory: "Ringtones") {
            found[(path as NSString).lastPathComponent] = path
        }
        return found
    }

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
        // Earlier builds saved the .mkv names; they're .wav now.
        if selectedID.hasSuffix(".mkv") { selectedID = (selectedID as NSString).deletingPathExtension + ".wav" }
        if !choices.contains(where: { $0.id == selectedID }) { selectedID = Self.defaultID }
        apply()
    }

    private static var customURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Ringtones", isDirectory: true).appendingPathComponent("custom.wav")
    }

    private func rebuildChoices() {
        let bundled = Self.available
        // The default is the SDK's own melody, as WAV: the SDK's Opus original rings as static.
        var list = [Choice(id: Self.defaultID, title: "Notes of the Optimistic (default)",
                           path: bundled["notes_of_the_optimistic.wav"] ?? bundled["oldphone-mono.wav"])]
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
        guard let path = selectedPath else { return }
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

    /// Any audio file Core Audio reads, as mono 44.1 kHz 16-bit WAV (the format the SDK's working sounds
    /// use), first 30 s.
    nonisolated static func convert(_ source: URL, to destination: URL) throws {
        let input = try AVAudioFile(forReading: source)
        guard input.length > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input.processingFormat, to: target)
        else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            let output = try AVAudioFile(forWriting: temporary, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
            let end = min(input.length, AVAudioFramePosition(input.processingFormat.sampleRate * maxSeconds))
            guard let chunk = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 8192),
                  let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 8192 * 8)
            else { throw CocoaError(.fileWriteUnknown) }
            var readError: Error?
            while true {
                converted.frameLength = 0
                let status = converter.convert(to: converted, error: nil) { _, state in
                    let left = end - input.framePosition
                    guard left > 0 else { state.pointee = .endOfStream; return nil }
                    do {
                        try input.read(into: chunk, frameCount: AVAudioFrameCount(min(8192, left)))
                    } catch {
                        readError = error; state.pointee = .endOfStream; return nil
                    }
                    if chunk.frameLength == 0 { state.pointee = .endOfStream; return nil }
                    state.pointee = .haveData
                    return chunk
                }
                if let readError { throw readError }
                if converted.frameLength > 0 { try output.write(from: converted) }
                if status == .endOfStream || status == .error { break }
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
