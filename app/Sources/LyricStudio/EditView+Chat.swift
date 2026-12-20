import SwiftUI

/// The chat bar's brain on the app side: a map of the song for the local model, and turning each
/// action it proposes into a concrete step you confirm with “Do it”.
extension EditView {
    // MARK: Chat

    struct SectionInfo { let name: String; let occurrence: Int; let first: Int; let last: Int; let start: Double; let end: Double }

    /// Sections from the .lyric tags, with times from the word timing (lines are 1-based).
    var sections: [SectionInfo] {
        guard timing != nil, edits != nil else { return [] }
        var runs: [(String, Int, Int)] = []
        var current: String?
        var idx = 0
        for raw in song.file.lyrics.components(separatedBy: "\n") {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            if LyricFile.isTag(t) { current = String(t.dropFirst().dropLast()); continue }
            idx += 1
            if let c = current {
                if let last = runs.last, last.0 == c, last.2 == idx - 1 { runs[runs.count - 1].2 = idx } else { runs.append((c, idx, idx)) }
            }
        }
        var count: [String: Int] = [:]
        return runs.compactMap { name, a, b in
            guard let s = lineStart(a), let e = lineEnd(b) else { return nil }
            count[name, default: 0] += 1
            return SectionInfo(name: name, occurrence: count[name]!, first: a, last: b, start: s, end: e)
        }
    }

    func wordIndices(line n: Int) -> [Int] {
        guard let timing else { return [] }
        return timing.words.indices.filter { timing.words[$0].line == n - 1 }
    }
    func lineStart(_ n: Int) -> Double? { wordIndices(line: n).first.flatMap { edits?.spans[$0].start } }
    func lineEnd(_ n: Int) -> Double? { wordIndices(line: n).last.flatMap { edits?.spans[$0].end } }

    var layerNames: [(name: String, visible: Bool)] {
        stack.sounds.map { l in
            let tone = ["808", "kick", "bassdrop", "impact"].contains(l.kind) ? String(format: ", %.0f Hz", l.pitch) : ""
            return ("\(l.title.replacingOccurrences(of: " · ", with: " ")) at \(time(l.at))\(tone), \(String(format: "%+.0f", l.gain)) dB", l.enabled)
        }
            + stack.vocalFX.map { ("\($0.title)\($0.target.map { " on \($0)" } ?? "") at \(time($0.start))", $0.enabled) }
            + stack.wordLayers.map { w in (timing.map { t in "word edit “\(t.words[w.group].word)”" } ?? "word edit", w.visible) }
    }

    func time(_ s: Double) -> String { String(format: "%d:%04.1f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60)) }

    func songContext() -> [String: Any] {
        let t = player.currentTime
        var ctx: [String: Any] = ["bpm": planBPM ?? 0, "duration": player.duration, "playhead": t,
                                  "presets": PresetStore.all.map(\.name)]
        if let timing {
            ctx["lines"] = timing.lines.indices.compactMap { n -> [String: Any]? in
                guard let s = lineStart(n + 1) else { return nil }
                return ["n": n + 1, "start": s, "text": timing.lines[n]]
            }
            if let i = edits?.spans.firstIndex(where: { $0.end >= t }) { ctx["playhead_line"] = timing.words[i].line + 1 }
        }
        ctx["sections"] = sections.map { ["name": $0.name, "occurrence": $0.occurrence, "first_line": $0.first,
                                          "last_line": $0.last, "start": $0.start, "end": $0.end] }
        ctx["layers"] = layerNames.map { ["name": $0.name, "visible": $0.visible] }
        if let take { ctx["take"] = take.deletingPathExtension().lastPathComponent }
        if let fx = ProfileStore.load(song.file.profileName)?.effects, !fx.isEmpty { ctx["liked_effects"] = fx }
        return ctx
    }

    func sendChat(_ text: String) {
        chat.messages.append(.init(fromUser: true, text: text))
        // "undo" and "what did you do?" are answered right here, without the AI
        switch Self.localIntent(text) {
        case .undo?: undoChat(); return
        case .explain?: explainChat(); return
        case nil: break
        }
        chat.thinking = true
        chat.proposal = []
        chat.request = text
        let askedAbout = take
        Task { @MainActor in
            defer { chat.thinking = false }
            do {
                let (reply, actions) = try await chat.ask(text, context: songContext())
                // a plan for another take would point at the wrong words
                guard self.take == askedAbout else {
                    chat.messages.append(.init(fromUser: false, text: "You switched takes while I was thinking, so I dropped that plan. Ask me again here."))
                    return
                }
                var steps: [ChatModel.Step] = []
                var skipped: [String] = []
                for a in actions {
                    if let s = await resolveAsync(a) { steps.append(s) } else { skipped.append(whyNot(a)) }
                }
                var answer = reply.isEmpty ? (steps.isEmpty ? "I'm not sure what to change. Can you say it another way?" : "Here's the plan:") : reply
                if !skipped.isEmpty {
                    answer = steps.isEmpty ? skipped.joined(separator: " ") : answer + "\n" + skipped.joined(separator: " ")
                }
                chat.messages.append(.init(fromUser: false, text: answer))
                chat.proposal = steps
            } catch EngineError.busy {
                chat.messages.append(.init(fromUser: false, text: "I'm busy with a render or bake right now. Ask me again when it's done."))
            } catch {
                chat.messages.append(.init(fromUser: false, text: "Something went wrong: \(error.localizedDescription)"))
            }
        }
    }

    /// A plain explanation for an action that couldn't be turned into a step.
    func whyNot(_ a: [String: Any]) -> String {
        let type = a["type"] as? String ?? ""
        if ["adjust_layer", "hide_layer", "show_layer", "remove_layer"].contains(type) {
            let name = a["layer"] as? String ?? "that"
            return "There's no “\(name)” layer on this take\(take.map { $0.lastPathComponent.contains(" + ") ? " (it's baked into the audio)" : "" } ?? ""), so I can't change it. I can add a new layer on top instead."
        }
        if type == "stretch_word" { return "I couldn't find that word to stretch." }
        if timing == nil { return "I need the words found first (press “Find the words”) to place that." }
        return "I couldn't place one step (\(type))."
    }

    /// resolve(), plus anything that needs a quick look at the audio first (matching a bass note).
    func resolveAsync(_ a: [String: Any]) async -> ChatModel.Step? {
        guard a["type"] as? String == "add_sound", let m = a["match_bass_at"], let take else { return resolve(a) }
        let at = (m as? Bool) == true ? (whereTime(a["where"]) ?? rangeTimes(a["range"]).map { ($0.0, "") })?.0 : whereTime(m)?.0
        guard let at, let r = try? await Engine.quick(["bassnote", take.path, "--at", "\(at)"]),
              let hz = r["note_hz"] as? Double, let note = r["note"] as? String else { return resolve(a) }
        var b = a
        b["_pitch"] = hz
        b["_note"] = note
        return resolve(b)
    }

    func norm(_ s: String) -> String {
        var t = s.lowercased().filter { $0.isLetter || $0.isNumber }
        if t.hasSuffix("s") && t.count > 3 { t.removeLast() }
        return t
    }

    func section(_ name: String, _ occurrence: Int) -> SectionInfo? {
        let all = sections
        let exact = all.filter { norm($0.name) == norm(name) }
        if let s = exact.first(where: { $0.occurrence == occurrence }) ?? (occurrence <= exact.count && occurrence > 0 ? exact[occurrence - 1] : nil) {
            return s
        }
        let loose = all.filter { norm($0.name).hasPrefix(norm(name)) || norm(name).hasPrefix(norm($0.name)) }
        return occurrence > 0 && occurrence <= loose.count ? loose[occurrence - 1] : loose.first
    }

    /// A moment in the song from the AI's WHERE (plus a description for the step).
    func whereTime(_ w: Any?) -> (Double, String)? {
        guard let w = w as? [String: Any] else { return (player.currentTime, "at the playhead (\(time(player.currentTime)))") }
        if w["here"] != nil { return (player.currentTime, "at the playhead (\(time(player.currentTime)))") }
        if let t = (w["time"] as? Double) ?? (w["time"] as? Int).map(Double.init) { return (t, "at \(time(t))") }
        if let n = w["line"] as? Int, let t = lineStart(n) { return (t, "at the start of L\(n) (\(time(t)))") }
        if let name = w["section"] as? String, let s = section(name, w["occurrence"] as? Int ?? 1) {
            return (s.start, "at the start of \(s.name) #\(s.occurrence) (\(time(s.start)))")
        }
        if let word = w["word"] as? String, let timing, let edits {
            let hits = timing.words.indices.filter { norm(timing.words[$0].word) == norm(word) && !timing.words[$0].isSkipped }
            let k = (w["occurrence"] as? Int ?? 1) - 1
            if k >= 0, k < hits.count { let t = edits.spans[hits[k]].start; return (t, "on “\(timing.words[hits[k]].word)” (\(time(t)))") }
        }
        return nil
    }

    /// RANGE {"word": "x", "occurrence": "all" | n}: the spots where that word is sung.
    func wordSpots(_ r: Any?) -> (spots: [[Double]], label: String)? {
        guard let r = r as? [String: Any], let timing, let edits else { return nil }
        if let phrase = r["phrase"] as? String { return phraseSpots(phrase, word: r["word"] as? String, occurrence: r["occurrence"]) }
        guard let word = r["word"] as? String else { return nil }
        let hits = timing.words.indices.filter { norm(timing.words[$0].word) == norm(word) }
        guard !hits.isEmpty else { return nil }
        let pick: [Int]
        if let n = r["occurrence"] as? Int { pick = n >= 1 && n <= hits.count ? [hits[n - 1]] : [] } else { pick = hits }
        guard !pick.isEmpty else { return nil }
        let shown = timing.words[pick[0]].word.trimmingCharacters(in: .punctuationCharacters)
        return (pick.map { spot($0) },
                pick.count == 1 ? "“\(shown)” (\(time(edits.spans[pick[0]].start)))" : "every “\(shown)”")
    }

    /// [start, end, next word's start]: the engine follows a held word to its sung end but not past
    /// the next word.
    func spot(_ i: Int) -> [Double] {
        guard let edits else { return [] }
        let next = i + 1 < edits.spans.count ? edits.spans[i + 1].start : (player.duration > 0 ? player.duration : edits.spans[i].end + 2)
        return [edits.spans[i].start, edits.spans[i].end, next]
    }

    /// RANGE {"phrase": "took her to the O", "word": "O"}: every time the phrase is sung, the spot of
    /// that word inside it (or the whole phrase when no word is given).
    func phraseSpots(_ phrase: String, word: String?, occurrence: Any?) -> (spots: [[Double]], label: String)? {
        guard let timing, let edits else { return nil }
        let ph = phrase.split(whereSeparator: { $0 == " " }).map { norm(String($0)) }.filter { !$0.isEmpty }
        guard !ph.isEmpty else { return nil }
        let ws = timing.words.map { norm($0.word) }
        var starts: [Int] = []
        var i = 0
        while i + ph.count <= ws.count {
            if Array(ws[i..<i + ph.count]) == ph { starts.append(i); i += ph.count } else { i += 1 }
        }
        if let n = occurrence as? Int { starts = n >= 1 && n <= starts.count ? [starts[n - 1]] : [] }
        guard !starts.isEmpty else { return nil }
        let inner = word.map(norm)
        let k = inner.flatMap { w in ph.lastIndex(of: w) }       // e.g. "O" is the 5th word of the phrase
        let spots: [[Double]] = starts.map { st in
            if let k { return spot(st + k) }
            var r = spot(st + ph.count - 1)
            r[0] = edits.spans[st].start
            return r
        }
        let shownPhrase = "“\(phrase)”"
        let label = k != nil ? "“\(word!)” in \(shownPhrase)" : shownPhrase
        return (spots, starts.count == 1 ? "\(label) (\(time(spots[0][0])))" : "every \(label)")
    }

    /// A stretch of the song from the AI's RANGE.
    func rangeTimes(_ r: Any?) -> (Double, Double, String)? {
        if let w = wordSpots(r), let a = w.spots.first?.first, let b = w.spots.last?.last { return (a, b, w.label) }
        let dur = player.duration > 0 ? player.duration : (timing?.duration ?? 0)
        guard let r = r as? [String: Any] else { return nil }
        if r["whole_song"] != nil { return (0, dur, "the whole song") }
        if let n = r["line"] as? Int, let a = lineStart(n), let b = lineEnd(n) { return (max(0, a - 0.15), min(dur, b + 0.15), "L\(n)") }
        if let ls = r["lines"] as? [Int], ls.count == 2, let a = lineStart(ls[0]), let b = lineEnd(ls[1]) {
            return (max(0, a - 0.15), min(dur, b + 0.15), "L\(ls[0])–L\(ls[1])")
        }
        if let name = r["section"] as? String, let s = section(name, r["occurrence"] as? Int ?? 1) {
            return (max(0, s.start - 0.15), min(dur, s.end + 0.15), "\(s.name) #\(s.occurrence)")
        }
        if let sec = (r["here_seconds"] as? Double) ?? (r["here_seconds"] as? Int).map(Double.init) {
            let a = player.currentTime
            return (a, min(dur, a + sec), "the next \(Int(sec)) s from the playhead")
        }
        if let t = r["time"] as? [Double], t.count == 2 { return (t[0], t[1], "\(time(t[0]))–\(time(t[1]))") }
        if let f = whereTime(r["from"] ?? ["here": true]), let to = r["to"], let e = whereTime(to), e.0 > f.0 {
            return (f.0, e.0, "\(time(f.0)) until \(e.1.replacingOccurrences(of: "at the start of ", with: ""))")
        }
        return nil
    }

    /// How many beats into the song's bar time `t` is (0 = downbeat), for locking patterns to it.
    func phaseInBar(_ t: Double) -> Double? {
        guard let bpm = planBPM, bpm > 0, let bar = barPhase ?? gridPhase else { return nil }
        let beats = (t - bar) / (60 / bpm)
        return ((beats.truncatingRemainder(dividingBy: 4)) + 4).truncatingRemainder(dividingBy: 4).rounded()
    }

    enum Grid { case bar, beat, sixteenth }

    /// Beat-aware placement: nearest bar start, beat or 16th of the song's own grid.
    func snap(_ t: Double, to grid: Grid) -> Double {
        guard let bpm = planBPM, bpm > 0 else { return t }
        let beat = 60 / bpm
        let (phase, step): (Double?, Double) = switch grid {
        case .bar: (barPhase ?? gridPhase, 4 * beat)
        case .beat: (gridPhase, beat)
        case .sixteenth: (gridPhase, beat / 4)
        }
        guard let phase else { return t }
        return max(0, phase + ((t - phase) / step).rounded() * step)
    }

    enum LayerRef { case sound(UUID), fx(UUID), word(Int) }

    /// "1:16" or "76.4" mentioned in a layer name -> seconds.
    func mentionedTime(_ name: String) -> Double? {
        if let m = name.range(of: #"(\d+):(\d{1,2}(?:\.\d+)?)"#, options: .regularExpression) {
            let parts = name[m].split(separator: ":")
            if parts.count == 2, let mi = Double(parts[0]), let se = Double(parts[1]) { return mi * 60 + se }
        }
        return nil
    }

    func findLayer(_ name: String) -> LayerRef? {
        let q = norm(name.replacingOccurrences(of: #"\bat\s+\d+:\d+(\.\d+)?"#, with: "", options: .regularExpression))
        guard !q.isEmpty else { return nil }
        let matches = stack.sounds.filter { l in
            let names = [l.title, l.kind, SoundEditorView.Kind(rawValue: l.kind)?.title ?? ""].map(norm)
            return names.contains(where: { !$0.isEmpty && ($0.contains(q) || q.contains($0)) })
        }
        if let t = mentionedTime(name), let best = matches.min(by: { abs($0.at - t) < abs($1.at - t) }) { return .sound(best.id) }
        if let l = matches.last { return .sound(l.id) }
        for f in stack.vocalFX.reversed() where norm(f.title).contains(q) || q.contains(norm(f.title)) || q.contains(norm(f.kind.rawValue)) {
            return .fx(f.id)
        }
        if let timing {
            for w in stack.wordLayers where q.contains(norm(timing.words[w.group].word)) { return .word(w.group) }
        }
        return nil
    }

    /// Turn one AI action into a concrete step (nil if it can't be placed).
    func resolve(_ a: [String: Any]) -> ChatModel.Step? {
        switch a["type"] as? String {
        case "add_sound":
            guard let raw = a["sound"] as? String, let kind = SoundEditorView.Kind(rawValue: raw == "808" ? "808" : raw) else { return nil }
            if let w = wordSpots(a["where"] ?? a["range"]), w.spots.count > 1 {   // e.g. a crash on every "shit"
                let gain = (a["volume_db"] as? Double) ?? (SoundEditorView.Kind.drums.contains(kind) ? -6 : -4)
                let layers = w.spots.map { sp -> SoundLayer in
                    let at = (a["free_timing"] as? Bool) == true ? sp[0] : snap(sp[0], to: .sixteenth)
                    return SoundLayer(kind: kind.rawValue, rhythm: "one", bars: 1, bpm: planBPM ?? 90, swing: 0, at: at,
                                      pitch: kind.defaultPitch, length: kind.defaultLength, drop: kind.defaultSlide, punch: 0.5,
                                      drive: kind.defaultDrive, gain: gain, describe: kind.describe)
                }
                return .init(text: "Add \(kind.title) on \(w.label) (\(layers.count)×)") {
                    stack.sounds += layers
                    autoMix(focus: layers.first?.at)
                }
            }
            let range = rangeTimes(a["range"])
            guard let (t, wdesc) = range.map({ ($0.0, "from \($0.2)") }) ?? whereTime(a["where"]) else { return nil }
            var pattern = a["pattern"] as? String ?? (range != nil ? "every-beat" : "one")
            if SoundEditorView.Rhythm(rawValue: pattern) == nil { pattern = "one" }
            let beat = 60 / (planBPM ?? 90)
            let free = (a["free_timing"] as? Bool) == true
            // beat-aware unless asked: patterns start on a bar, single hits on a beat (a riser ends on one)
            let at = free ? t : snap(t, to: .beat)
            var span: Double?
            var bars = a["bars"] as? Int ?? 4
            if let range, pattern != "one" {
                let end = free ? range.1 : snap(range.1, to: .beat)
                span = max(beat, end - at)
                bars = max(1, Int((span! / (4 * beat)).rounded(.up)))
            }
            let gain = (a["volume_db"] as? Double) ?? (a["volume_db"] as? Int).map(Double.init) ?? (SoundEditorView.Kind.drums.contains(kind) ? -6 : -4)
            var pitch = kind.defaultPitch
            var length = kind.defaultLength
            var noteText = ""
            if let hz = num(a["pitch_hz"]), hz > 0 {
                pitch = hz
                noteText = String(format: " at %.0f Hz", hz)
            } else if let hz = a["_pitch"] as? Double, [.eight08, .kick, .bassdrop].contains(kind) {
                pitch = hz
                noteText = " in \(a["_note"] as? String ?? "the same note") (matched to the bass at that spot)"
            }
            if kind == .eight08 && pattern == "half" { length = min(2 * beat * 0.95, 2.5) }   // let each boom ring
            if kind == .eight08 && pattern == "whole" { length = min(4 * beat * 0.95, 3.0) }
            var layer = SoundLayer(kind: kind.rawValue, rhythm: pattern, bars: bars, bpm: planBPM ?? 90, swing: 0, at: at,
                                   pitch: pitch, length: length, drop: kind == .eight08 ? 0.5 : kind.defaultSlide, punch: 0.5,
                                   drive: kind.defaultDrive, gain: gain,
                                   describe: pattern == "one" ? kind.describe : "\(kind.describe) playing \(pattern)")
            layer.span = span
            layer.phaseBeats = phaseInBar(at)
            if let f = (a["fade_out_seconds"] as? Double) ?? (a["fade_out_seconds"] as? Int).map(Double.init), f > 0 { layer.fadeOut = f }
            let rtitle = SoundEditorView.Rhythm(rawValue: pattern)?.title.lowercased() ?? pattern
            let what = pattern == "one" ? kind.title : (span != nil ? "\(kind.title) \(rtitle)" : "\(kind.title) \(rtitle) for \(bars) bars")
            let fade = layer.fadeOut.map { String(format: ", fading out over %.0f s", $0) } ?? ""
            return .init(text: "Add \(what)\(noteText) \(wdesc)\(fade)") { stack.sounds.append(layer); autoMix(focus: at) }
        case "add_vocal_effect", "add_song_effect":
            guard let e = a["effect"] as? String, let (s, t, rdesc) = rangeTimes(a["range"]) else { return nil }
            let map: [String: VocalFXLayer.Kind] = ["reverb": .reverb, "echo": .echo, "double": .double, "backup": .backup,
                                                     "ai_harmonies": .aiBackup, "harmonies": .aiBackup, "radio": .radio,
                                                     "vocal_gain": .vocalGain, "beat_dropout": .beatMute, "beat_mute": .beatMute,
                                                     "filter_build": .filterSweep, "filter_sweep": .filterSweep, "tape_stop": .tapeStop,
                                                     "fade_in": .fadeIn, "fade_out": .fadeOut,
                                                     "autotune": .autotune, "auto_tune": .autotune, "stutter": .stutter,
                                                     "swell": .swell, "reverse_reverb": .swell, "pan": .pan, "tone": .tone, "eq": .tone,
                                                     "beat_pump": .beatPump, "pump": .beatPump, "sidechain": .beatPump,
                                                     "volume": .volume, "song_volume": .volume]
            guard let kind = map[e] else { return nil }
            var fx = VocalFXLayer(kind: kind, start: s, end: t)
            if let w = wordSpots(a["range"]) {
                fx.ranges = w.spots
                fx.target = w.label
            }
            let times = fx.ranges.map { " (\($0.count)×)" } ?? ""
            let washed = fx.wash != nil ? " (washed: reverb on the repeats)" : ""
            fx.bpm = planBPM ?? 90
            if let v = (a["amount_db"] as? Double) ?? (a["amount_db"] as? Int).map(Double.init) { fx.amount = v }
            if let v = a["size"] as? Double { fx.size = min(1, max(0, v)) }
            if kind == .echo, let w = num(a["wash"]), w > 0 { fx.wash = min(1, w) }
            if kind == .echo, let ms = num(a["delay_ms"]), ms > 0 { fx.delayMs = min(1500, ms) }
            if kind == .echo, let n = a["note"] as? String, ["16th", "8th-triplet", "8th", "dotted-8th", "quarter"].contains(n) { fx.note = n }
            if kind == .vocalGain { fx.amount = num(a["gain_db"]) ?? num(a["amount_db"]) ?? 3 }
            if kind == .beatMute { fx.amount = num(a["depth_db"]) ?? -60 }
            if kind == .filterSweep {
                let down = (a["direction"] as? String) == "down"
                fx.fromHz = down ? 18000 : 300
                fx.toHz = down ? 300 : 18000
            }
            if let v = a["interval"] as? String, VocalFXLayer.intervals.contains(where: { $0.0 == v }) { fx.interval = v }
            switch kind {
            case .autotune:
                let style = (a["style"] as? String)?.lowercased() ?? ""
                fx.strength = num(a["strength"]).map { min(1, max(0, $0)) }
                    ?? (style.contains("hard") || style.contains("robot") || style.contains("t-pain") ? 1.0
                        : style.contains("soft") || style.contains("natural") ? 0.4 : 0.8)
            case .stutter:
                let n = (a["note"] as? String) ?? "16th"
                fx.note = ["32nd", "16th", "8th"].contains(n) ? n : "16th"
            case .swell:
                fx.size = num(a["size"]).map { min(1, max(0, $0)) } ?? 0.6
                fx.amount = num(a["amount_db"]) ?? -6
            case .pan:
                let side = (a["side"] as? String)?.lowercased()
                fx.position = num(a["position"]).map { min(1, max(-1, $0)) } ?? (side == "right" ? 0.7 : side == "center" ? 0 : -0.7)
                fx.autoPan = (a["auto"] as? Bool) ?? (side == "sweep" || side == "auto")
                if fx.autoPan == true { fx.note = (a["note"] as? String) == "quarter" ? "quarter" : "half" }
            case .tone:
                fx.bass = num(a["bass_db"]).map { min(12, max(-12, $0)) } ?? 0
                fx.treble = num(a["treble_db"]).map { min(12, max(-12, $0)) } ?? 0
            case .beatPump:
                fx.amount = num(a["depth_db"]).map { min(-2, max(-18, $0)) } ?? -8
            case .volume:
                fx.amount = num(a["gain_db"]) ?? num(a["amount_db"]) ?? 3
                fx.part = (a["part"] as? String) == "beat" ? "beat" : "all"
            default: break
            }
            if kind == .aiBackup {
                let mins = fx.ranges.map { max(1, Int((Double(Set($0.map { Int($0[0] / 8) }).count) * 1.2).rounded())) } ?? 1
                return .init(text: "Have the AI sing backing vocals on \(rdesc)\(times) (about \(mins) min)") { generateHarmonies(fx) }
            }
            return .init(text: "Add \(kind.title.lowercased())\(washed) on \(rdesc)\(times)") { stack.vocalFX.append(fx); autoMix(focus: s) }
        case "apply_preset":
            guard let name = a["preset"] as? String, let p = PresetStore.find(name),
                  let (s, t, rdesc) = rangeTimes(a["range"]) else { return nil }
            let w = wordSpots(a["range"])
            let layers = p.apply(start: s, end: t, ranges: w?.spots, target: w?.label, bpm: planBPM ?? 90)
            let times = w.map { " (\($0.spots.count)×)" } ?? ""
            return .init(text: "Use the “\(p.name)” preset on \(rdesc)\(times): \(layers.map { $0.title.lowercased() }.joined(separator: " + "))") {
                stack.vocalFX += layers
                autoMix(focus: s)
            }
        case "stretch_word":
            guard let word = a["word"] as? String, let timing else { return nil }
            let secs = (a["seconds"] as? Double) ?? (a["seconds"] as? Int).map(Double.init) ?? 0.2
            let line = a["line"] as? Int
            guard let i = timing.words.indices.first(where: { norm(timing.words[$0].word) == norm(word) && (line == nil || timing.words[$0].line == line! - 1) })
                    ?? timing.words.indices.first(where: { norm(timing.words[$0].word) == norm(word) }) else { return nil }
            return .init(text: "Make “\(timing.words[i].word)” (L\(timing.words[i].line + 1)) \(String(format: "%.2f", abs(secs))) s \(secs >= 0 ? "longer" : "shorter")") {
                // measured when you press Do it, not when the plan was made (you may have nudged the word since)
                guard let live = self.edits, live.spans.indices.contains(i) else { return }
                resize(i, edge: .end, to: live.spans[i].end + secs)
                autoMix(focus: self.edits?.spans[i].start)
            }
        case "adjust_layer":
            guard let name = a["layer"] as? String, let ref = findLayer(name) else { return nil }
            let dv = num(a["volume_change_db"]) ?? 0
            let mv = num(a["move_seconds"]) ?? 0
            var parts: [String] = []
            if dv != 0 { parts.append(String(format: "%@ %.0f dB", dv > 0 ? "up" : "down", abs(dv))) }
            if mv != 0 { parts.append(String(format: "%.1f s %@", abs(mv), mv > 0 ? "later" : "earlier")) }
            switch ref {
            case .sound(let id):
                guard let l = stack.sounds.first(where: { $0.id == id }) else { return nil }
                let newPitch = pitch(for: l, a)
                if let p = newPitch { parts.append(String(format: "to %.0f Hz", p)) }
                return .init(text: "Change \(l.title) at \(time(l.at)): \(parts.joined(separator: ", "))") {
                    if let k = stack.sounds.firstIndex(where: { $0.id == id }) {
                        stack.sounds[k].gain = min(12, max(-30, stack.sounds[k].gain + dv))
                        stack.sounds[k].at = max(0, stack.sounds[k].at + mv)
                        if let p = newPitch { stack.sounds[k].pitch = p }
                        autoMix(focus: stack.sounds[k].at)
                    }
                }
            case .fx(let id):
                guard let f = stack.vocalFX.first(where: { $0.id == id }) else { return nil }
                // effect settings: echo timing / delay / wash / repeats, reverb size, a new level
                let note = (a["note"] as? String) ?? (a["echo_timing"] as? String)
                let validNote = note.flatMap { ["16th", "8th-triplet", "8th", "dotted-8th", "quarter"].contains($0) ? $0 : nil }
                let delay = num(a["delay_ms"]), wash = num(a["wash"]), reps = num(a["repeats"]) ?? num(a["feedback"])
                let size = num(a["size"]), level = num(a["amount_db"])
                if let validNote { parts.append("repeat every \(validNote.replacingOccurrences(of: "-", with: " "))") }
                if let delay { parts.append(String(format: "delay %.0f ms", delay)) }
                if let wash { parts.append(String(format: "wash %.0f%%", wash * 100)) }
                if let reps { parts.append(String(format: "repeats %.0f%%", reps * 100)) }
                if let size { parts.append(String(format: "room %.0f%%", size * 100)) }
                if let level { parts.append(String(format: "level %.0f dB", level)) }
                guard !parts.isEmpty else { return nil }
                return .init(text: "Change \(f.title)\(f.target.map { " on \($0)" } ?? ""): \(parts.joined(separator: ", "))") {
                    if let k = stack.vocalFX.firstIndex(where: { $0.id == id }) {
                        if let level { stack.vocalFX[k].amount = level } else if dv != 0 {
                            stack.vocalFX[k].amount = min(f.kind == .vocalGain ? 12 : 0, max(-60, stack.vocalFX[k].amount + dv))
                        }
                        if mv != 0 { stack.vocalFX[k].start += mv; stack.vocalFX[k].end += mv }
                        if let validNote { stack.vocalFX[k].note = validNote; stack.vocalFX[k].delayMs = nil }
                        if let delay { stack.vocalFX[k].delayMs = min(1500, max(20, delay)) }
                        if let wash { stack.vocalFX[k].wash = wash > 0.02 ? min(1, wash) : nil }
                        if let reps { stack.vocalFX[k].feedback = min(0.85, max(0.05, reps)) }
                        if let size { stack.vocalFX[k].size = min(1, max(0, size)) }
                        autoMix(focus: stack.vocalFX[k].start)
                    }
                }
            case .word: return nil
            }
        case "duplicate_layer":
            guard let name = a["layer"] as? String, case .sound(let id)? = findLayer(name),
                  let src = stack.sounds.first(where: { $0.id == id }) else { return nil }
            var copy = src
            copy.id = UUID()
            copy.enabled = true
            if let p = pitch(for: src, a) { copy.pitch = p }
            copy.gain = min(12, max(-30, src.gain + (num(a["volume_change_db"]) ?? 0)))
            copy.at = max(0, src.at + (num(a["move_seconds"]) ?? 0))
            var diff: [String] = []
            if copy.pitch != src.pitch { diff.append(String(format: "at %.0f Hz", copy.pitch)) }
            if copy.gain != src.gain { diff.append(String(format: "%+.0f dB", copy.gain - src.gain)) }
            if copy.at != src.at { diff.append("moved to \(time(copy.at))") }
            return .init(text: "Duplicate \(src.title) at \(time(src.at))\(diff.isEmpty ? "" : ", " + diff.joined(separator: ", "))") {
                stack.sounds.append(copy)
                autoMix(focus: copy.at)
            }
        case "hide_layer", "show_layer", "remove_layer":
            guard let name = a["layer"] as? String, let ref = findLayer(name), let type = a["type"] as? String else { return nil }
            let verb = type == "hide_layer" ? "Hide" : type == "show_layer" ? "Show" : "Remove"
            switch ref {
            case .sound(let id):
                guard let l = stack.sounds.first(where: { $0.id == id }) else { return nil }
                return .init(text: "\(verb) \(l.title)") {
                    if type == "remove_layer" { stack.sounds.removeAll { $0.id == id } }
                    else if let k = stack.sounds.firstIndex(where: { $0.id == id }) { stack.sounds[k].enabled = type == "show_layer" }
                    autoMix(focus: l.at)
                }
            case .fx(let id):
                guard let f = stack.vocalFX.first(where: { $0.id == id }) else { return nil }
                return .init(text: "\(verb) \(f.title) (\(time(f.start)))") {
                    if type == "remove_layer" { stack.vocalFX.removeAll { $0.id == id } }
                    else if let k = stack.vocalFX.firstIndex(where: { $0.id == id }) { stack.vocalFX[k].enabled = type == "show_layer" }
                    autoMix(focus: f.start)
                }
            case .word(let g):
                return .init(text: "\(verb) the word edit") {
                    if type == "remove_layer" { deleteWordLayer(g) }
                    else {
                        let visible = stack.words.contains { ($0.group ?? $0.i) == g }
                        if visible != (type == "show_layer") { toggleWordLayer(g) }
                    }
                    autoMix(focus: edits?.spans[g].start)
                }
            }
        case "hear_mix":
            return .init(text: "Play the mix") { Task { await hearMix() } }
        case "bake":
            let q = (a["quality"] as? String) == "fast" ? "fast" : "best"
            return .init(text: q == "best" ? "Bake it with the AI (best quality)" : "Bake it with the AI (fast)") {
                Task { await save(bake: true, quality: q) }
            }
        default:
            return nil
        }
    }

    func num(_ v: Any?) -> Double? { (v as? Double) ?? (v as? Int).map(Double.init) }

    /// New tone for a layer from "pitch_hz" or "pitch_change_semitones" (nil = unchanged).
    func pitch(for l: SoundLayer, _ a: [String: Any]) -> Double? {
        if let hz = num(a["pitch_hz"]), hz > 0 {
            let r = SoundEditorView.Kind(rawValue: l.kind)?.pitchRange ?? 20...20000
            return min(max(hz, min(r.lowerBound, 20)), r.upperBound)
        }
        if let st = num(a["pitch_change_semitones"]), st != 0 { return l.pitch * pow(2, st / 12) }
        return nil
    }

    /// Chat asked for AI harmonies: generate them, then add the layer and play it.
    func generateHarmonies(_ fxIn: VocalFXLayer) {
        guard let take else { return }
        var fx = fxIn
        let out = take.deletingPathExtension().appendingPathExtension("harmony-\(fx.id.uuidString.prefix(8)).wav")
        let lyrics = FileManager.default.temporaryDirectory.appendingPathComponent("LyricStudio-harm-\(UUID().uuidString).txt")
        try? linesSung(fx.start, fx.end).write(to: lyrics, atomically: true, encoding: .utf8)
        var args = ["harmonize", take.path, "--start", "\(fx.start)", "--end", "\(fx.end)", "--lyrics", lyrics.path,
                    "--style", song.file.renderStyle, "--out", out.path]
        if let ranges = fx.ranges, let d = try? JSONSerialization.data(withJSONObject: ranges), let js = String(data: d, encoding: .utf8) {
            args += ["--words", js, "--timing", WordTiming.url(for: take).path]
        }
        if let plan = planURL { args += ["--plan", plan.path] }
        let j = RenderJob(mode: .final)
        job = j
        busy = "bake"   // shows the job's progress bar under the mix controls
        chat.messages.append(.init(fromUser: false, text: "Writing harmonies… I'll add them when they're ready."))
        j.run(args: args) { j in
            busy = nil
            guard j.error == nil else {
                chat.messages.append(.init(fromUser: false, text: "The harmonies failed: \(j.error ?? "")"))
                return
            }
            fx.stemPath = out.path
            fx.stemStart = fx.start
            fx.stemEnd = fx.end
            fx.stemRanges = fx.ranges
            guard self.take == take else {
                // you moved to another take while it ran: the harmonies belong to the one they were made for
                var other = LayerStack.load(for: take)
                other.vocalFX.append(fx)
                other.save(for: take)
                chat.messages.append(.init(fromUser: false, text: "Harmonies added to “\(take.deletingPathExtension().lastPathComponent)”."))
                return
            }
            stack.vocalFX.append(fx)
            chat.messages.append(.init(fromUser: false, text: "Harmonies added. Playing them now."))
            autoMix(focus: fx.start)
        }
    }

    /// The lyric lines sung between two times (for AI harmonies).
    func linesSung(_ a: Double, _ b: Double) -> String {
        guard let timing, let edits else { return "" }
        var seen: [Int] = []
        for (i, w) in timing.words.enumerated() where edits.spans[i].end > a && edits.spans[i].start < b && !seen.contains(w.line) {
            seen.append(w.line)
        }
        return seen.map { timing.lines[$0] }.joined(separator: "\n")
    }

    /// Start/end of the lyric line sung around time `t` (or the next line in a pause).
    func lineRange(at t: Double) -> ClosedRange<Double>? {
        guard let timing, let edits, !edits.spans.isEmpty else { return nil }
        let i = edits.spans.firstIndex { $0.end >= t } ?? edits.spans.count - 1
        let line = timing.words[i].line
        let idx = timing.words.indices.filter { timing.words[$0].line == line && !timing.words[$0].isSkipped }
        guard let a = idx.first, let b = idx.last else { return nil }
        return max(0, edits.spans[a].start - 0.15)...min(timing.duration, edits.spans[b].end + 0.15)
    }

    // MARK: Chat changes: name them, explain them, undo them

    enum ChatIntent { case undo, explain }

    static func localIntent(_ text: String) -> ChatIntent? {
        let q = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let undo = ["undo", "undo that", "undo it", "undo this", "undo the last change", "undo last change", "take that back",
                    "take it back", "revert that", "revert it", "go back", "put it back", "never mind", "nevermind"]
        if undo.contains(q) { return .undo }
        let explain = ["what did you do", "what did you change", "what changed", "what have you done", "what did you just do",
                       "what did you add", "what was that"]
        if explain.contains(where: { q.hasPrefix($0) }) { return .explain }
        return nil
    }

    /// Carry out the confirmed steps as one chat change, and say which layers it made.
    func applyChat(_ steps: [ChatModel.Step]) {
        let before = stack
        steps.forEach { $0.apply() }
        // word edits reach the layer stack one update later: sync now so this change is recorded (and "undo" can find it)
        if let e = edits, loadedTake == take { stack.words = e.layerChanges(groupOf: groupOf) }
        let after = stack
        let made = describeChange(before: before, after: after)
        if before != after {
            chat.changes.append(.init(request: chat.request, before: before, after: after, made: made))
            if chat.changes.count > 30 { chat.changes.removeFirst() }
        }
        let rest = steps.map(\.text).filter { $0.hasPrefix("Have the AI") || $0.hasPrefix("Bake") || $0.hasPrefix("Play") }
        var answer = made.isEmpty ? "" : "Done: " + made.joined(separator: "; ") + "."
        if !made.isEmpty { answer += " They're in Layers, marked with ✨. Say “undo” to take this back." }
        if !rest.isEmpty { answer += (answer.isEmpty ? "" : " ") + "Also started: " + rest.joined(separator: "; ").lowercased() + "." }
        if !answer.isEmpty { chat.messages.append(.init(fromUser: false, text: answer)) }
    }

    /// In words, what changed between two layer stacks: “added Bass drop at 0:42”, “hid Reverb”.
    func describeChange(before: LayerStack, after: LayerStack) -> [String] {
        var out: [String] = []
        func soundName(_ l: SoundLayer) -> String { "“\(l.title)” at \(time(l.kind == "riser" ? max(0, l.at - l.length) : l.at))" }
        func fxName(_ f: VocalFXLayer) -> String { "“\(f.title)” \(f.target.map { "on \($0)" } ?? "at \(time(f.start))")" }
        for l in after.sounds {
            guard let o = before.sounds.first(where: { $0.id == l.id }) else { out.append("added \(soundName(l))"); continue }
            if o == l { continue }
            out.append(o.enabled != l.enabled ? "\(l.enabled ? "showed" : "hid") \(soundName(l))" : "changed \(soundName(l))")
        }
        for l in before.sounds where !after.sounds.contains(where: { $0.id == l.id }) { out.append("removed \(soundName(l))") }
        for f in after.vocalFX {
            guard let o = before.vocalFX.first(where: { $0.id == f.id }) else { out.append("added \(fxName(f))"); continue }
            if o == f { continue }
            out.append(o.enabled != f.enabled ? "\(f.enabled ? "showed" : "hid") \(fxName(f))" : "changed \(fxName(f))")
        }
        for f in before.vocalFX where !after.vocalFX.contains(where: { $0.id == f.id }) { out.append("removed \(fxName(f))") }
        if before.words != after.words || before.hiddenWords != after.hiddenWords {
            let changed = Set(after.words.map(\.i)).symmetricDifference(Set(before.words.map(\.i)))
                .union(after.words.filter { w in !before.words.contains(w) }.map(\.i))
            let names = changed.sorted().prefix(3).compactMap { i in timing.map { "“\($0.words[min(i, $0.words.count - 1)].word)”" } }
            out.append("changed the timing of " + (names.isEmpty ? "some words" : names.joined(separator: ", "))
                       + (changed.count > 3 ? " and \(changed.count - 3) more" : ""))
        }
        return out
    }

    /// Take back the last chat change that's still in effect. If you changed things by hand since,
    /// only what the chat did is put back (layers you touched yourself stay as they are).
    func undoChat() {
        guard let k = chat.changes.lastIndex(where: { !$0.undone }) else {
            chat.messages.append(.init(fromUser: false, text: "There's no chat change to undo. (⌘Z undoes any change.)"))
            return
        }
        let c = chat.changes[k]
        var st = stack
        if st == c.after {
            st = c.before
        } else {
            st.sounds = Self.putBack(st.sounds, before: c.before.sounds, after: c.after.sounds)
            st.vocalFX = Self.putBack(st.vocalFX, before: c.before.vocalFX, after: c.after.vocalFX)
            if st.words == c.after.words && st.hiddenWords == c.after.hiddenWords {
                st.words = c.before.words
                st.hiddenWords = c.before.hiddenWords
            }
        }
        future.append(stack)   // like ⌘Z: ⇧⌘Z brings it back
        restore(st)
        chat.changes[k].undone = true
        let what = c.made.isEmpty ? "" : ": " + c.made.joined(separator: "; ")
        chat.messages.append(.init(fromUser: false, text: "Undid “\(c.request)”\(what). ⌘⇧Z brings it back."))
        autoMix(focus: nil)
    }

    /// `now` with every layer the change touched put back the way it was before (added ones removed).
    static func putBack<T: Identifiable & Equatable>(_ now: [T], before: [T], after: [T]) -> [T] where T.ID == UUID {
        var out = now
        let touched = Set(after.map(\.id)).union(before.map(\.id))
        for id in touched {
            let b = before.first { $0.id == id }
            let a = after.first { $0.id == id }
            if a == b { continue }
            if let b {
                if let i = out.firstIndex(where: { $0.id == id }) { out[i] = b } else { out.append(b) }
            } else {
                out.removeAll { $0.id == id }
            }
        }
        return out
    }

    /// "What did you do?": the last few chat changes in plain words.
    func explainChat() {
        let recent = chat.changes.suffix(3)
        guard !recent.isEmpty else {
            chat.messages.append(.init(fromUser: false, text: "I haven't changed anything on this take yet."))
            return
        }
        let lines = recent.map { c in
            "You asked “\(c.request)”: I " + (c.made.isEmpty ? "started it (it isn't a layer)" : c.made.joined(separator: "; "))
                + (c.undone ? " (undone since)" : "") + "."
        }
        chat.messages.append(.init(fromUser: false, text: lines.joined(separator: "\n")
                                   + "\nLayers the chat added are marked ✨ in Layers. Say “undo” to take back the last one."))
    }
}
