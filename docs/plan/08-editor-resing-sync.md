# A better editor, clean re-singing and exact word timing: plan v1

_Written 2026-12-18 for Kaleb's ask: re-singing a line messes with the song, the edit screen should be spaced-out lyric lines with the tracks drawn under each one, anything should be editable after the song is made, lyrics must be synced exactly, and "have we truly hit our mark?". Plan only, nothing built. Based on the code on branch `claude/project-thread-d7mfvg` as of this afternoon._

Mockup: [open the editor mockup](https://claude.ai/artifact/3VCEbHscrq8qTBvcJUyqCa) (picture copy: [08-editor-mockup.png](08-editor-mockup.png)).

## The short version

1. **Re-singing disturbs the song because the app re-makes everything in that spot, not only the voice.** Today a fix re-renders the whole mix (beat and vocal together) for about 6 seconds on each side, without even telling the model which words belong there, and then crossfades the new piece into the old one. The fix: only ever replace the vocal on that line, and leave the beat exactly as it was.
2. **One foundation makes all four asks possible: split every finished song into its tracks once** (vocal, drums, bass, music) and build the song back up from those tracks. Then a line's vocal can be swapped without touching the beat, the tracks can be drawn under every line, and far more things become editable.
3. **The editor becomes a page of lyric lines**, each with its own little set of tracks underneath: words, melody, drums, and more when you open a line. No sideways scrolling.
4. **Exact timing can't come from a model alone.** The best timing models in the world are typically off by a few hundredths of a second per word, and the best ones aren't licensed for songs that are sold. Exact timing comes from a better model, plus snapping each word to where its sound really starts, plus the app showing you the few words it isn't sure about, plus your fixes being locked forever.
5. **Have we hit the mark? Partly.** Making a song from lyrics works. "Edit anything after the song is made" has not been hit yet. Details at the end.

## 1. Why re-singing messes with the song today

What the code does when a spot is re-blended or re-sung:

| What happens now | Why it hurts |
|---|---|
| The whole mix in that spot is re-made: vocal, drums, bass and music together | The beat under the line changes, even though you only wanted the voice fixed |
| The window is the spot plus 6 seconds on each side | Neighbouring lines get re-made too |
| The model isn't given the lyrics for that spot | It can change or mumble words, which is why the app then has to "relearn" them |
| One try, always the same seed, no checking | If it comes out worse, that's what you get |
| The new piece is crossfaded into the old over ¾ of a second | Two slightly different versions of the beat overlap at the joins, which you can hear |

### The new way: change the vocal only

1. **Split once.** After a Final render, the song is split into vocal, drums, bass and music. The app already does this split for word timing; it just throws most of it away. The app will keep the tracks and treat them as the song. (The tracks are built so they add back up to the exact original.)
2. **Re-sing only the line.** For a re-sing, the app asks the model for that line again, with the line's words, tempo and key given to it, and with the song around it as context so the voice and feel match.
3. **Take only the voice from the result.** Whatever the model made under the new vocal is thrown away. Only the new vocal is kept, and it goes onto the untouched original beat.
4. **Join in the gaps.** The new vocal is joined to the old in the short silences between lines, not across a fixed stretch of time. Because the beat never changed, there is no beat seam to hear at all.
5. **Match it.** The new vocal is matched in loudness and tone to the lines either side. If you use your own voice, the new line goes through the same voice conversion as the rest.
6. **Several tries, scored.** Two or three versions are made and scored automatically: are all the words right, do they fit the line's slot, do they land on the beat. The best goes in.
7. **Takes per line.** Every version is kept as a take of that line. You can flip between them and go back to the original at any time. Nothing is destroyed.
8. **Timing stays put.** Only that line's word timing is re-measured. Every other line keeps the timing it had.

There are two ways to do step 2 with the engine we have, and they need a listening test to pick between:

- **Repaint, then keep the voice.** Uses the same model that made the song, so the voice should match best. Needs one extra split of the new piece.
- **Generate a vocal track directly.** The engine has a mode that makes one track over existing music, which is how the AI backing vocals already work. Simpler, but uses the other model, so the voice may differ a little.

Honest limit: splitting a song into tracks isn't perfectly clean. A trace of the old vocal can stay in the music track. In most spots it's masked by the new vocal, but the test should listen for it.

## 2. The inline editor

See the mockup. The design, in words:

**A page of lines, not a strip.** The song reads top to bottom like the lyric sheet, grouped by section (Verse 1, Chorus). Each line is its own card that fits the width of the window. Each card is stretched so its bars fill the width, so a fast line and a slow line are both easy to read. You scroll down through the song, never sideways.

**Tracks under every line.** Closed, a line shows three slim rows:

- **Words**: each word as a block sitting on the beat grid, as long as it's sung. A word the app isn't sure about is yellow.
- **Melody**: a bar per word showing how high or low it's sung, like the bottom half of your reference picture.
- **Drums**: kick, snare and hi-hat hits as dots, so you can see what the words land on.

Click a line to open it and it also shows **Bass**, **Music** and **Effects** rows, plus buttons for that line. A "Tracks" switch at the top chooses which rows show everywhere, so it can be as simple or as detailed as you like.

**Everything is edited where it is.**

| You want to | You do |
|---|---|
| Move or stretch a word | Drag the word block. It snaps to the beat unless you hold a key. |
| Change what a word says | Click the word, "Change this word", type. Only that line is re-sung. |
| Fix a badly sung word or line | "Sing again" on the line, or "Sing this word again". Pick the take you like. |
| Change the tune of a word | Drag its melody bar up or down. |
| Make a word louder, add echo, stutter it | Click the word, use the panel on the right, or type it in the chat bar. |
| Add a drum hit or bass drop | Click in the Drums or Bass row where you want it. |
| Drop the beat out, add a build | Drag across the Effects row. |
| Change the beat under a section | "Change the beat here": the music is re-made for that part while the vocal is kept. |
| Hear one thing alone | "Hear just this line", or click a row's name to hear only that track. |
| Add, remove or move a whole line or section | Edit the lyric sheet; only the changed part is re-made. (Later phase.) |

**The chat bar stays** at the bottom and can do all of the above. Clicking a word or line tells the chat what "this" means.

**The right-hand panel** shows whatever is selected: a word (start, length, note, volume, effects, timing status) or a line (its takes and their scores).

**Karaoke playback**: the playing word lights up and the page follows along.

**What stays from today**: layers, undo, effects, the drum kit and the chat all carry over. This is a new face on the same tools plus the track foundation, not a rewrite of the engine.

## 3. Exact word timing

### What "exact" can honestly mean
The app can aim for every word start being within about two hundredths of a second of where the sound really begins. That's finer than one frame of video and finer than the ear can tell for a lit-up word. Today the app is around a few hundredths off on clean words and worse on rap, held notes, ad-libs and words the model sang differently.

### Why it's off today
- The timing model was trained on people reading books aloud, not on rap or singing.
- Ad-libs and words the AI added don't get the fine pass at all; they keep a rough first guess.
- Nothing checks the result or tells you which words are shaky.
- **Possibly the biggest one:** the highlight follows the app's clock, not what you hear. Bluetooth headphones play sound noticeably late, often by a tenth to two tenths of a second. If you listen on AirPods, the words light up early even when the timing data is right. I found nothing in the app that corrects for this.

### The plan
1. **Fix the playback delay first.** Ask the Mac how late the current output plays and shift the highlight by that much. Add a one-time "tap along" check for Bluetooth. This may fix much of what feels off, and it's small.
2. **A stronger timing model.** Swap in the large version of the same family (free to use for sold songs, about 1.2 GB, or a smaller packed version). The best singing-specific timing models I found today are licensed for non-commercial use only, so they're out under your rules.
3. **Snap to the real sound.** After the model's pass, move each word start to the nearest place the voice actually starts a syllable, within a small limit. Rap consonants are sharp, so this is where the last bit of accuracy comes from.
4. **Time everything.** Ad-libs and added words get the same fine pass.
5. **Show doubt.** Each word gets a confidence score. Shaky words are yellow in the editor, and the top bar shows "61 of 62 confirmed".
6. **Fast fixing.** Click a yellow word to hear it on a loop, slowed down, and nudge it or tap the spacebar when it starts. A whole line can be tapped along in one go.
7. **Locks.** A word you've fixed is locked. No later re-measure or re-sing of another line may move it.
8. **Proof.** A "click test" button plays a tick at every word start over the vocal, so you can hear whether timing is right. The same measure gives each song a timing score, so we can show the improvement instead of claiming it.

TikTok lyric videos and the lyric files for release use the same timing, so they get better too.

## 4. Have we hit the mark?

Measured against the original plan (doc 02) and what you've asked for since:

| Goal | Verdict |
|---|---|
| Paste lyrics, get a full song with rapped verses and sung hooks | **Hit.** About one word in eight still comes out wrong, which best-of-several and clean re-singing are meant to close. |
| Runs on the 8 GB Mac, local, sellable | **Hit.** |
| Your own voice | **Built, not yet proven** on a finished song. |
| Word timeline with stretch and pauses | **Partly.** It exists, but as a sideways strip, timing isn't exact, and fixing a word re-makes the beat. |
| Line and bar addressing (L# and B#) | **Partly.** Line numbers are there. Bars are used behind the scenes but not shown. |
| Typed plain-English edits | **Hit** for effects, sounds and word length. It can't change a word, re-sing, change a melody or change the beat. |
| "Edit anything after the song is made" | **Not hit.** You can add things on top and stretch words. You can't yet cleanly change what was sung, how it was sung, or what plays underneath. |
| TikTok clips, Amuse export, taste index, sound profiles | **Built.** Unproven until a real release. |
| A finished, released song made in the app | **Not yet.** |

So: the "make a song" half has landed. The "shape it afterwards until it's right" half is the part that's lacking, and it's lacking for one root reason: the app treats a finished song as one block of sound. Everything in this plan follows from treating it as tracks instead.

## Phases

**Phase 1: Foundation and trust (small, no new look yet).** Keep the tracks after every Final. Fix the playback delay. Snap words to real syllable starts, time ad-libs, add confidence and locks, add the click test.

**Phase 2: Clean re-singing.** Vocal-only re-sing with the two methods tested side by side, several tries with scoring, takes per line. This replaces what "sing this line again" does underneath.

**Phase 3: The new editor.** Line cards with Words, Melody and Drums rows, the right-hand panel, drag to move and stretch, karaoke playback, chat aware of the selection. Then the open-line rows (Bass, Music, Effects) and adding sounds and effects in place.

**Phase 4: Edit anything.** Change a word's text, drag melody, re-make the beat under a section while keeping the vocal, add or remove lines.

**Phase 5: Stronger timing model**, if the timing score after Phase 1 still isn't good enough.

## Costs and risks

- **Disk.** Keeping four tracks per Final take is roughly 120 MB for a 3 minute song. With about 10 GB free, the app should keep tracks only for takes you're editing and clear the rest.
- **Time.** A clean re-sing with three tries is likely two to four minutes per line. Splitting a new Final adds a minute or two once.
- **Memory.** Nothing here adds a bigger model than what already runs. The stronger timing model needs checking against the 7 GB limit.
- **Unknowns until tested:** which re-sing method keeps the voice most consistent, how much old vocal bleeds through the split, and how close snapping gets to the timing target on rap.
- **Melody dragging** on a rapped word will sound odd; it's mainly for sung parts.

## Decided

- **Build both at once** (Kaleb, 2026-12-18): clean re-singing and timing (Phases 1 and 2) in one build, the new editor look (Phase 3) in another, side by side. The editor build should draw from the kept tracks and timing data as Phase 1 defines them, so the two meet cleanly.
- **Closed lines show Words, Melody and Drums** (Kaleb, 2026-12-18). Bass, Music and Effects appear when a line is opened.
- **Kaleb listens on both Bluetooth and wired or speakers** (2026-12-18), so the playback delay fix and the timing data fixes go in together, and the app re-checks the delay whenever the sound output changes.
- **The mockup is the look to build** (Kaleb, 2026-12-18: "that mockup looks MUCH better").

## Sources

- App code on branch `claude/project-thread-d7mfvg`: `engine/blend.py`, `engine/compose.py`, `engine/align.py`, `engine/fa.py`, `engine/wordedit.py`, `app/Sources/LyricStudio/EditView+Timeline.swift`, `BeatView.swift` (player clock)
- [acestep.cpp documentation](https://github.com/ServeurpersoCom/acestep.cpp/blob/main/docs/ARCHITECTURE.md): repaint, single-track generation, what each mode keeps
- Timing models checked today: [HyperSync](https://huggingface.co/HyperAGI/HyperSync-420M) and [SingAlign](https://huggingface.co/pymaster/SingAlign) (both non-commercial weights, ruled out; HyperSync reports a typical word error of 44 thousandths of a second, which shows what the state of the art is), [wav2vec2 large, packed](https://huggingface.co/shinjibass/singscope-align) (Apache-2.0, usable)
