#!/usr/bin/env python3
# A stand-in audio host for the player test: runs the real host in silent mode
# and, after the 10th write, acts as if the headphones were unplugged: it drops
# what is queued (a flush, as std.audio.14 says) and reports routes 1 from then on.
import os, subprocess, sys

host = subprocess.Popen([os.environ["AIL_AUDIO_HOST"], "--null"], stdin=subprocess.PIPE,
                        stdout=subprocess.PIPE, text=True, bufsize=1)
routes = 0
writes = 0

def answer():
    line = host.stdout.readline()
    if routes and line.startswith("played "):
        line = line.replace(" routes 0", f" routes {routes}")
    sys.stdout.write(line)
    sys.stdout.flush()

answer()  # ready
for line in sys.stdin:
    if line.startswith(("write ", "writef ")):
        writes += 1
        if writes == 10:
            host.stdin.write("flush\n")
            host.stdin.flush()
            host.stdout.readline()
            routes = 1
    host.stdin.write(line)
    host.stdin.flush()
    answer()
host.stdin.close()
host.wait()
