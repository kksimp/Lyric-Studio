#!/bin/sh
# A stand-in audio host for the player test: runs the real host in silent mode
# and, after the 10th write, acts as if the headphones were unplugged: it drops
# what is queued (a flush, as std.audio.14 says) and reports routes 1 from then on.
dir=$(mktemp -d) || exit 1
trap 'rm -rf "$dir"' EXIT
mkfifo "$dir/in" "$dir/out" || exit 1
"$AIL_AUDIO_HOST" --null <"$dir/in" >"$dir/out" &
# both ends opened here, in the order the host opens them
exec 3>"$dir/in" 4<"$dir/out"
# awk reads a line at a time without the byte-by-byte reads of the shell's `read`.
# mawk (Linux) waits for a full buffer unless told it is talking to a program.
awk=awk
if awk -W version </dev/null 2>&1 | grep -q '^mawk'; then awk="awk -W interactive"; fi
$awk '
function answer(   line) {
    if ((getline line < "/dev/fd/4") <= 0) exit 0
    if (routes && line ~ /^played /) sub(/ routes 0/, " routes " routes, line)
    print line
    fflush()
}
BEGIN {
    host = "/dev/fd/3"
    answer()                       # ready
    while ((getline line) > 0) {
        if (line ~ /^writef? / && ++writes == 10) {
            print "flush" > host
            fflush(host)
            getline dropped < "/dev/fd/4"
            routes = 1
        }
        print line > host
        fflush(host)
        answer()
    }
}'
exec 3>&-
wait
