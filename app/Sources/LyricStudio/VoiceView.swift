import AVFoundation
import SwiftUI

/// The voice copier, as four guided steps: 1 set up the mic and room (with a 6-second mic check),
/// 2 record lines read off the screen (each take is checked for distortion, quietness and noise),
/// 3 make the voice (hear the sample it will copy), 4 try it on a take (a quick ~20 s test first,
/// then the whole song). `engine.py voice convert` keeps the take's melody and timing and swaps in
/// your voice (Seed-VC, on this Mac). Voices live in ~/Music/Lyric Studio/Voices/<name>/.
struct VoiceView: View {
    /// Opened from a take: also offer to sing that take in the voice.
    var take: URL?
    var song: Song?
    var rendersFolder: URL?
    var onNewTake: (URL) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss

    enum Step: Int, CaseIterable {
        case setup, record, voice, song
        var title: String {
            switch self {
            case .setup: "Set up"
            case .record: "Record"
            case .voice: "Make the voice"
            case .song: "Try it on a song"
            }
        }
    }

    @AppStorage("voice.name") private var voiceName = "My voice"
    @State private var step: Step = .setup
    @State private var rec = VoiceRecorder()
    @State private var checker = VoiceRecorder()
    @State private var mic = MicInfo.current()
    @State private var prompt = 0
    @State private var lastPrompt: Int?
    @State private var info: [String: Any] = [:]
    @State private var job: RenderJob?
    @State private var shift = VoiceView.autoShift
    @State private var steps = 30
    @State private var useTrained = true
    @State private var trainSteps = 600
    @State private var message: String?
    @State private var preview: URL?
    @State private var sample = AudioSample()

    static let autoShift = 99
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
    private var refURL: URL { voiceDir.appendingPathComponent("ref.wav") }
    private var ready: Bool { FileManager.default.fileExists(atPath: refURL.path) }
    private var busy: Bool { job?.isRunning == true }
    private var trained: [String: Any]? { info["trained"] as? [String: Any] }
    private var isTrained: Bool { trained != nil && FileManager.default.fileExists(atPath: voiceDir.appendingPathComponent("model/ft_model.pth").path) }

    private var lyricPrompts: [String] {
        guard let song else { return [] }
        let lines = song.file.lyricLines.filter { !$0.isEmpty }
        return lines.prefix(40).map { "Say it in rhythm, like you'd rap it:\n\($0)" }
    }

    /// Optional, but the guides agree a sung sample beats a spoken one. Pitch doesn't matter: the
    /// copier keeps the AI's melody and only learns what your voice sounds like when it holds notes.
    private var singPrompts: [String] {
        let lines = song?.file.lyricLines.filter { !$0.isEmpty } ?? []
        let src = lines.isEmpty ? VoiceScript.singFallback : Array(lines.prefix(12))
        return src.map { "Sing it, any tune, off-key is totally fine (the AI keeps its own melody):\n\($0)" }
    }

    private var prompts: [String] {
        VoiceScript.opening + lyricPrompts + VoiceScript.sentences + VoiceScript.energy + VoiceScript.held
            + VoiceScript.rap + VoiceScript.moreSentences + singPrompts + [VoiceScript.free]
    }

    /// Which part of the script a line is in (shown above it).
    private func section(_ i: Int) -> String {
        var end = VoiceScript.opening.count
        if i < end { return "Warm up" }
        end += lyricPrompts.count
        if i < end { return "Your lyrics" }
        end += VoiceScript.sentences.count
        if i < end { return "Clear sentences (every sound in English)" }
        end += VoiceScript.energy.count
        if i < end { return "Big energy" }
        end += VoiceScript.held.count
        if i < end { return "Held notes (not singing, just stretching sounds)" }
        end += VoiceScript.rap.count
        if i < end { return "Rap delivery and ad-libs" }
        end += VoiceScript.moreSentences.count
        if i < end { return "More clear sentences (every sound again, in new words)" }
        end += singPrompts.count
        if i < end { return "Optional: sing along (helps the most, skip with →)" }
        return "Free talk (keep going as long as you like)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Voice copier").font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { stopAll(); dismiss() }.keyboardShortcut(.cancelAction)
            }
            StepBar(step: $step, done: stepDone, locked: rec.isRecording || checker.isRecording)

            Group {
                switch step {
                case .setup: setupStep
                case .record: recordStep
                case .voice: voiceStep
                case .song: songStep
                }
            }
            .frame(maxWidth: .infinity, minHeight: 330, alignment: .topLeading)

            if let job {
                VStack(alignment: .leading, spacing: 4) {
                    if let e = job.error {
                        Label(e, systemImage: job.errorKind == "cancelled" ? "xmark.circle" : "exclamationmark.triangle")
                            .foregroundStyle(job.errorKind == "cancelled" ? Color.secondary : Color.red).font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if job.isRunning {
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

            Divider()
            HStack {
                if step != .setup {
                    Button { go(-1) } label: { Label("Back", systemImage: "chevron.left") }
                        .disabled(rec.isRecording || checker.isRecording)
                }
                Spacer()
                if let next = Step(rawValue: step.rawValue + 1) {
                    Button { go(1) } label: { Label("Next: \(next.title)", systemImage: "chevron.right") }
                        .buttonStyle(.filled)
                        .disabled(rec.isRecording || checker.isRecording || (step == .record && rec.totalSeconds < 10))
                        .help(step == .record && rec.totalSeconds < 10 ? "Record at least 10 seconds first" : "")
                }
            }
        }
        .padding(20)
        .frame(width: 680)
        .onAppear {
            rec.load(clipsDir)
            prompt = min(rec.clips.count, prompts.count - 1)   // pick up where you left off
            loadInfo()
            // came from a take with the voice already made: straight to the song step
            if take != nil && ready { step = .song } else if rec.totalSeconds >= 60 { step = .record }
        }
        .onDisappear { stopAll() }
    }

    private func stepDone(_ s: Step) -> Bool {
        switch s {
        case .setup: checker.lastCheck?.problems.isEmpty == true
        case .record: rec.totalSeconds >= 60
        case .voice: ready && isTrained
        case .song: false
        }
    }

    private func go(_ d: Int) {
        sample.stop()
        if let s = Step(rawValue: step.rawValue + d) { step = s }
        if step == .setup { mic = MicInfo.current() }
    }

    private func stopAll() {
        rec.stop()
        checker.stop()
        sample.stop()
    }

    // MARK: 1. Set up

    private var setupStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Two minutes of set-up makes the biggest difference to how much the copy sounds like you.")
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Image(systemName: mic.isBluetooth ? "exclamationmark.triangle.fill" : "mic.fill")
                    .foregroundStyle(mic.isBluetooth ? .orange : .green)
                Text("Mic: ").bold() + Text(mic.name)
                Spacer()
                Button("Check again") { mic = MicInfo.current() }.controlSize(.small)
                Button("Change mic…") {
                    if let u = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") { NSWorkspace.shared.open(u) }
                }.controlSize(.small)
            }
            if mic.isBluetooth {
                Text("This is a Bluetooth mic (like AirPods). Those record at phone-call quality and make the copy sound muffled. Pick the Mac's own mic (MacBook Microphone) or a USB mic under Sound → Input, then press Check again.")
                    .font(.callout).foregroundStyle(.orange)
            }
            VStack(alignment: .leading, spacing: 5) {
                tip("door.left.hand.closed", "A quiet, soft room. A closet full of clothes or a bedroom beats a kitchen or bathroom (hard walls echo).")
                tip("hand.raised", "Mouth about a hand-span (6–8 inches) from the mic. On a MacBook, the mic is near the top of the keyboard.")
                tip("fan", "Turn off fans, the TV and music. Silence your phone.")
                tip("slider.horizontal.3", "If a Mic Mode menu shows in Control Center while recording, pick Standard, not Voice Isolation.")
                tip("calendar", "Record it all in one session, in the same spot at the same distance, so every take sounds alike.")
                tip("waterbottle", "Warm up by talking for a minute first, sit up straight, and keep water nearby.")
                tip("mouth", "Hard P and S sounds popping or hissing? Turn your head a little to the side of the mic.")
            }
            .font(.callout)

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Mic check (6 seconds)").font(.headline)
                    Text("Press the button, stay silent for 2 seconds, then say as loud as you'll perform: “Testing, one, two, three. Let's go!”")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        Button {
                            if checker.isRecording { checker.stop() } else { micCheck() }
                        } label: {
                            Label(checker.isRecording ? checkLabel : "Test my mic", systemImage: checker.isRecording ? "waveform" : "mic.badge.plus")
                                .frame(minWidth: 150)
                        }
                        .buttonStyle(.filled(checker.isRecording ? .red : Theme.accent))
                        LevelMeter(level: checker.level).frame(width: 160, height: 8)
                        Spacer()
                    }
                    if let e = checker.error { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout) }
                    if !checker.isRecording, let c = checker.lastCheck { CheckResult(check: c, goodText: "Sounds great. Your room and level are ready. Press Next.") }
                }
                .padding(4)
            }
        }
    }

    private var checkLabel: String {
        checker.elapsed < 2 ? "Stay quiet… \(Int(ceil(2 - checker.elapsed)))" : "Now talk!"
    }

    private func tip(_ icon: String, _ text: String) -> some View {
        Label { Text(text) } icon: { Image(systemName: icon).foregroundStyle(.secondary) }
    }

    private func micCheck() {
        mic = MicInfo.current()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("LyricStudioMicCheck", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        checker.load(dir)
        checker.quietLead = 1.8
        checker.start(in: dir, maxSeconds: 6)
    }

    // MARK: 2. Record

    private var recordStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Voice name")
                TextField("Name", text: $voiceName).frame(width: 180)
                    .disabled(rec.isRecording || job?.isRunning == true)
                    .onChange(of: voiceName) { _, _ in rec.load(clipsDir); loadInfo() }
                Spacer()
                Text(progressText).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 3) {
                ProgressView(value: min(1, rec.totalSeconds / (20 * 60)))
                Text(goalText).font(.caption).foregroundStyle(.secondary)
            }

            // the line to read
            VStack(alignment: .leading, spacing: 10) {
                Text("Line \(prompt + 1) of \(prompts.count) · \(section(prompt))").font(.caption).foregroundStyle(.secondary)
                Text(prompts[min(prompt, prompts.count - 1)])
                    .font(.title3)
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .topLeading)
                    .textSelection(.enabled)
                HStack(spacing: 10) {
                    Button { prompt = max(0, prompt - 1) } label: { Image(systemName: "chevron.left") }
                        .disabled(prompt == 0 || rec.isRecording)
                        .help("Previous line")
                    Button {
                        if rec.isRecording {
                            rec.stop()
                            if rec.lastCheck != nil { lastPrompt = prompt }
                            prompt = min(prompts.count - 1, prompt + 1)   // on to the next line
                        } else {
                            sample.stop()
                            rec.start(in: clipsDir)
                        }
                    } label: {
                        Label(rec.isRecording ? "Stop" : "Record", systemImage: rec.isRecording ? "stop.circle.fill" : "record.circle")
                            .frame(width: 110)
                    }
                    .buttonStyle(.filled(rec.isRecording ? .red : Theme.accent))
                    .keyboardShortcut(.space, modifiers: [])
                    Button { prompt = min(prompts.count - 1, prompt + 1) } label: { Image(systemName: "chevron.right") }
                        .disabled(rec.isRecording)
                        .help("Skip this line")
                    LevelMeter(level: rec.level).frame(width: 140, height: 8)
                    Spacer()
                    if let last = rec.clips.last {
                        Button { rec.play(last) } label: { Label("Hear last", systemImage: "play.fill") }.disabled(rec.isRecording)
                        Button(role: .destructive) { redo() } label: { Label("Redo", systemImage: "arrow.uturn.backward") }
                            .disabled(rec.isRecording)
                            .help("Delete the last recording and read that line again")
                    }
                }
                if let e = rec.error { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout) }
                if !rec.isRecording, let c = rec.lastCheck {
                    CheckResult(check: c, goodText: "Last take sounds good.", redo: c.problems.isEmpty ? nil : redo)
                }
            }
            .padding(12)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))

            Text("Space bar starts and stops; each stop moves to the next line. Talk the way you perform: some lines hyped, some low. Mess up? Press Redo. Stop any time: it picks up here next time.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func redo() {
        guard let last = rec.clips.last else { return }
        rec.remove(last)
        if let p = lastPrompt { prompt = p; lastPrompt = nil }
    }

    private var progressText: String {
        let s = Int(rec.totalSeconds)
        return String(format: "%d:%02d recorded · %d takes", s / 60, s % 60, rec.clips.count)
    }

    private var goalText: String {
        switch rec.totalSeconds {
        case ..<60: "Goal: 1 minute to try it out, 10 minutes for a good copy, 15–20 minutes for the best one."
        case ..<600: "Enough to try it. Keep going to 10 minutes for a good copy."
        case ..<900: "Good amount. 15–20 minutes gives training the most to learn from."
        default: "Plenty. More than about 30 minutes doesn't help, so move on whenever you like."
        }
    }

    // MARK: 3. Make the voice

    private var voiceStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("The copier listens to all your takes and keeps the clearest, liveliest ~10 seconds as the voice to copy. Distorted or noisy parts are left out.")
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button(ready ? "Make it again" : "Make my voice") { prepare() }
                    .buttonStyle(.filled)
                    .disabled(rec.totalSeconds < 10 || rec.isRecording || busy)
                    .help(rec.totalSeconds < 10 ? "Record at least 10 seconds first" : "Takes a few seconds")
                if ready {
                    Button { sample.toggle(refURL) } label: {
                        Label(sample.playing == refURL ? "Stop" : "Hear what it will copy", systemImage: sample.playing == refURL ? "stop.fill" : "play.fill")
                    }
                }
                Spacer()
            }
            if ready {
                Text(readyText).font(.callout)
                ForEach(notes, id: \.self) { n in
                    Label(n, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                }
                Text("Listen: it should sound clearly like you, with no hiss, echo or crackle. If not, go Back, redo a few lines, and press Make it again.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if ready { trainBox }
        }
    }

    /// Fine-tuning: the singing model practises on all your clean takes, so it learns your voice itself
    /// instead of copying a 10-second sample. This is what makes it convincing.
    private var trainBox: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Teach it your voice (makes it convincing)").font(.headline)
                    Spacer()
                    if isTrained { Label("Trained", systemImage: "checkmark.seal.fill").foregroundStyle(.green) }
                }
                Text("The copier practises on all your clean takes, so it learns how you really sound instead of copying a 10-second sample. Best with 15–20 minutes recorded (10 is fine). Keep the Mac plugged in and close other apps; it takes a while.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Picker("Practice", selection: $trainSteps) {
                        Text("Standard (600 steps)").tag(600)
                        Text("Longer (1200 steps)").tag(1200)
                        Text("Short (300 steps)").tag(300)
                    }
                    .fixedSize()
                    .help("More practice sounds more like you, up to a point. Start with Standard.")
                    Button(isTrained ? "Teach it again" : "Teach it my voice") { train() }
                        .buttonStyle(.borderedProminent)
                        .disabled(rec.totalSeconds < 60 || rec.isRecording || busy)
                        .help(rec.totalSeconds < 60 ? "Record at least 1 minute first (15–20 is best)" : "")
                    Spacer()
                }
                if let t = trained {
                    Text(trainedText(t)).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(4)
        }
    }

    private func trainedText(_ t: [String: Any]) -> String {
        let secs = t["seconds"] as? Double ?? 0
        let when = t["when"] as? String ?? ""
        var s = String(format: "Trained on %.1f minutes of your takes (%@).", secs / 60, when)
        if rec.totalSeconds > secs * 1.3 + 30 { s += " You've recorded more since: teach it again to use the new takes." }
        return s
    }

    private var notes: [String] { info["notes"] as? [String] ?? [] }

    private var readyText: String {
        let ref = info["ref_seconds"] as? Double ?? 0
        let talk = info["talking_seconds"] as? Double ?? 0
        return String(format: "Voice ready: copying from %.0f s of your best takes (%.0f s of talking recorded).", ref, talk)
    }

    // MARK: 4. Try it on a song

    @ViewBuilder private var songStep: some View {
        if let take {
            VStack(alignment: .leading, spacing: 12) {
                Text("Sing “\(take.deletingPathExtension().lastPathComponent)” in your voice").font(.headline)
                Text("The AI's melody and timing stay; your voice replaces its voice. The beat is untouched.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack(spacing: 16) {
                    Picker("Pitch", selection: $shift) {
                        Text("Auto (recommended)").tag(Self.autoShift)
                        Text("Same notes").tag(0)
                        Text("Octave down").tag(-12)
                        Text("Octave up").tag(12)
                    }
                    .fixedSize()
                    .help("Auto moves the melody a whole octave only if the AI singer is far higher or lower than your voice. It always stays in key.")
                    if isTrained {
                        Toggle("Use my trained voice", isOn: $useTrained)
                            .help("Off: the quick copier that only uses the 10-second sample (to compare)")
                    }
                    Picker("Quality", selection: $steps) {
                        Text("Best (about 30 min a song)").tag(30)
                        Text("Faster (about 20 min)").tag(20)
                    }
                    .fixedSize()
                }
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. Quick test first").font(.headline)
                        Text("Sings about 20 seconds of the busiest part, so you can hear it before waiting for the whole song. About 3–4 minutes.")
                            .font(.callout).foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            Button("Quick test") { convert(take, preview: true) }
                                .buttonStyle(.filled)
                                .disabled(!ready || busy)
                            if let preview {
                                Button { sample.toggle(preview) } label: {
                                    Label(sample.playing == preview ? "Stop" : "Play the test", systemImage: sample.playing == preview ? "stop.fill" : "play.fill")
                                }
                            }
                            Spacer()
                        }
                        if preview != nil {
                            Text("Too high or strained? Set Pitch to Octave down and test again. Doesn't sound like you? Record more takes (Back twice), then Make it again.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(4)
                }
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("2. The whole song").font(.headline)
                        Text("Makes a new take next to this one. Keep the Mac plugged in and leave it running.")
                            .font(.callout).foregroundStyle(.secondary)
                        Button("Make the whole song") { convert(take, preview: false) }
                            .disabled(!ready || busy)
                    }
                    .padding(4)
                }
                if !ready {
                    Text("Make your voice first (step 3).").font(.callout).foregroundStyle(.orange)
                } else if !isTrained {
                    Text("Tip: for the most convincing result, teach it your voice first (step 3).").font(.callout).foregroundStyle(.orange)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text(ready ? "Your voice is ready." : "Make your voice first (step 3).").font(.headline)
                Text("To use it: press Done, open a song, and on the Beat step press “My voice…” next to a take. You'll come straight back here to sing that take in your voice.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: engine

    private func loadInfo() {
        let u = voiceDir.appendingPathComponent("voice.json")
        info = (try? Data(contentsOf: u)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    private func prepare() {
        sample.stop()
        message = nil
        let j = RenderJob(mode: .draft)
        j.heavy = false
        job = j
        j.run(args: ["voice", "prepare", voiceDir.path]) { j in
            if j.error == nil { info = j.result; message = "Voice ready. Press “Hear what it will copy” to check it." }
        }
    }

    private func train() {
        sample.stop()
        message = nil
        let j = RenderJob(mode: .final)   // heavy: waits for (and blocks) other AI jobs
        job = j
        j.run(args: ["voice", "train", voiceDir.path, "--steps", "\(trainSteps)"]) { j in
            loadInfo()
            if j.error == nil { message = "Your voice is trained. Try it on a song (step 4)." }
        }
    }

    private func convert(_ take: URL, preview isPreview: Bool) {
        guard let rendersFolder else { return }
        sample.stop()
        message = nil
        let shiftArg = shift == Self.autoShift ? "auto" : "\(shift)"
        let outDir = isPreview ? voiceDir.appendingPathComponent("previews", isDirectory: true) : rendersFolder
        let name = isPreview ? "preview" : EditView.freeName(take.deletingPathExtension().lastPathComponent + " + \(Self.folderName(for: voiceName))", in: rendersFolder)
        let j = RenderJob(mode: .final)
        job = j
        j.run(args: ["voice", "convert", take.path, "--voice", voiceDir.path, "--out-dir", outDir.path,
                     "--name", name, "--shift", shiftArg, "--steps", "\(steps)", "--model", useTrained ? "trained" : "base"]
                + (isPreview ? ["--preview"] : [])) { j in
            guard j.error == nil, let f = j.finishedFile else { return }
            let moved = (j.result["shift"] as? Int).map { $0 < 0 ? " (sung an octave down to fit your voice)" : $0 > 0 ? " (sung an octave up to fit your voice)" : "" } ?? ""
            if isPreview {
                preview = f
                message = "Test ready\(moved). Playing it now."
                sample.toggle(f)
            } else {
                message = "Made “\(name)”\(moved). It's in your takes."
                onNewTake(f)
            }
        }
    }
}

/// The numbered steps across the top; finished steps get a check mark. Click to jump.
private struct StepBar: View {
    @Binding var step: VoiceView.Step
    var done: (VoiceView.Step) -> Bool
    var locked: Bool

    var body: some View {
        HStack(spacing: 6) {
            ForEach(VoiceView.Step.allCases, id: \.self) { s in
                Button { step = s } label: {
                    HStack(spacing: 6) {
                        ZStack {
                            Circle().fill(s == step ? Color.accentColor : done(s) ? Color.green : Color.secondary.opacity(0.25))
                                .frame(width: 22, height: 22)
                            if done(s) && s != step {
                                Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white)
                            } else {
                                Text("\(s.rawValue + 1)").font(.caption.bold()).foregroundStyle(s == step ? .white : .primary)
                            }
                        }
                        Text(s.title).font(.callout.weight(s == step ? .semibold : .regular))
                            .foregroundStyle(s == step ? .primary : .secondary)
                    }
                }
                .buttonStyle(.plain)
                .disabled(locked)
                if s != VoiceView.Step.allCases.last { Rectangle().fill(.quaternary).frame(height: 1).frame(maxWidth: 30) }
            }
        }
    }
}

/// What a recording check found: a green tick, or what to fix.
private struct CheckResult: View {
    let check: ClipCheck
    var goodText: String
    var redo: (() -> Void)?

    var body: some View {
        if check.problems.isEmpty {
            Label(goodText, systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(check.problems, id: \.self) { p in
                    Label(p, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
                }
                if let redo { Button("Redo that line", action: redo).controlSize(.small) }
            }
        }
    }
}

/// The Mac's current input (what recordings use), and whether it's a Bluetooth headset mic.
struct MicInfo {
    var name: String
    var isBluetooth: Bool

    static func current() -> MicInfo {
        guard let d = AVCaptureDevice.default(for: .audio) else { return MicInfo(name: "No microphone found", isBluetooth: false) }
        let blue: Int32 = 0x626C_7565, blueLE: Int32 = 0x626C_6561   // 'blue', 'blea' (Core Audio transport types)
        let t = d.transportType
        let name = d.localizedName
        return MicInfo(name: name, isBluetooth: t == blue || t == blueLE || name.localizedCaseInsensitiveContains("airpods"))
    }
}

/// How a recording sounds: distortion, loudness of the talking, background noise. Same measures and
/// limits as voice.py's clip_quality (20 ms windows; talking = loudest 5 %, room = quietest 10 %).
struct ClipCheck {
    var seconds: Double
    var peak: Float
    var clippedSamples: Int
    var voiceDB: Double
    var noiseDB: Double

    var problems: [String] {
        var p: [String] = []
        if seconds < 1 { return ["That was very short. Press Record, read the whole line, then Stop."] }
        if clippedSamples > 20 || peak >= 0.999 {
            p.append("Too loud: it distorted. Lean back a little, or lower Input volume in Sound settings.")
        } else if voiceDB < -38 {
            p.append("Too quiet. Move closer (a hand-span away) or raise Input volume in Sound settings.")
        }
        if voiceDB - noiseDB < 25 || noiseDB > -50 {
            p.append("Background noise is loud. Turn off fans, music or the TV, or move to a softer, quieter room.")
        }
        return p
    }

    /// `quietLead`: the first seconds are meant to be silence (the mic check): measure the room there.
    static func analyze(_ url: URL, quietLead: Double? = nil) -> ClipCheck? {
        guard let f = try? AVAudioFile(forReading: url), f.length > 0,
              let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
              (try? f.read(into: buf)) != nil, let ch = buf.floatChannelData else { return nil }
        let n = Int(buf.frameLength)
        let sr = f.processingFormat.sampleRate
        let x = UnsafeBufferPointer(start: ch[0], count: n)
        var peak: Float = 0
        var clipped = 0
        for v in x {
            let a = abs(v)
            if a > peak { peak = a }
            if a >= 0.985 { clipped += 1 }
        }
        let hop = max(1, Int(0.02 * sr))
        var db: [Double] = []
        var i = 0
        while i + hop <= n {
            var s: Double = 0
            for k in i..<(i + hop) { let v = Double(x[k]); s += v * v }
            db.append(10 * log10(s / Double(hop) + 1e-18))
            i += hop
        }
        guard !db.isEmpty else { return nil }
        func pct(_ a: [Double], _ q: Double) -> Double {
            let s = a.sorted()
            return s[min(s.count - 1, max(0, Int(q * Double(s.count - 1))))]
        }
        var noise = pct(db, 0.10)
        var talk = db
        if let lead = quietLead {
            let a = Int(0.3 / 0.02), b = Int(lead / 0.02)   // skip the button click
            if b > a + 5, b < db.count {
                noise = pct(Array(db[a..<b]), 0.5)
                talk = Array(db[b...])
            }
        }
        return ClipCheck(seconds: Double(n) / sr, peak: peak, clippedSamples: clipped, voiceDB: pct(talk, 0.95), noiseDB: noise)
    }
}

/// Plays one file at a time (the voice sample, the quick test).
@Observable
final class AudioSample: NSObject, AVAudioPlayerDelegate {
    private(set) var playing: URL?
    @ObservationIgnored private var player: AVAudioPlayer?

    func toggle(_ u: URL) {
        if playing == u { stop(); return }
        stop()
        guard let p = try? AVAudioPlayer(contentsOf: u) else { return }
        p.delegate = self
        p.play()
        player = p
        playing = u
    }

    func stop() {
        player?.stop()
        player = nil
        playing = nil
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { if self.player === player { self.stop() } }
    }
}

/// Records numbered clips (48 kHz, 24-bit mono WAV) into a voice's clips folder, and checks each one.
@Observable
final class VoiceRecorder: NSObject, AVAudioPlayerDelegate {
    private(set) var clips: [URL] = []
    private(set) var totalSeconds: Double = 0
    private(set) var isRecording = false
    private(set) var level: Double = 0
    private(set) var elapsed: Double = 0
    /// The check of the take just recorded.
    private(set) var lastCheck: ClipCheck?
    var error: String?
    /// For the mic check: the first seconds are silence, used to measure the room.
    @ObservationIgnored var quietLead: Double?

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

    func start(in dir: URL, maxSeconds: Double? = nil) {
        error = nil
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { ok in
                DispatchQueue.main.async { if ok { self.start(in: dir, maxSeconds: maxSeconds) } else { self.error = "Lyric Studio needs the microphone: allow it in System Settings → Privacy & Security → Microphone." } }
            }
            return
        case .denied, .restricted:
            error = "Lyric Studio needs the microphone: allow it in System Settings → Privacy & Security → Microphone."
            return
        default: break
        }
        player?.stop()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        folder = dir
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
            lastCheck = nil
            elapsed = 0
            timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                guard let self, let r = self.recorder else { return }
                r.updateMeters()
                self.level = max(0, min(1, (Double(r.averagePower(forChannel: 0)) + 50) / 50))
                self.elapsed = r.currentTime
                if let m = maxSeconds, r.currentTime >= m { self.stop() }
            }
        } catch { self.error = error.localizedDescription }
    }

    func stop() {
        guard isRecording else { return }
        recorder?.stop()
        recorder = nil
        timer?.invalidate()
        timer = nil
        isRecording = false
        level = 0
        if let folder { load(folder) }
        // a tap of the button by mistake: drop clips under half a second
        if let last = clips.last, Self.seconds(last) < 0.5 {
            remove(last)
            return
        }
        lastCheck = clips.last.flatMap { ClipCheck.analyze($0, quietLead: quietLead) }
    }

    func play(_ u: URL) {
        player = try? AVAudioPlayer(contentsOf: u)
        player?.play()
    }

    func remove(_ u: URL) {
        try? FileManager.default.trashItem(at: u, resultingItemURL: nil)
        lastCheck = nil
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
/// energy lines stretch the voice higher than normal talking, and the held sounds carry the tone of
/// sung notes, which helps the copy sing.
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
    static let held = [
        "Hold an 'ahhh' for about 3 seconds, like the last word of a song. Any note is fine.",
        "Stretch out 'yeeeaaah' for about 3 seconds, relaxed.",
        "Hold 'ohhh' low for 2 seconds, then 'ohhh' a bit higher for 2 seconds.",
        "Call a long 'heyyyy' like you're getting a friend's attention across a park.",
        "Hold 'eeee' for 2 seconds, then 'ooooo' for 2 seconds.",
        "Hum with your mouth closed for 3 seconds: mmmmm.",
        "Hold 'ahhh' on the lowest note that still feels easy, about 3 seconds.",
        "Hold 'ahhh' on the highest note that still feels easy (no squeaking or falsetto), about 3 seconds.",
        "Slide 'ooooh' slowly from your lowest easy note up to your highest, then back down.",
        "Say 'a, e, i, o, u' slowly, holding each one for a second: ahh, ehh, eee, ohh, ooo.",
    ]
    /// Rap delivery: fast flow, hard consonants, ad-libs and breath, the way songs actually use the voice.
    static let rap = [
        "Rap it fast, clear on every word: Pick it up, pack it up, back it up, stack it up, never let up.",
        "Hit the hard sounds: Big beats, bass kicks, pop, tick, top, check it, catch it, cut it.",
        "Ad-libs, each one different: Uh! Yeah! Let's go! Ayy! Woo! Okay, okay!",
        "Half-speed, heavy and slow: I been working, I been grinding, I been on it every night.",
        "Double-time, as fast as you can stay clear: Step in, step up, step out, never stepping back.",
        "Hype man, shouting: Make some noise! Hands up! One more time! Let me hear you!",
        "Smooth and laid back, like the hook of a chill song: Yeah, we just riding, windows down, nothing to prove.",
        "Breathy and close to the mic: Hey… you still up? I can't sleep either.",
        "Angry, punchy, every word hit hard: Don't! Ever! Count! Me! Out!",
        "Stretch the last word of each part: I been waiting so looong, now I'm finally hooome.",
        "Say these 'S' and 'SH' words clearly: She sells shiny shoes, special sauce, six sharp swords.",
        "Say these 'TH', 'V' and 'Z' words clearly: Those three thieves, very vivid views, zigzag buzzing bees.",
    ]
    /// More Harvard sentences (lists 4–10): each list of ten covers English sounds in natural proportions.
    static let moreSentences = [
        "Hoist the load to your left shoulder.", "Take the winding path to reach the lake.",
        "Note closely the size of the gas tank.", "Wipe the grease off his dirty face.",
        "Mend the coat before you go out.", "The wrist was badly strained and hung limp.",
        "The stray cat gave birth to kittens.", "The young girl gave no clear response.",
        "The meal was cooked before the bell rang.", "What joy there is in living.",
        "A king ruled the state in the early days.", "The ship was torn apart on the sharp reef.",
        "Sickness kept him home the third week.", "The wide road shimmered in the hot sun.",
        "The lazy cow lay in the cool grass.", "Lift the square stone over the fence.",
        "The rope will bind the seven books at once.", "Hop over the fence and plunge in.",
        "The friendly gang left the drug store.", "Mesh wire keeps chicks inside.",
        "The frosty air passed through the coat.", "The crooked maze failed to fool the mouse.",
        "Adding fast leads to wrong sums.", "The show was a flop from the very start.",
        "A saw is a tool used for making boards.", "The wagon moved on well oiled wheels.",
        "March the soldiers past the next hill.", "A cup of sugar makes sweet fudge.",
        "Place a rosebush near the porch steps.", "Both lost their lives in the raging storm.",
        "We talked of the side show in the circus.", "Use a pencil to write the first draft.",
        "He ran half way to the hardware store.", "The clock struck to mark the third period.",
        "A small creek cut across the field.", "Cars and busses stalled in snow drifts.",
        "The set of china hit the floor with a crash.", "This is a grand season for hikes on the road.",
        "The dune rose from the edge of the water.", "Those words were the cue for the actor to leave.",
        "A yacht slid around the point into the bay.", "The two met while playing on the sand.",
        "The ink stain dried on the finished page.", "The walled town was seized without a fight.",
        "The lease ran out in sixteen weeks.", "A tame squirrel makes a nice pet.",
        "The horn of the car woke the sleeping cop.", "The heart beat strongly and with firm strokes.",
        "The pearl was worn in a thin silver ring.", "The fruit peel was cut in thick slices.",
        "The Navy attacked the big task force.", "See the cat glaring at the scared mouse.",
        "There are more than two factors here.", "The hat brim was wide and too droopy.",
        "The lawyer tried to lose his case.", "The grass curled around the fence post.",
        "Cut the pie into large parts.", "Men strive but seldom get rich.",
        "Always close the barn door tight.", "He lay prone and hardly moved a limb.",
        "The slush lay deep along the street.", "A wisp of cloud hung in the blue air.",
        "A pound of sugar costs more than eggs.", "The fin was sharp and cut the clear water.",
        "The play seems dull and quite stupid.", "Bail the boat to stop it from sinking.",
        "The term ended in late June that year.", "A tusk is used to make costly gifts.",
        "Ten pins were set in order.", "The bill was paid every third week.",
    ]
    static let singFallback = [
        "Happy birthday to you, happy birthday to you.",
        "Row, row, row your boat, gently down the stream.",
        "Twinkle, twinkle, little star, how I wonder what you are.",
        "Oh, say can you see, by the dawn's early light.",
    ]
    static let free = "Free talk: tell a story, read any of your lyrics out loud, or talk about your day. Keep the energy up and change it often. Record as many of these as you like (aim for 10 minutes in all)."
}
