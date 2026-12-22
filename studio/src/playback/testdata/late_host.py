#!/usr/bin/env python3
# A stand-in audio host for the player test: runs the real host in silent mode and
# acts as wireless headphones that are 200 ms late: what it says was played is what
# the silent device had played 200 ms ago, and the status says so (std.audio.41).
import os, subprocess, sys, time

LATE = 0.2
host = subprocess.Popen([os.environ["AIL_AUDIO_HOST"], "--null"], stdin=subprocess.PIPE,
                        stdout=subprocess.PIPE, text=True, bufsize=1)
rate = 0
past = []  # (time, frames the silent device had played), oldest first


def answer(flushed=False):
    line = host.stdout.readline()
    if line.startswith("played "):
        p = line.split()
        played, buffered = int(p[1]), int(p[3])
        if flushed:
            past.clear()
        now = time.monotonic()
        past.append((now, played))
        heard = 0
        while len(past) > 1 and past[1][0] <= now - LATE:
            past.pop(0)
        if past[0][0] <= now - LATE:
            heard = past[0][1]
        line = f"played {heard} buffered {played + buffered - heard} routes 0 delay {int(LATE * rate)}\n"
    sys.stdout.write(line)
    sys.stdout.flush()


answer()  # ready
for line in sys.stdin:
    if line.startswith("open_stream "):
        rate = int(line.split()[1])
    host.stdin.write(line)
    host.stdin.flush()
    answer(line.startswith("flush"))
host.stdin.close()
host.wait()
