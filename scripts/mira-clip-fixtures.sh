#!/bin/bash
set -euo pipefail
umask 077

output="${1:?Set the fixture output directory.}"
mkdir -p "$output"
command -v ffmpeg >/dev/null || { echo 'Install FFmpeg to generate the clip fixtures.' >&2; exit 1; }

random_day="$(od -An -N4 -tu4 /dev/urandom | tr -d '[:space:]')"
day_epoch=$((946728000 + (random_day % 8800) * 86400))
date -ur "$day_epoch" '+%Y-%m-%dT%H:%M:%SZ' > "$output/date.txt"

make_video() {
  local shot="$1" duration="$2" color="$3" offset="$4" words="$5"
  local audio="$output/shot-$shot.aiff" video="$output/shot-$shot.mov"
  local filmed_epoch=$((day_epoch + offset * 60)) filmed_date
  filmed_date="$(date -ur "$filmed_epoch" '+%Y-%m-%dT%H:%M:%SZ')"
  say -v Samantha -r 190 -o "$audio" "$words"
  ffmpeg -nostdin -hide_banner -loglevel error -y \
    -f lavfi -i "color=c=$color:s=360x640:r=24" -i "$audio" \
    -af 'adelay=700:all=1,apad' -t "$duration" \
    -c:v libx264 -pix_fmt yuv420p -c:a aac -ar 44100 \
    -movflags +faststart+use_metadata_tags \
    -metadata "creation_time=$filmed_date" -metadata "com.apple.quicktime.creationdate=$filmed_date" "$video"
  TZ=UTC xcrun SetFile -d "$(date -ur "$filmed_epoch" '+%m/%d/%Y %H:%M:%S')" "$video"
  touch -t "$(date -r "$filmed_epoch" '+%Y%m%d%H%M.%S')" "$video"
}

make_video 1 3.75 0x52678C 10 'Start where you are.'
make_video 2 4.75 0x6D7E45 0 'Keep a steady pace.'
make_video 4 5.75 0x7D4F70 40 'Breathe and reset.'
make_video 5 6.75 0x966343 30 'Finish the last round.'
