#!/bin/sh
# Records the landing page's hero from the real panel: site/assets/demo-{light,dark}.mp4 and the stills
# shown before they play. Needs ffmpeg and cwebp, and Screen Recording allowed for the terminal. It shows
# two windows on the main display, which `caffeinate -u` wakes even under a closed lid.
set -eu
cd "$(dirname "$0")/.."
root=$PWD
frames=$(mktemp -d)
trap 'rm -rf "$frames"' EXIT
caffeinate -u -t 600 &
WICKET_DEMO_DIR="$frames" WICKET_DEMO_WALLPAPER="$root/site/assets/seceda.webp" swift test --filter demoCapture
for theme in light dark; do
  cd "$frames/$theme"
  seconds=$(awk '/^duration/ { total += $2 } END { print total }' frames.txt)
  # One keyframe: nothing but the panel changes, so the wallpaper is stored once.
  ffmpeg -loglevel error -y -f concat -safe 0 -i frames.txt -t "$seconds" -vf "fps=60,format=yuv420p" \
    -c:v libx264 -preset veryslow -crf 27 -g 1800 -keyint_min 1800 -sc_threshold 0 -movflags +faststart -an \
    "$root/site/assets/demo-$theme.mp4"
  cwebp -quiet -q 84 "$(ls f*.png | tail -1)" -o "$root/site/assets/demo-$theme.webp"
done
