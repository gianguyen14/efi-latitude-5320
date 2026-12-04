#!/bin/sh
# Heavy GPU session: Quick Look video thumbnails (12 at a time) next to hang_kill (decode + Metal + kill -9).
# IT CAN FREEZE THE MACHINE: save everything first.
#   sh heavy_run.sh [minutes, default 20]      Ctrl+C stops it
# hang_kill does the stopping (new .gpuRestart, 8 s stall, 98 C for 30 s, time limit); thumbnails stop with it.
minutes=${1:-20}
out=$(mktemp -d /tmp/heavy_run.XXXXXX) || exit 1
find "$HOME/Movies" "$HOME/Downloads" "$HOME/Desktop" "$HOME/gpu-tools" -type f \
    \( -iname '*.mp4' -o -iname '*.mov' -o -iname '*.m4v' \) > "$out/list" 2>/dev/null
[ -s "$out/list" ] || { echo "STOP: no video files found"; rm -rf "$out"; exit 1; }
[ -x "$HOME/gpu-tools/hang_kill" ] || { echo "STOP: ~/gpu-tools/hang_kill not built"; rm -rf "$out"; exit 1; }
pgrep -f 'hangbatch.py watch' >/dev/null || echo "WARNING: hangbatch.py watch is not running"

thumbs() {
    while :; do
        tr '\n' '\0' < "$out/list" | xargs -0 -P 12 -n 1 sh -c 'qlmanage -t -s 512 -o "$1" "$2" >/dev/null 2>&1' sh "$out"
        n=$(($(cat "$out/rounds" 2>/dev/null || echo 0) + 1)); echo "$n" > "$out/rounds"
        sleep 1
    done
}
set -m                      # own process group for the loop, so its qlmanage children can be killed with it
thumbs & loop=$!
set +m
cleanup() {
    kill -- -"$loop" 2>/dev/null
    wait "$loop" 2>/dev/null
    echo "videos: $(($(wc -l < "$out/list"))), thumbnail rounds: $(cat "$out/rounds" 2>/dev/null || echo 0)"
    rm -rf "$out"           # the thumbnails hold video frames
}
trap cleanup EXIT
trap 'exit 130' INT TERM

"$HOME/gpu-tools/hang_kill" "$minutes" decode
