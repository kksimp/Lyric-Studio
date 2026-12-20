import SwiftUI

/// The word timeline: words over the vocal waveform, sound and effect bands, the playhead, and
/// the scrolling that follows it.
extension EditView {
    // MARK: Timeline

    /// Word times for what's playing: edited times while hearing the mix with word edits on.
    var activeSpans: [WordEdits.Span] {
        guard let edits else { return [] }
        return preview?.url == player.url && player.url != nil && stack.wordsEnabled ? edits.spans : edits.original
    }

    var currentWord: Int? {
        guard timing != nil, player.url != nil else { return nil }
        let t = player.heardTime
        let spans = activeSpans
        var lo = 0, hi = spans.count - 1, found: Int?
        while lo <= hi {
            let mid = (lo + hi) / 2
            if spans[mid].start <= t { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        guard let i = found else { return nil }
        let next = i + 1 < spans.count ? spans[i + 1].start : .infinity
        return t < max(spans[i].end, min(next, spans[i].end + 0.25)) ? i : nil
    }

    /// Section bands, sound layers and effects along the timeline (split out of `timeline`
    /// so the compiler can type-check it quickly).
    @ViewBuilder func timelineMarks(_ bands: [EditLayout.Band]) -> some View {
        // the song's sections as coloured bands along the ruler
        ForEach(Array(bands.enumerated()), id: \.offset) { _, b in
            let c = Theme.sectionColor(b.name)
            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(c.opacity(0.28))
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(c.opacity(0.6), lineWidth: 0.5))
                .overlay(Text(b.label).font(.caption2.weight(.bold)).foregroundStyle(c).lineLimit(1)
                    .padding(.horizontal, 5), alignment: .leading)
                .frame(width: max(6, (b.end - b.start) * pps), height: 15)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .offset(x: b.start * pps, y: 18)
                .allowsHitTesting(false)
        }
        // sound layers as tinted bands under the words
        ForEach(stack.sounds.filter(\.enabled)) { l in
            let start = l.kind == "riser" ? max(0, l.at - l.length) : l.at
            let len = l.rhythm == "one" ? l.length : Double(l.bars * 4) * 60 / max(l.bpm, 1)
            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.purple.opacity(0.35))
                .frame(width: max(4, len * pps), height: 10)
                .overlay(Text(l.title).font(.system(size: 8)).lineLimit(1).padding(.horizontal, 3), alignment: .leading)
                .offset(x: start * pps, y: 152)
                .help("\(l.title): click to tune")
                .onTapGesture { editingLayer = l }
        }
        ForEach(stack.vocalFX.filter(\.enabled)) { f in
            ForEach(Array(f.spans.enumerated()), id: \.offset) { _, r in
                RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.teal.opacity(0.35))
                    .frame(width: max(6, (r.upperBound - r.lowerBound) * pps), height: 10)
                    .overlay(Text(f.title).font(.system(size: 8)).lineLimit(1).padding(.horizontal, 3), alignment: .leading)
                    .offset(x: r.lowerBound * pps, y: 162)
                    .help("\(f.title): click to tune")
                    .onTapGesture { editingFX = f }
            }
        }
    }

    @ViewBuilder var timelinePlayhead: some View {
        if player.url != nil {
            let x = player.heardTime * pps
            Rectangle().fill(Theme.accent).frame(width: 2, height: 150)
                .offset(x: x - 1, y: 16)
                .allowsHitTesting(false)
            PlayheadCap().fill(Theme.accent).frame(width: 10, height: 7)
                .offset(x: x - 5, y: 12)
                .allowsHitTesting(false)
        }
    }

    func timeline(_ timing: WordTiming, _ edits: WordEdits) -> some View {
        let width = max(1, timing.duration * pps)
        let bands = EditLayout.bands(EditLayout.groups(lyrics: song.file.lyrics, fallbackLines: timing.lines,
                                                       wordLines: timing.words.map(\.line)), spans: edits.spans)
        return ScrollView(.horizontal, showsIndicators: true) {
            ZStack(alignment: .topLeading) {
                TimeRuler(duration: timing.duration, pps: pps).frame(width: width, height: 16)
                timelineMarks(bands)
                Waveform(peaks: peaks, step: peakStep, pps: pps)
                    .frame(width: width, height: 70).offset(y: 40)
                    .allowsHitTesting(false)
                // click or drag along the ruler/waveform to scrub (the view holds still under you)
                Color.clear.frame(width: width, height: 112).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            guard player.url != nil else { return }
                            timelineDragging = true
                            player.isScrubbing = true
                            player.currentTime = min(max(0, g.location.x / pps), player.duration)
                        }
                        .onEnded { g in
                            player.isScrubbing = false
                            player.seek(to: min(max(0, g.location.x / pps), player.duration))
                            timelineDragging = false
                        })
                ForEach(Array(lineStarts(timing, edits).enumerated()), id: \.offset) { _, item in
                    Text("L\(item.line + 1)").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                        .offset(x: item.x + 2, y: 35)
                        .allowsHitTesting(false)
                }
                ForEach(edits.spans.indices, id: \.self) { i in
                    WordBlock(word: timing.words[i].displayText,
                              span: edits.spans[i],
                              pps: pps,
                              isCurrent: currentWord == i,
                              isSelected: selected == i,
                              isChanged: edits.spans[i] != edits.original[i],
                              isGuess: !timing.words[i].matched,
                              isAdlib: timing.words[i].isAdlib,
                              isExtra: timing.words[i].isExtra,
                              isSkipped: !timing.words[i].isShown,
                              isHeardDifferent: timing.words[i].differs,
                              heard: timing.words[i].heard,
                              onTap: { select(i) },
                              onResize: { edge, t in resize(i, edge: edge, to: t) })
                        .equatable()
                }
                timelinePlayhead
            }
            .frame(width: width, height: 178, alignment: .topLeading)
        }
        .scrollPosition($scrollPos)
        .frame(height: 194)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
        // Scrolling the timeline yourself moves the playhead to the middle of the view (and the
        // scrubber below follows); the app's own follow-the-playhead scrolling doesn't.
        .onScrollGeometryChange(for: CGRect.self) { g in CGRect(origin: g.contentOffset, size: g.containerSize) } action: { _, r in
            viewWidth = r.width
            guard userScrolling, player.url != nil else { return }
            player.isScrubbing = true
            player.currentTime = min(max(0, (r.minX + r.width / 2) / pps), player.duration)
        }
        .onScrollPhaseChange { _, phase in
            userScrolling = phase == .interacting || phase == .tracking || phase == .decelerating
            if phase == .idle && player.isScrubbing && !timelineDragging {
                player.isScrubbing = false
                player.seek(to: player.currentTime)
            }
        }
        // Glide with the playhead every frame (playing, or dragging the scrubber below) instead of
        // jumping a second at a time. Holds still while you drag on or scroll the timeline itself.
        .onChange(of: player.heardTime) { _, t in
            guard !userScrolling, !timelineDragging else { return }
            follow(t, width: width)
        }
        .onChange(of: pps) { _, _ in follow(player.heardTime, width: width) }
        .onAppear { follow(player.heardTime, width: width) }
        .onChange(of: selected) { _, i in
            if let i, edits.spans.indices.contains(i) { withAnimation(.easeOut(duration: 0.25)) { follow(edits.spans[i].start, width: width) } }
        }
    }

    /// Keep time `t` in the middle of the timeline view.
    func follow(_ t: Double, width: Double) {
        let w = viewWidth > 0 ? viewWidth : 900
        let x = min(max(0, t * pps - w / 2), max(0, width - w))
        scrollPos.scrollTo(x: x)
    }

    func lineStarts(_ t: WordTiming, _ e: WordEdits) -> [(line: Int, x: Double)] {
        var out: [(Int, Double)] = []
        var last = -1
        for (i, w) in t.words.enumerated() where w.line != last {
            out.append((w.line, e.spans[i].start * pps))
            last = w.line
        }
        return out
    }
}
