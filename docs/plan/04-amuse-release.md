# Releasing on Amuse: what the app's "release package" must contain

_Research pass 2026-10-17. Sources are Amuse's own help center where possible (linked below); points that only third-party blogs make are marked **(unconfirmed)**. Amuse changes its rules, so the app should show a "check before you upload" note, and we re-check this file before the first real release._

## The short version
The app gets a **Ready to release** button (Kaleb, 2026-10-17). All the Amuse rules below are built into the app, so pressing it makes one folder per song (a "release package") with:

1. `audio/` the song as a **WAV, stereo, 44.1 kHz, 16-bit** file (plus an optional 24-bit hi-res copy).
2. `cover.jpg` a **square 3000 × 3000** cover image whose only text is the song title and artist name.
3. `release-info.txt` every form field Amuse asks for, filled in, so Kaleb can copy-paste them.
4. `lyrics.txt` the words, cleaned to Apple Music's lyric rules (for submitting after release).
5. `ai-provenance.txt` a private record of how the song was made (proof it's original, in case Amuse asks).
6. `clips/` the TikTok clips for Kaleb's own posting, plus the suggested TikTok start time.
7. `checklist.txt` a pass/fail check the app runs before calling the package ready.

Amuse is uploaded to by hand in its app or website, so the package is a folder of files plus copy-paste text, not something the app sends automatically.

## 1. Audio file
What Amuse requires ([Audio requirements](https://support.amuse.io/en/articles/107715-audio-requirements-and-improvements), [Hi-Res audio](https://support.amuse.io/en/articles/107719-hi-res-audio)):
- **WAV or FLAC**, name ends in `.wav` or `.flac`.
- **Stereo** (two channels), **16 or 24-bit**, sample rate **44.1 kHz up to 192 kHz**.
- Anything above CD quality (16-bit / 44.1 kHz) counts as "Hi-Res" and is only delivered as Hi-Res on the paid Artist Plus / Professional plans. On the basic plan it goes out as CD quality anyway.
- Songs **under 30 seconds earn nothing** from stores. Max length 90 minutes.
- No sound-only uploads (white noise, ASMR). Fine for us.

What the app does:
- ACE-Step makes 48 kHz audio. The export **converts to 44.1 kHz, 16-bit, stereo WAV** with dither (a tiny bit of noise that keeps the conversion clean). This is the safe default for every plan.
- Optional second file: 48 kHz / 24-bit for Hi-Res plans.
- Mastering step before export (recommended practice, not an Amuse rule): even out the loudness to about **−14 LUFS** (the level Spotify plays at) and keep peaks under **−1 dB** so nothing distorts after the stores compress it. Trim silence at the start to under half a second; let the ending fade naturally.
- Checks: file has two channels, no clipping, length ≥ 30 s.

## 2. Cover art
What Amuse requires ([Artwork](https://support.amuse.io/en/articles/107739-what-is-important-when-it-comes-to-artwork)):
- **Perfectly square**, at least **1400 × 1400**, at most **6000 × 6000** pixels.
- **PNG or JPEG** (not TIFF). Not blurry or pixelated; enlarging a small picture usually fails.
- Text on the cover must **match the release** (title and artist name). Common guide advice **(unconfirmed for Amuse)**: no logos, web addresses, social handles, store names, or prices.
- You must **own the image** or have written permission.

What the app does:
- Exports **3000 × 3000 JPEG, RGB colour** (the size most stores recommend, inside Amuse's range).
- If the cover is AI-made, the image model must also allow commercial use (same rule as the music models). If Kaleb supplies a photo, it must be his.
- Optional title/artist text overlay, spelled exactly like the release info.

## 3. Release info (the upload form)
From the [upload guide](https://support.amuse.io/en/articles/107727-the-amuse-apps-how-to-upload-music-step-by-step), [Titles](https://support.amuse.io/en/articles/107723-what-is-important-when-it-comes-to-titles), [ISRC](https://support.amuse.io/en/articles/107741-isrc), [When will my release go live?](https://support.amuse.io/en/articles/107711-when-will-my-release-go-live):

| Field | What the app fills in |
|---|---|
| Release title / track title | From the `.lyric` file. Plain title only, no "(AI version)", no extra words, no emoji. |
| Artist name | Kaleb's artist name, spelled the same every time (stores group songs by exact spelling). |
| Featured artists | Normally none. Never a real artist who isn't on the song. |
| Songwriters | Kaleb's **legal name** as lyricist (stores require real names here, not artist names). |
| Producer / contributors | Kaleb. |
| Genre | Suggested from the style prompt (e.g. Hip-Hop/Rap, Rock, Pop). |
| Language | Language of the lyrics. |
| Explicit | Ticked **only if the lyrics contain explicit words**. The app scans the lyrics and suggests it; a wrong tick can get the release rejected. |
| ISRC | Leave empty for new songs: Amuse gives one free. The app saves it back into the song once Kaleb pastes it in. |
| Release date | At least **14 days ahead** on the basic Artist plan (10 on Artist Plus, 7 on Professional). The app suggests a date. |
| TikTok start time | Seconds into the song where the TikTok sound should start (from the hook finder). Set at upload; changing it later means emailing support. |
| AI question | See section 5. |

## 4. Lyrics
From [Lyrics submission guidelines](https://support.amuse.io/en/articles/638388-lyrics-submission-guidelines) and [Musixmatch fast-track](https://support.amuse.io/en/articles/194731-musixmatch-pro-fast-track-verification):
- Amuse doesn't take lyrics in the upload. They go through **Musixmatch Pro** (free for one artist via Amuse), and **only after the song is out**.
- Lyrics must follow Apple Music's style: **match exactly what is sung**, including any swear words; **no section labels** like `[verse - rap]` unless they're sung; one line per sung line, blank line between sections.

What the app does: exports `lyrics.txt` with our section tags removed and the words taken from the final edited timeline (not the original paste), since editing changes the words. Optionally a timed version (`lyrics.lrc`) from our word timestamps, useful for Musixmatch syncing.

## 5. AI-generated music: the policy that matters most
From [Content not approved](https://support.amuse.io/en/articles/131081-content-not-approved-on-amuse), [Meta ineligible content](https://support.amuse.io/en/articles/476039-meta-ineligible-content), [Content ID](https://support.amuse.io/en/articles/107757-content-id), [Covers](https://support.amuse.io/en/articles/107690-covers):
- **AI music is allowed** on Amuse.
- **Rejected:** songs that imitate or copy a well-known artist, and **AI covers** (AI versions of existing songs).
- **Using a real person's voice without permission is not allowed.** Kaleb cloning **his own voice** is fine: it's his voice and his permission. The app must never let the voice feature load someone else's voice for a release.
- **Some outlets are switched off for AI songs:** **Instagram/Facebook (Meta)**, **YouTube Content ID**, and **Qobuz**. So the song won't be in Instagram's music picker, and Amuse won't claim money from other people's YouTube videos that use it. Spotify, Apple Music, TikTok and the rest still get it. Content ID can't be added later.
- **Volume limit (unconfirmed, from third-party summaries of Amuse's Feb 2026 terms):** at most **10 AI releases per 7 days** per account.
- **Disclosure (unconfirmed):** guides disagree on whether the upload form asks if a song is AI-made. If it asks, answer **yes**. Being caught hiding it risks the account; being honest only costs the Meta/Content ID outlets above.

What the app does:
- Keeps the existing rule: style prompts never name or imitate real artists (already in the taste index plan). The export check warns if the lyrics or style notes mention a real artist name.
- No "cover" mode: only original lyrics are released.
- Writes `ai-provenance.txt` (kept private, not uploaded) with: date, lyrics author (Kaleb), generator model + version + license (ACE-Step 1.5, MIT), voice model and the note that it's trained only on Kaleb's own recordings, cover image source, and a list of edits. If Amuse or a store ever questions a song, this is the answer.
- Releases go out as AI-assisted; the TikTok clips Kaleb posts himself are unaffected.

## 6. TikTok and clips
From [TikTok](https://support.amuse.io/en/articles/107747-tiktok):
- Amuse delivers the song to TikTok as a sound (on the plans that include it). The only TikTok setting is the **start time**.
- Amuse doesn't take our video clips. The app's 9:16 clips are for Kaleb to post on his own TikTok; once the song is live he can use the official sound instead of uploading the audio, so views count toward the song.

What the app does: the hook finder's best moment becomes the suggested TikTok start time in `release-info.txt`, and the clips start at the same moment.

## 7. Pre-upload checklist (the app runs it)
- [ ] WAV, stereo, 44.1 kHz, 16-bit, ≥ 30 s, no clipping, peaks ≤ −1 dB
- [ ] Cover square, 3000 × 3000, JPEG/PNG, RGB, text matches title and artist
- [ ] Title and artist spelled the same in the audio file name, cover and form
- [ ] Explicit flag matches the lyrics scan
- [ ] Release date ≥ 14 days away (basic plan)
- [ ] No real artist names in title, lyrics notes, style prompt or credits
- [ ] Voice used is Kaleb's own (or a built-in AI voice), never someone else's
- [ ] Lyrics file has no section tags and matches the final sung words
- [ ] Provenance file written
- [ ] Fewer than 10 AI releases in the last 7 days

## Where this fits in the plan
- Milestone 2 (minimal app): basic export (WAV + release-info.txt).
- Milestone 3 (word timeline): lyrics.txt / .lrc from timestamps.
- Milestone 6 (TikTok clips): TikTok start time + clips folder.
- New small step: cover art export and the checklist. Cover generation (AI image model) needs its own license check.

## Open questions to confirm on Amuse before the first release
- Does the upload form have an "AI-generated" question? (Answer yes if so.)
- Is the 10-per-week AI limit real for Kaleb's plan?
- Which plan Kaleb is on (decides release lead time, Hi-Res and TikTok delivery).
