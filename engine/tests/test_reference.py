"""Reference track -> style words, on synthetic songs (no models).
Run: python3 tests/test_reference.py   (or pytest)"""
import os, sys, tempfile, wave

import numpy as np

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, HERE)
import reference  # noqa: E402

SR = 44100


def write(x):
    p = os.path.join(tempfile.mkdtemp(), "ref.wav")
    with wave.open(p, "wb") as w:
        w.setnchannels(1), w.setsampwidth(2), w.setframerate(SR)
        w.writeframes((np.clip(x, -1, 1) * 32767).astype("<i2").tobytes())
    return p


def note(hz, n):
    t = np.arange(n) / SR
    return np.sin(2 * np.pi * hz * t)


def song(bpm, chords, seconds=40, bass=0.6, hats=0.0):
    """Kick on every beat, a held chord per bar, optional hi-hats on 8ths."""
    n = int(seconds * SR)
    x = np.zeros(n)
    beat = 60.0 / bpm
    kick = np.exp(-np.arange(int(0.25 * SR)) / (0.05 * SR)) * note(55, int(0.25 * SR)) * bass
    hat = np.random.default_rng(0).standard_normal(int(0.03 * SR)) * np.exp(-np.arange(int(0.03 * SR)) / 200) * hats
    k = 0
    while k * beat < seconds - 0.3:
        i = int(k * beat * SR)
        x[i:i + len(kick)] += kick[: n - i]
        if hats:
            for h in (0, beat / 2):
                j = int((k * beat + h) * SR)
                x[j:j + len(hat)] += hat[: n - j]
        k += 1
    bar = 4 * beat
    b = 0
    while b * bar < seconds:
        freqs = chords[b % len(chords)]
        i, m = int(b * bar * SR), int(bar * SR)
        seg = sum(note(f, m) for f in freqs) * 0.12 / len(freqs) * 3
        x[i:i + m] += seg[: n - i]
        b += 1
    return x * 0.8


A_MINOR = [[220.0, 261.63, 329.63], [174.61, 220.0, 261.63], [196.0, 246.94, 293.66], [220.0, 261.63, 329.63]]
C_MAJOR = [[261.63, 329.63, 392.0], [349.23, 440.0, 523.25], [392.0, 493.88, 587.33], [261.63, 329.63, 392.0]]


def test_tempo_found():
    for bpm in (92, 128, 140):
        got = reference.analyze(write(song(bpm, A_MINOR)))["bpm"]
        assert abs(got - bpm) <= 2, (bpm, got)


def test_key_found():
    r = reference.analyze(write(song(100, A_MINOR)))
    assert r["key"] == "A minor", r["key"]
    r = reference.analyze(write(song(100, C_MAJOR)))
    assert r["key"] == "C major", r["key"]


def test_words_describe_the_sound():
    heavy = reference.analyze(write(song(128, A_MINOR, bass=1.0)))
    assert "128 BPM" in heavy["words"] and "minor key" in heavy["words"] and "bass-heavy" in heavy["words"], heavy
    light = reference.analyze(write(song(128, C_MAJOR, bass=0.05, hats=0.8)))
    assert "bass-heavy" not in light["words"], light


def test_too_short_is_a_plain_error():
    try:
        reference.analyze(write(np.zeros(SR * 2)))
    except ValueError as e:
        assert "5 seconds" in str(e)
    else:
        raise AssertionError("expected an error")


def test_delivery_held_notes_read_as_sung():
    t = np.arange(SR * 6) / SR
    word, ratio = reference.delivery((0.3 * np.sin(2 * np.pi * 220 * t)).astype(np.float32), SR)
    assert word == "sung vocals", (word, ratio)


def test_delivery_sliding_syllables_read_as_rapped():
    t = np.arange(SR * 6) / SR
    f = 220 * 2 ** (np.sin(2 * np.pi * 4 * t) * 3 / 12)
    x = np.sin(2 * np.pi * np.cumsum(f) / SR) * 0.3 * ((t * 6) % 1 < 0.6)
    word, _ = reference.delivery(x.astype(np.float32), SR)
    assert word == "rapped vocals", word


def test_delivery_silence_is_none():
    assert reference.delivery(np.zeros(SR * 6, dtype=np.float32), SR)[0] is None


if __name__ == "__main__":
    fails = 0
    for name, fn in list(globals().items()):
        if name.startswith("test_") and callable(fn):
            try:
                fn()
                print("PASS", name)
            except Exception as e:  # noqa: BLE001
                fails += 1
                print("FAIL", name, repr(e))
    sys.exit(1 if fails else 0)
