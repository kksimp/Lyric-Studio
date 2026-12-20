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
    /// Shown as a main-screen tab (no Done button; pick any song's take in step 4).
    var embedded = false
    var onNewTake: (URL) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @Environment(Library.self) private var library
    @State private var pickedTake: URL?
    private var activeTake: URL? { take ?? pickedTake }
    private var activeFolder: URL? { rendersFolder ?? pickedTake?.deletingLastPathComponent() }

    /// Every take of every song, newest songs first ("Song title: take name").
    private var allTakes: [(label: String, url: URL)] {
        var out: [(String, URL)] = []
        for song in library.songs {
            let dir = library.rendersFolder(for: song)
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            let audio = files.filter { ["mp3", "wav"].contains($0.pathExtension) && !$0.lastPathComponent.hasSuffix(".voice.wav") }
            let byName = Dictionary(grouping: audio) { $0.deletingPathExtension().lastPathComponent }
            let title = song.file.title.trimmingCharacters(in: .whitespaces).isEmpty ? "Untitled" : song.file.title
            for (name, group) in byName.sorted(by: { $0.key > $1.key }) {
                if let u = group.first(where: { $0.pathExtension == "mp3" }) ?? group.first { out.append(("\(title): \(name)", u)) }
            }
        }
        return out
    }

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
    @State private var trainSteps = 200
    @State private var message: String?
    @State private var preview: URL?
    @State private var compareBase: URL?
    @State private var compareTrained: URL?
    @State private var sample = AudioSample()
    @State private var tracker = PitchTracker()
    @State private var range: VoiceRange?
    @State private var finding = false
    @State private var grade: TakeGrade?
    @State private var failedClip: URL?
    @State private var failedHist: [Int: Double] = [:]
    @State private var coverage: [Int: Double] = [:]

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
            + VoiceScript.rap + VoiceScript.energyLevels + VoiceScript.moreSentences + singPrompts + [VoiceScript.free]
    }

    enum LineKind { case plain, hold(VoiceRange.Zone), slide, sing }

    /// Normal speaking-voice lines (the clear sentences): these are compared with your first clean
    /// take, so a drift in mic distance, input volume or room noise shows up straight away.
    private func isNormalVoice(_ i: Int) -> Bool {
        let a = VoiceScript.opening.count + lyricPrompts.count
        let b = a + VoiceScript.sentences.count + VoiceScript.energy.count + VoiceScript.held.count + VoiceScript.rap.count + VoiceScript.energyLevels.count
        return (i >= a && i < a + VoiceScript.sentences.count) || (i >= b && i < b + VoiceScript.moreSentences.count)
    }

    private var baselineURL: URL { voiceDir.appendingPathComponent("baseline.json") }

    /// Your first clean normal-voice take today: [voice dB, room dB, date].
    private func baseline() -> (voice: Double, noise: Double)? {
        guard let d = try? Data(contentsOf: baselineURL),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let v = o["voice_db"] as? Double, let n = o["noise_db"] as? Double,
              (o["day"] as? String) == Self.today else { return nil }
        return (v, n)
    }

    private static var today: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    private func consistency(_ c: ClipCheck) -> [String] {
        guard let b = baseline() else {
            if c.problems.isEmpty, let d = try? JSONSerialization.data(withJSONObject: ["voice_db": c.voiceDB, "noise_db": c.noiseDB, "day": Self.today]) {
                try? d.write(to: baselineURL)   // the first clean one sets today's reference
            }
            return []
        }
        var p: [String] = []
        let dv = c.voiceDB - b.voice
        if dv < -6 { p.append(String(format: "Quieter than your first takes (%.0f dB). Move back to a hand-span from the mic and use your normal voice.", dv)) }
        if dv > 6 { p.append(String(format: "Louder than your first takes (+%.0f dB). Ease back to a hand-span and your normal voice.", dv)) }
        if c.noiseDB - b.noise > 8 { p.append("The room is noisier than when you started. Check for a fan, TV or traffic.") }
        return p
    }

    /// What a line asks for, so the take can be graded (held notes, slides, sing-along).
    private func kind(_ i: Int) -> LineKind {
        let text = prompts[min(i, prompts.count - 1)]
        let heldStart = VoiceScript.opening.count + lyricPrompts.count + VoiceScript.sentences.count + VoiceScript.energy.count
        let singStart = heldStart + VoiceScript.held.count + VoiceScript.rap.count + VoiceScript.energyLevels.count + VoiceScript.moreSentences.count
        if text.contains("siren") || text.hasPrefix("Slide") { return .slide }
        if i >= heldStart && i < heldStart + VoiceScript.held.count {
            if text.contains("lowest note") { return .hold(.low) }
            if text.contains("highest note") { return .hold(.high) }
            if text.contains("a, e, i, o, u") { return .plain }
            return .hold(.any)
        }
        if i >= singStart && i < singStart + singPrompts.count { return .sing }
        return .plain
    }

    private func zone(_ i: Int) -> VoiceRange.Zone {
        if case .hold(let z) = kind(i) { return z }
        return .any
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
        end += VoiceScript.energyLevels.count
        if i < end { return "Energy levels: same words calm, normal, hyped" }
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
                if !embedded { Button("Done") { stopAll(); dismiss() }.keyboardShortcut(.cancelAction) }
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
            loadCoverage()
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
        tracker.stop()
        finding = false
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
                    if !checker.isRecording, let c = checker.lastCheck { CheckResult(check: c, goodText: "Sounds great. Your room and level are ready.") }
                }
                .padding(4)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Find my range (10 seconds)").font(.headline)
                    Text("Press the button and slide “ooooh” from your lowest easy note up to your highest easy note, then back down. No straining. Held-note lines are graded against this.")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        Button { finding ? finishRange() : findRange() } label: {
                            Label(finding ? "Stop" : (range == nil ? "Find my range" : "Find it again"), systemImage: finding ? "stop.fill" : "music.note")
                                .frame(minWidth: 150)
                        }
                        .buttonStyle(.filled(finding ? .red : Theme.accent))
                        .disabled(checker.isRecording)
                        PitchBar(note: tracker.note, range: finding ? nil : range).frame(maxWidth: 260)
                        Spacer()
                    }
                    if let r = range, !finding {
                        Label("Your range: \(r.text) (\(Int(r.span.rounded())) notes)", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green).font(.callout)
                    }
                }
                .padding(4)
            }
        }
    }

    private func findRange() {
        message = nil
        tracker.start()
        finding = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { if finding { finishRange() } }
    }

    private func finishRange() {
        let n = tracker.steadyNotes.sorted()
        tracker.stop()
        finding = false
        guard n.count > 20 else { message = "Didn't hear a clear note. Try again a bit louder, sliding slowly."; return }
        let r = VoiceRange(low: n[n.count / 20], high: n[n.count * 19 / 20])
        guard r.span >= 4 else { message = "That was only a few notes. Slide from really low to really high and try again."; return }
        range = r
        r.save(voiceName)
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
                    .onChange(of: voiceName) { _, _ in rec.load(clipsDir); loadInfo(); loadCoverage() }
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
                    Button { dropFailed(); prompt = max(0, prompt - 1) } label: { Image(systemName: "chevron.left") }
                        .disabled(prompt == 0 || rec.isRecording)
                        .help("Previous line")
                    Button {
                        if rec.isRecording { finishTake() } else { startTake() }
                    } label: {
                        Label(rec.isRecording ? "Stop" : "Record", systemImage: rec.isRecording ? "stop.circle.fill" : "record.circle")
                            .frame(width: 110)
                    }
                    .buttonStyle(.filled(rec.isRecording ? .red : Theme.accent))
                    .keyboardShortcut(.space, modifiers: [])
                    Button {
                        if failedClip != nil { cantDo() } else { prompt = min(prompts.count - 1, prompt + 1) }
                    } label: { Image(systemName: "chevron.right") }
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
                if rec.isRecording || tracker.running {
                    PitchBar(note: tracker.note, range: range, zone: zone(prompt))
                }
                if !rec.isRecording, let g = grade {
                    if g.passed {
                        Label(g.good, systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(g.problems, id: \.self) { p in
                                Label(p, systemImage: "exclamationmark.triangle.fill").foregroundStyle(g.color).font(.callout)
                            }
                            HStack {
                                Text("Press Space to try this line again.").font(.callout.weight(.medium))
                                Spacer()
                                Button("Can't do this one") { cantDo() }
                                    .help(g.audioOK ? "Keep this take anyway and move on" : "Drop this take and move on")
                            }
                        }
                    }
                }
            }
            .padding(12)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))

            if let r = range {
                RangeCoverage(range: r, seconds: coverage)
            } else {
                Text("Tip: find your range in step 1 to grade held notes and see which notes you've covered.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Text("Space starts and stops. A good take moves to the next line; one that isn't right stays put so you can try again (or press Can't do this one). Talk the way you perform: some lines hyped, some low. Mess up? Press Redo. Stop any time: it picks up here next time.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func redo() {
        if failedClip != nil { dropFailed(); return }
        guard let last = rec.clips.last else { return }
        rec.remove(last)
        setCoverage(last, nil)
        grade = nil
        if let p = lastPrompt { prompt = p; lastPrompt = nil }
    }

    private func startTake() {
        sample.stop()
        dropFailed()
        grade = nil
        rec.start(in: clipsDir)
        tracker.start()
    }

    /// Grade the take: a good one moves on, one that isn't right stays on the line for another go.
    private func finishTake() {
        tracker.stop()
        rec.stop()
        guard let clip = rec.clips.last, let check = rec.lastCheck else { grade = nil; return }   // a mis-tap
        let g = gradeTake(prompt, check: check)
        grade = g
        if g.passed {
            setCoverage(clip, tracker.histogram)
            lastPrompt = prompt
            prompt = min(prompts.count - 1, prompt + 1)
        } else {
            failedClip = clip
            failedHist = tracker.histogram
        }
    }

    /// Give up on this line: keep the take if it only missed the note (it's still good voice), else drop it.
    private func cantDo() {
        if let f = failedClip {
            if grade?.audioOK == true { setCoverage(f, failedHist) } else { rec.remove(f) }
        }
        failedClip = nil
        grade = nil
        lastPrompt = nil
        prompt = min(prompts.count - 1, prompt + 1)
    }

    private func dropFailed() {
        guard let f = failedClip else { return }
        rec.remove(f)
        failedClip = nil
        grade = nil
    }

    private func gradeTake(_ i: Int, check: ClipCheck) -> TakeGrade {
        var g = TakeGrade(audioOK: check.problems.isEmpty, problems: check.problems)
        if g.audioOK && isNormalVoice(i) { g.problems += consistency(check) }
        let s = tracker.samples
        switch kind(i) {
        case .plain:
            g.good = "Good take."
        case .hold(let z):
            let h = tracker.longestHold
            if h.seconds < 1.5 {
                g.problems.append(String(format: "Hold one steady note longer: you held %.1f s, aim for 2 or more.", h.seconds))
            } else if let r = range, r.color(h.note, zone: z) != .green {
                let want = z == .low ? "lower, near \(Pitch.name(r.low))" : z == .high ? "higher, near \(Pitch.name(r.high))" : "inside \(r.text)"
                g.problems.append("You held \(Pitch.name(h.note)). Aim \(want).")
                g.color = r.color(h.note, zone: z) == .yellow ? .yellow : .red
            }
            g.good = String(format: "Held %@ for %.1f s.", Pitch.name(h.note), h.seconds)
        case .slide:
            let n = tracker.steadyNotes
            let spread = (n.max() ?? 0) - (n.min() ?? 0)
            let need = range.map { max(5, $0.span * 0.6) } ?? 7
            if spread < need {
                g.problems.append("Slide wider: that covered \(Int(spread.rounded())) notes, aim for \(Int(need.rounded())) (all the way low to all the way high).")
            }
            g.good = "Nice slide: \(Int(spread.rounded())) notes."
        case .sing:
            var pitched = 0.0, inside = 0.0
            for x in s {
                guard let m = x.note else { continue }
                pitched += x.seconds
                if let r = range, r.color(m) == .green { inside += x.seconds }
            }
            if pitched < 1.5 {
                g.problems.append("That sounded spoken. Sing it: stretch the words into notes (any tune).")
            } else if range != nil {
                if inside / pitched < 0.6 {
                    g.problems.append("Most of it was outside your range. Try it in a more comfortable key.")
                    g.color = .yellow
                }
            }
            g.good = String(format: "Sung: %.1f s of notes.", pitched)
        }
        if !g.audioOK { g.color = .orange }
        return g
    }

    // seconds recorded per note, per take (coverage.json), for the range map
    private var coverageURL: URL { voiceDir.appendingPathComponent("coverage.json") }

    private func loadCoverage() {
        let all = (try? Data(contentsOf: coverageURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [String: Double]] } ?? [:]
        var c: [Int: Double] = [:]
        for (_, h) in all { for (k, v) in h { if let m = Int(k) { c[m, default: 0] += v } } }
        coverage = c
        range = VoiceRange.load(voiceName)
    }

    private func setCoverage(_ clip: URL, _ hist: [Int: Double]?) {
        var all = (try? Data(contentsOf: coverageURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [String: Double]] } ?? [:]
        all[clip.lastPathComponent] = hist.map { Dictionary(uniqueKeysWithValues: $0.map { ("\($0.key)", $0.value) }) }
        try? FileManager.default.createDirectory(at: voiceDir, withIntermediateDirectories: true)
        if let d = try? JSONSerialization.data(withJSONObject: all) { try? d.write(to: coverageURL) }
        loadCoverage()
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
                        Text("Standard (about 20 min)").tag(200)
                        Text("Longer (about 40 min)").tag(400)
                        Text("Short (about 12 min)").tag(110)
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
        if take == nil {
            Picker("Song take", selection: $pickedTake) {
                Text("Pick a take…").tag(URL?.none)
                ForEach(allTakes, id: \.url) { t in Text(t.label).tag(Optional(t.url)) }
            }
            .frame(maxWidth: 520)
            .help("Any take from any of your songs")
        }
        if let take = activeTake {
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
                        if isTrained {
                            HStack(spacing: 12) {
                                Button("Before / after") { compare(take) }
                                    .disabled(!ready || busy)
                                    .help("Sings the same 20 seconds twice: with the quick copy and with your trained voice (about 7 minutes)")
                                if let a = compareBase {
                                    Button { sample.toggle(a) } label: { Label(sample.playing == a ? "Stop" : "Before: quick copy", systemImage: sample.playing == a ? "stop.fill" : "play.fill") }
                                }
                                if let b = compareTrained {
                                    Button { sample.toggle(b) } label: { Label(sample.playing == b ? "Stop" : "After: trained voice", systemImage: sample.playing == b ? "stop.fill" : "play.fill") }
                                }
                                Spacer()
                            }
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
                Text("Pick a take above to sing it in your voice. (On a song's Beat step, “My voice…” next to a take brings you here with it picked.)")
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

    /// The same busiest ~20 s sung twice, untrained then trained, to hear what training changed.
    private func compare(_ take: URL) {
        sample.stop()
        message = nil
        compareBase = nil
        compareTrained = nil
        let dir = voiceDir.appendingPathComponent("previews", isDirectory: true)
        let shiftArg = shift == Self.autoShift ? "auto" : "\(shift)"
        func run(_ model: String, _ name: String, then: @escaping (URL) -> Void) {
            let j = RenderJob(mode: .final)
            job = j
            j.run(args: ["voice", "convert", take.path, "--voice", voiceDir.path, "--out-dir", dir.path, "--name", name,
                         "--shift", shiftArg, "--steps", "\(steps)", "--model", model, "--preview"]) { j in
                guard j.error == nil, let f = j.finishedFile else { return }
                then(f)
            }
        }
        run("base", "before") { a in
            compareBase = a
            message = "Before is ready. Making the after…"
            run("trained", "after") { b in
                compareTrained = b
                message = "Both ready: play Before, then After."
            }
        }
    }

    private func convert(_ take: URL, preview isPreview: Bool) {
        guard let rendersFolder = activeFolder else { return }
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
            var extra: [String] = []
            if let b = j.result["breaths"] as? Int, b > 0 { extra.append("\(b) of your breaths added") }
            if let w = j.result["watchdog"] as? [String], !w.isEmpty { extra.append("Watchdog: " + w.joined(separator: "; ")) }
            let tail = extra.isEmpty ? "" : "\n" + extra.joined(separator: ". ") + "."
            if isPreview {
                preview = f
                message = "Test ready\(moved). Playing it now.\(tail)"
                sample.toggle(f)
            } else {
                message = "Made “\(name)”\(moved). It's in your takes.\(tail)"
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
    /// The same words at three energies, so the copy doesn't go flat on big hooks.
    static let energyLevels = [
        "Calm, almost talking to yourself: I've been thinking about it all night.",
        "Normal, like talking to a friend: I've been thinking about it all night.",
        "Hyped, like the hook of the song: I've been thinking about it all night!",
        "Calm: We came from nothing, and we're still here.",
        "Normal: We came from nothing, and we're still here.",
        "Hyped, full voice: We came from nothing, and we're still here!",
        "Calm: Turn it up a little, just a little.",
        "Normal: Turn it up a little, just a little.",
        "Hyped, all the way: Turn it up! Turn it all the way up!",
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

/// How a take went: audio problems (distorted, quiet, noisy) and, for held notes / slides / singing,
/// whether it did what the line asked.
struct TakeGrade {
    var audioOK: Bool
    var problems: [String]
    var good = "Good take."
    var color: Color = .orange
    var passed: Bool { problems.isEmpty }
}
