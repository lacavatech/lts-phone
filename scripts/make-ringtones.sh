#!/usr/bin/env bash
# The Linphone SDK's ring melodies are Opus in Matroska, which the SDK build used here can't decode
# (they ring as static). Convert them to plain WAV for the Mac app: mono, 22.05 kHz, 16-bit, at most
# 30 s with a short fade-out. Output: Vendor/Ringtones (generated, not committed). Needs ffmpeg.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
src=$(dirname "$(find "$here/Vendor/LinphoneSDK" -path "*macos*" -name notes_of_the_optimistic.mkv | head -1)")
[ -d "$src" ] || { echo "Linphone SDK not found: run scripts/fetch-linphone-sdk.sh" >&2; exit 1; }
command -v ffmpeg >/dev/null || { echo "ffmpeg is required (brew install ffmpeg)" >&2; exit 1; }
out="$here/Vendor/Ringtones"
mkdir -p "$out"
for name in dont_wait_too_long four_hands_together house_keeping its_a_game leaving_dreams notes_of_the_optimistic soft_as_snow; do
  [ -s "$out/$name.wav" ] && continue
  length=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$src/$name.mkv")
  keep=$(python3 -c "print(min(30.0, float('$length')))")
  fade=$(python3 -c "print(max(0.0, $keep - 1.5))")
  ffmpeg -v error -y -i "$src/$name.mkv" -t "$keep" -af "afade=t=out:st=$fade:d=1.5" \
    -ac 1 -ar 22050 -c:a pcm_s16le "$out/$name.wav.tmp.wav"
  mv "$out/$name.wav.tmp.wav" "$out/$name.wav"
done
echo "Ringtones ready in $out"
