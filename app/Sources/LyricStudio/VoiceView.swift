import AVFoundation
import SwiftUI

/// The voice copier. Record yourself *talking* (one line at a time, read off the screen), then any
/// take can be sung in your voice: `engine.py voice convert` keeps the take's melody and timing and
/// swaps in your voice (Seed-VC, on this Mac). Voices live in ~/Music/Lyric Studio/Voices/<name>/.
struct VoiceView: View {
    /// Opened from a take: also offer to sing that take in the voice.
    var take: URL?
    var song: Song?
    var rendersFolder: URL?
    var onNewTake: (URL) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss

    @AppStorage("voice.name") private var voiceName = "My voice"
    @State private var rec = VoiceRecorder()
    @State private var prompt = 0
    @State private var info: [String: Any] = [:]
    @State private var job: RenderJob?
    @State private var shift = 0
    @State private var steps = 20
    @State private var message: String?

    static var voicesFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Lyric Studio/Voices", isDirectory: true)
    }
    private var voiceDir: URL { Self.voicesFolder.appendingPathComponent(Self.folderName(for: voiceName), isDirectory: true) }

    /// A safe folder name for a voice: never empty, never "." or "..", no slashes.
    static func folderName(for name: String) -> String {
        var n = name.replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while n.hasPrefix(".") { n.removeFirst() }
        return n.isEmpty ? "My voice" : n
    }
    private var clipsDir: URL { voiceDir.appendingPathComponent("clips", isDirectory: true) }
    private var ready: Bool { FileManager.default.fileExists(atPath: voiceDir.appendingPathComponent("ref.wav").path) }

    private var prompts: [String] {
        var p = VoiceScript.opening
        if let song {   // your own lyrics, read in rhythm (helps the flow)
            let lines = song.file.lyricLines.filter { !$0.isEmpty }
            p += lines.prefix(16).map { "Say it in rhythm, like you'd rap it:\n\($0)" }
        }
        return p + VoiceScript.sentences + VoiceScript.energy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Voice copier").font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { rec.stop(); dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Text("Voice")
                TextField("Name", text: $voiceName).frame(width: 200)
                    .disabled(rec.isRecording || job?.isRunning == true)
                    .onChange(of: voiceName) { _, _ in rec.load(clipsDir); loadInfo() }
                Spacer()
                Text(progressText).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            ProgressView(value: min(1, rec.totalSeconds / (10 * 60)))
                .help("About 20 seconds is enough to start. 8–15 minutes makes the copy closer (for training it later).")

            // the line to read
            VStack(alignment: .leading, spacing: 10) {
                Text("Line \(prompt + 1) of \(prompts.count)").font(.caption).foregroundStyle(.secondary)
                Text(prompts[min(prompt, prompts.count - 1)])
                    .font(.title3)
                    .frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)
                    .textSelection(.enabled)
                HStack(spacing: 10) {
                    Button { prompt = max(0, prompt - 1) } label: { Image(systemName: "chevron.left") }
                        .disabled(prompt == 0 || rec.isRecording)
                    Button {
                        if rec.isRecording {
                            rec.stop()
                            prompt = min(prompts.count - 1, prompt + 1)   // on to the next line
                        } else {
                            rec.start(in: clipsDir)
                        }
                    } label: {
                        Label(rec.isRecording ? "Stop" : "Record", systemImage: rec.isRecording ? "stop.circle.fill" : "record.circle")
                            .frame(width: 110)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(rec.isRecording ? .red : .accentColor)
                    .keyboardShortcut(.space, modifiers: [])
                    Button { prompt = min(prompts.count - 1, prompt + 1) } label: { Image(systemName: "chevron.right") }
                        .disabled(rec.isRecording)
                    LevelMeter(level: rec.level).frame(width: 140, height: 8)
                    Spacer()
                    if let last = rec.clips.last {
                        Button { rec.play(last) } label: { Label("Hear last", systemImage: "play.fill") }.disabled(rec.isRecording)
                        Button(role: .destructive) { rec.remove(last) } label: { Label("Redo", systemImage: "arrow.uturn.backward") }
                            .disabled(rec.isRecording)
                    }
                }
                if let e = rec.error { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout) }
            }
            .padding(12)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))

            DisclosureGroup("Tips for a good copy") {
                VStack(alignment: .leading, spacing: 3) {
                    Text("• A quiet, soft room (a closet full of clothes is perfect). Mic about a hand-span away.")
                    Text("• Talk like you perform: some lines hyped and loud, some low. Variety helps the high notes.")
                    Text("• In Control Center, set Mic Mode to Standard (not Voice Isolation).")
                    Text("• Space bar starts and stops. Each stop moves to the next line.")
                }
                .font(.callout).foregroundStyle(.secondary).padding(.top, 4)
            }

            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Get the voice ready").font(.headline)
                    Text(ready ? readyText : "Picks the best 20 seconds of your talking as the voice to copy.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(ready ? "Update voice" : "Get voice ready") { prepare() }
                    .disabled(rec.totalSeconds < 10 || rec.isRecording || job?.isRunning == true)
                    .help(rec.totalSeconds < 10 ? "Record at least 10 seconds first" : "")
            }

            if let take {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Sing this take in your voice").font(.headline)
                    Text(take.deletingPathExtension().lastPathComponent).font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 16) {
                        Picker("Pitch", selection: $shift) {
                            Text("Same notes").tag(0)
                            Text("Octave down").tag(-12)
                            Text("Octave up").tag(12)
                        }
                        .fixedSize()
                        .help("Keep the take's notes. Pick an octave if the AI singer is much higher or lower than you.")
                        Picker("Quality", selection: $steps) {
                            Text("Good (about 20 min a song)").tag(20)
                            Text("Best (about 30 min)").tag(30)
                        }
                        .fixedSize()
                        Spacer()
                        Button("Make it") { convert(take) }
                            .buttonStyle(.borderedProminent)
                            .disabled(!ready || job?.isRunning == true)
                    }
                    Text("Makes a new take next to this one; the beat is untouched. Leave it running: about 7–10× the song's length.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            if let job {
                VStack(alignment: .leading, spacing: 4) {
                    if let e = job.error {
                        Label(e, systemImage: job.errorKind == "cancelled" ? "xmark.circle" : "exclamationmark.triangle")
                            .foregroundStyle(job.errorKind == "cancelled" ? Color.secondary : Color.red).font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ProgressView(value: job.overall)
                        Text(job.message).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if let message { Text(message).font(.callout) }
            if job?.isRunning == true {
                HStack {
                    Spacer()
                    Button("Cancel") { job?.cancel() }.controlSize(.small).help("Stop this and keep what you had")
                }
            }
        }
        .padding(20)
        .frame(width: 640)
        .onAppear { rec.load(clipsDir); loadInfo() }
        .onDisappear { rec.stop() }
    }

    private var progressText: String {
        let s = Int(rec.totalSeconds)
        return String(format: "%d:%02d recorded · %d lines", s / 60, s % 60, rec.clips.count)
    }

    private var readyText: String {
        let ref = info["ref_seconds"] as? Double ?? 0
        let talk = info["talking_seconds"] as? Double ?? 0
        return String(format: "Ready: copying from %.0f s of your best talking (%.0f s recorded in all).", ref, talk)
    }

    private func loadInfo() {
        let u = voiceDir.appendingPathComponent("voice.json")
        info = (try? Data(contentsOf: u)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    private func prepare() {
        let j = RenderJob(mode: .draft)
        j.heavy = false
        message = nil
        job = j
        j.run(args: ["voice", "prepare", voiceDir.path]) { j in
            if j.error == nil { info = j.result; message = "Voice ready." }
        }
    }

    private func convert(_ take: URL) {
        guard let rendersFolder else { return }
        let base = take.deletingPathExtension().lastPathComponent + " + \(Self.folderName(for: voiceName))"
        let name = EditView.freeName(base, in: rendersFolder)
        let j = RenderJob(mode: .final)
        message = nil
        job = j
        j.run(args: ["voice", "convert", take.path, "--voice", voiceDir.path, "--out-dir", rendersFolder.path,
                     "--name", name, "--shift", "\(shift)", "--steps", "\(steps)"]) { j in
            guard j.error == nil, let f = j.finishedFile else { return }
            message = "Made “\(name)”. It's in your takes."
            onNewTake(f)
        }
    }
}

/// Records numbered clips (48 kHz, 24-bit mono WAV) into a voice's clips folder.
@Observable
final class VoiceRecorder: NSObject, AVAudioPlayerDelegate {
    private(set) var clips: [URL] = []
    private(set) var totalSeconds: Double = 0
    private(set) var isRecording = false
    private(set) var level: Double = 0
    var error: String?

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var folder: URL?

    func load(_ dir: URL) {
        folder = dir
        let fm = FileManager.default
        clips = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "wav" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        totalSeconds = clips.reduce(0) { $0 + Self.seconds($1) }
    }

    static func seconds(_ u: URL) -> Double {
        guard let f = try? AVAudioFile(forReading: u) else { return 0 }
        return Double(f.length) / f.fileFormat.sampleRate
    }

    func start(in dir: URL) {
        error = nil
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async { if ok { self.start(in: dir) } else { self.error = "Lyric Studio needs the microphone: allow it in System Settings → Privacy & Security → Microphone." } }
            }
            return
        case .denied, .restricted:
            error = "Lyric Studio needs the microphone: allow it in System Settings → Privacy & Security → Microphone."
            return
        default: break
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let next = (clips.compactMap { Int($0.deletingPathExtension().lastPathComponent) }.max() ?? 0) + 1
        let url = dir.appendingPathComponent(String(format: "%03d.wav", next))
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        do {
            let r = try AVAudioRecorder(url: url, settings: settings)
            r.isMeteringEnabled = true
            guard r.record() else { error = "Couldn't start recording."; return }
            recorder = r
            isRecording = true
            timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                guard let self, let r = self.recorder else { return }
                r.updateMeters()
                self.level = max(0, min(1, (Double(r.averagePower(forChannel: 0)) + 50) / 50))
            }
        } catch { self.error = error.localizedDescription }
    }

    func stop() {
        guard isRecording else { return }
        recorder?.stop()
        recorder = nil
        timer?.invalidate()
        isRecording = false
        level = 0
        if let folder { load(folder) }
        // a tap of the button by mistake: drop clips under half a second
        if let last = clips.last, Self.seconds(last) < 0.5 { remove(last) }
    }

    func play(_ u: URL) {
        player = try? AVAudioPlayer(contentsOf: u)
        player?.play()
    }

    func remove(_ u: URL) {
        try? FileManager.default.trashItem(at: u, resultingItemURL: nil)
        if let folder { load(folder) }
    }
}

private struct LevelMeter: View {
    let level: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(level > 0.9 ? Color.red : level > 0.7 ? Color.orange : Color.green)
                    .frame(width: g.size.width * level)
            }
        }
        .help("Aim for green to orange while you talk; red means too loud")
    }
}

/// What to read. Harvard sentences (public domain, IEEE 1969) cover English sounds evenly; the
/// energy lines stretch the voice higher than normal talking, which helps sung notes.
enum VoiceScript {
    static let opening = [
        "Hey, it's me. I'm recording my voice so the app can sing my songs the way I sound. Just talking normal right now.",
        "Now a little louder, like I'm on stage: Let's go! Everybody put your hands up, this one's for you!",
    ]
    static let sentences = [
        "The birch canoe slid on the smooth planks.", "Glue the sheet to the dark blue background.",
        "It's easy to tell the depth of a well.", "These days a chicken leg is a rare dish.",
        "Rice is often served in round bowls.", "The juice of lemons makes fine punch.",
        "The box was thrown beside the parked truck.", "The hogs were fed chopped corn and garbage.",
        "Four hours of steady work faced us.", "A large size in stockings is hard to sell.",
        "The boy was there when the sun rose.", "A rod is used to catch pink salmon.",
        "The source of the huge river is the clear spring.", "Kick the ball straight and follow through.",
        "Help the woman get back to her feet.", "A pot of tea helps to pass the evening.",
        "Smoky fires lack flame and heat.", "The soft cushion broke the man's fall.",
        "The salt breeze came across from the sea.", "The girl at the booth sold fifty bonds.",
        "The small pup gnawed a hole in the sock.", "The fish twisted and turned on the bent hook.",
        "Press the pants and sew a button on the vest.", "The swan dive was far short of perfect.",
        "The beauty of the view stunned the young boy.", "Two blue fish swam in the tank.",
        "Her purse was full of useless trash.", "The colt reared and threw the tall rider.",
        "It snowed, rained, and hailed the same morning.", "Read verse out loud for pleasure.",
    ]
    static let energy = [
        "Say this excited, going up at the end: No way! Are you serious right now?!",
        "Slide your voice from low to high like a siren: Oooooh, then back down.",
        "Say it slow and low, almost a whisper: It's late, and the city's finally quiet.",
        "Call out across a room: Yo! Over here! Turn it up!",
        "Laugh a little, then say: Man, I can't believe we actually did it.",
        "Count up getting louder each time: One. Two. Three. Four. Five!",
        "Say 'yeah' five different ways: Yeah. Yeah? Yeahhh. YEAH! Yeah...",
        "Talk like you're telling a story to your friends: So we pull up, right, and the whole block is outside.",
    ]
}
