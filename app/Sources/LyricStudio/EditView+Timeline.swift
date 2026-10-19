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
        let t = player.currentTime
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

    func timeline(_ timing: WordTiming, _ edits: WordEdits) -> some View {
        let width = max(1, timing.duration * pps)
        return ScrollView(.horizontal, showsIndicators: true) {
            ZStack(alignment: .topLeading) {
                TimeRuler(duration: timing.duration, pps: pps).frame(width: width, height: 16)
                // sound layers as tinted bands under the words
                ForEach(stack.sounds.filter(\.enabled)) { l in
                    let start = l.kind == "riser" ? max(0, l.at - l.length) : l.at
                    let len = l.rhythm == "one" ? l.length : Double(l.bars * 4) * 60 / max(l.bpm, 1)
                    RoundedRectangle(cornerRadius: 3).fill(Color.purple.opacity(0.35))
                        .frame(width: max(4, len * pps), height: 10)
                        .overlay(Text(l.title).font(.system(size: 8)).lineLimit(1).padding(.horizontal, 3), alignment: .leading)
                        .offset(x: start * pps, y: 152)
                        .help("\(l.title): click to tune")
                        .onTapGesture { editingLayer = l }
                }
                ForEach(stack.vocalFX.filter(\.enabled)) { f in
                    ForEach(Array(f.spans.enumerated()), id: \.offset) { _, r in
                        RoundedRectangle(cornerRadius: 3).fill(Color.teal.opacity(0.35))
                            .frame(width: max(6, (r.upperBound - r.lowerBound) * pps), height: 10)
                            .overlay(Text(f.title).font(.system(size: 8)).lineLimit(1).padding(.horizontal, 3), alignment: .leading)
                            .offset(x: r.lowerBound * pps, y: 162)
                            .help("\(f.title): click to tune")
                            .onTapGesture { editingFX = f }
                    }
                }
                Waveform(peaks: peaks, step: peakStep, pps: pps)
                    .frame(width: width, height: 70).offset(y: 40)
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
                    Text("L\(item.line + 1)").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        .offset(x: item.x, y: 20)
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
                              onTap: { select(i) },
                              onResize: { edge, t in resize(i, edge: edge, to: t) })
                }
                if player.url != nil {
                    Rectangle().fill(Color.accentColor).frame(width: 2, height: 150)
                        .offset(x: player.currentTime * pps, y: 16)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: width, height: 178, alignment: .topLeading)
        }
        .scrollPosition($scrollPos)
        .frame(height: 194)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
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
        .onChange(of: player.currentTime) { _, t in
            guard !userScrolling, !timelineDragging else { return }
            follow(t, width: width)
        }
        .onChange(of: pps) { _, _ in follow(player.currentTime, width: width) }
        .onAppear { follow(player.currentTime, width: width) }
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
