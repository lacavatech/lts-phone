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
    /// Ring volume, 0.1...1 (1 = the sound as recorded). The Mac's own volume still applies on top.
    @Published var volume: Double {
        didSet { defaults.set(volume, forKey: Self.volumeKey) }
    }
    @Published private(set) var previewing = false
    @Published var error: String?

    private let engine: SIPEngine
    private let defaults: UserDefaults
    private var previewEnd: Task<Void, Never>?
    private static let selectionKey = "ringtone.selection"
    private static let customNameKey = "ringtone.customName"
    private static let volumeKey = "ringtone.volume"

    init(engine: SIPEngine, defaults: UserDefaults = .standard) {
        self.engine = engine
        self.defaults = defaults
        selectedID = defaults.string(forKey: Self.selectionKey) ?? Self.defaultID
        volume = min(1, max(0.1, defaults.object(forKey: Self.volumeKey) as? Double ?? 1))
        // Builds 11 and 12 saved custom sounds with a header Linphone can't read: rewrite it (idempotent).
        if FileManager.default.fileExists(atPath: Self.customURL.path) { try? Self.canonicalWAV(at: Self.customURL) }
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

    /// Linphone has no ring volume, so below full volume it rings with a quieter copy of the sound.
    private var ringPath: String?

    private func apply() {
        ringPath = Self.adjusted(selectedPath, volume: volume)
        engine.ringtonePath = ringPath
    }

    /// Call when the volume slider is let go: rebuilds the quieter copy and plays a sample.
    func volumeChanged() {
        apply()
        stopPreview()
        togglePreview()
    }

    private static var adjustedFolder: URL {
        customURL.deletingLastPathComponent().appendingPathComponent("Volume", isDirectory: true)
    }

    /// A copy of `path` at `volume`, under a new name each time so Linphone never plays a half-written
    /// file. Older copies are removed. Full volume, or a failure, uses the original.
    private static func adjusted(_ path: String?, volume: Double) -> String? {
        let folder = adjustedFolder
        let old = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        guard let path, volume < 0.99 else {
            old.forEach { try? FileManager.default.removeItem(at: $0) }
            return path
        }
        let destination = folder.appendingPathComponent("ring-\(UUID().uuidString).wav")
        do {
            // Loudness is heard roughly on a log scale: a squared slider feels even.
            try convert(URL(fileURLWithPath: path), to: destination, gain: Float(volume * volume))
        } catch {
            return path
        }
        old.forEach { try? FileManager.default.removeItem(at: $0) }
        return destination.path
    }

    func togglePreview() {
        if previewing {
            stopPreview()
            return
        }
        guard let path = ringPath ?? selectedPath else { return }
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
    nonisolated static func convert(_ source: URL, to destination: URL, gain: Float = 1) throws {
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
                if converted.frameLength > 0 {
                    if gain != 1, let samples = converted.floatChannelData?[0] {
                        for i in 0..<Int(converted.frameLength) { samples[i] *= gain }
                    }
                    try output.write(from: converted)
                }
                if status == .endOfStream || status == .error { break }
            }
        } // output closes here
        try canonicalWAV(at: temporary)
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
    }
}

extension Ringtones {
    /// Core Audio writes a JUNK chunk (and FLLR padding) before "fmt ", which Linphone's WAV reader
    /// can't parse: it plays silence. Rewrite the file as RIFF, "fmt ", "data" only.
    nonisolated static func canonicalWAV(at url: URL) throws {
        let file = try Data(contentsOf: url)
        func u32(_ at: Int) -> Int {
            Int(file[at]) | Int(file[at + 1]) << 8 | Int(file[at + 2]) << 16 | Int(file[at + 3]) << 24
        }
        guard file.count >= 12, file.prefix(4) == Data("RIFF".utf8), file[8..<12] == Data("WAVE".utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var fmt: Data?, samples: Data?
        var at = 12
        while at + 8 <= file.count {
            let id = String(decoding: file[at..<at + 4], as: UTF8.self)
            let size = u32(at + 4)
            let body = at + 8
            let end = min(file.count, body + size)
            if id == "fmt " { fmt = file[body..<end] }
            if id == "data" { samples = file[body..<end] }
            at = body + size + (size & 1)
        }
        guard let fmt, let samples, fmt.count >= 16 else { throw CocoaError(.fileReadCorruptFile) }
        func le(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).littleEndian) { Data($0) } }
        var out = Data("RIFF".utf8) + le(4 + 8 + 16 + 8 + samples.count) + Data("WAVE".utf8)
        out += Data("fmt ".utf8) + le(16) + fmt.prefix(16)
        out += Data("data".utf8) + le(samples.count) + samples
        try out.write(to: url, options: .atomic)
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
                LabeledContent("Volume") {
                    HStack(spacing: 6) {
                        Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                        Slider(value: $ringtones.volume, in: 0.1...1) { editing in
                            if !editing { ringtones.volumeChanged() }
                        }
                        .disabled(!model.calls.isEmpty)
                        Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                    }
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
