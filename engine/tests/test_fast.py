"""pytest entry point for CI: runs the fast unit checks (no models, synthetic audio).

`test_units.py` is a plain script (it prints PASS/FAIL lines and exits non-zero on a failure), so this
runs it as one and shows its output when it fails. test_chat.py and test_features.py need the real
models and a rendered take on Kaleb's Mac; they are not run here (see pytest.ini).
"""
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))


def test_unit_checks():
    r = subprocess.run([sys.executable, os.path.join(HERE, "test_units.py")], capture_output=True, text=True, timeout=600)
    fails = [line for line in r.stdout.splitlines() if line.startswith("FAIL")]
    assert r.returncode == 0 and not fails, "\n".join(fails) + "\n" + r.stdout[-3000:] + r.stderr[-3000:]
