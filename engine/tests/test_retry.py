"""Memory-guard retries and plain errors, with fake model runs (no models needed).
Run: python3 tests/test_retry.py   (or pytest)"""
import argparse, contextlib, io, json, os, sys, tempfile, wave

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, HERE)
import common, render  # noqa: E402


class FakeGuarded:
    """Stands in for the memory-guarded runner: kills the first `kills[tool]` runs of each tool."""
    calls = []

    def __init__(self, kills):
        self.kills, self.peak, self.killed_for_memory = dict(kills), 0, False

    def run(self, cmd, on_line, env=None, log=None):
        tool = os.path.basename(cmd[0])
        req = cmd[cmd.index("--request") + 1]
        FakeGuarded.calls.append((tool, json.load(open(req)), cmd))
        if self.kills.get(tool, 0) > 0:
            self.kills[tool] -= 1
            self.killed_for_memory = True
            return -15
        self.killed_for_memory = False
        work = os.path.dirname(req)
        if tool == "ace-lm":
            plan = dict(json.load(open(req)), audio_codes=[1, 2, 3], bpm=90, keyscale="A minor")
            json.dump(plan, open(os.path.join(work, "request0.json"), "w"))
        else:
            with wave.open(os.path.join(work, "request00.wav"), "wb") as w:
                w.setnchannels(2), w.setsampwidth(2), w.setframerate(48000), w.writeframes(b"\0" * 48000 * 4)
        return 0


def run_render(mode, kills):
    FakeGuarded.calls = []
    out = tempfile.mkdtemp()
    bins = tempfile.mkdtemp()
    for b in ("ace-lm", "ace-synth"):
        open(os.path.join(bins, b), "w").close()
    old = render.Guarded, render.BIN
    render.Guarded, render.BIN = (lambda limit: FakeGuarded(kills)), bins
    buf = io.StringIO()
    try:
        args = argparse.Namespace(song=os.path.join(HERE, "examples", "rising.lyric"), mode=mode, out=out, style="",
                                  seed=1, limit_gb=7.0)
        with contextlib.redirect_stdout(buf):
            rc = render.render(args)
    finally:
        render.Guarded, render.BIN = old
    events = [json.loads(l) for l in buf.getvalue().splitlines() if l.startswith("{")]
    return rc, events, FakeGuarded.calls


def test_no_kill_no_retry():
    rc, ev, calls = run_render("final", {})
    assert rc == 0 and ev[-1]["event"] == "done" and ev[-1]["retried"] == []
    assert [c[0] for c in calls] == ["ace-lm", "ace-synth"]
    assert "256" in calls[1][2]


def test_planner_kill_retries_with_smaller_planner():
    rc, ev, calls = run_render("final", {"ace-lm": 1})
    assert rc == 0, ev[-1]
    lms = [c[1]["lm_model"] for c in calls if c[0] == "ace-lm"]
    assert lms == [common.MODES["final"]["lm"], common.MODES["draft"]["lm"]]
    assert any(e["event"] == "retry" for e in ev)
    assert ev[-1]["retried"] and "smaller planner" in ev[-1]["retried"][0]


def test_music_kill_retries_lighter_then_draft_model():
    rc, ev, calls = run_render("final", {"ace-synth": 2})
    assert rc == 0, ev[-1]
    synth = [c for c in calls if c[0] == "ace-synth"]
    assert len(synth) == 3
    assert "256" in synth[0][2] and "128" in synth[1][2] and "128" in synth[2][2]
    assert synth[1][1]["synth_model"] == common.MODES["final"]["synth"]
    assert synth[2][1]["synth_model"] == common.MODES["draft"]["synth"] and synth[2][1]["inference_steps"] == 8
    assert len(ev[-1]["retried"]) == 2


def test_gives_up_with_plain_memory_error():
    rc, ev, _ = run_render("draft", {"ace-synth": 5})
    assert rc == 1
    err = ev[-1]
    assert err["event"] == "error" and err["kind"] == "memory" and "memory" in err["message"]
    assert "exit" not in err["message"]


def test_missing_engine_is_plain():
    buf = io.StringIO()
    old = render.BIN
    render.BIN = tempfile.mkdtemp()
    try:
        with contextlib.redirect_stdout(buf):
            rc = render.render(argparse.Namespace(song="x", mode="draft", out=tempfile.mkdtemp(), style="", seed=1, limit_gb=7))
    finally:
        render.BIN = old
    err = json.loads(buf.getvalue().splitlines()[-1])
    assert rc == 1 and err["kind"] == "missing" and "setup.sh" in err["message"]


def test_log_tail_skips_progress_spam():
    p = tempfile.mktemp()
    open(p, "w").write("loading\n[DiT] Step 3/50\nfootprint=1.2G\nggml_metal: out of memory\n")
    assert common.log_tail(p) == ["loading", "ggml_metal: out of memory"]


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
