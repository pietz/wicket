#!/bin/sh
# Records the landing page from the real panel: site/assets/demo-{light,dark}.mp4, the stills shown before
# they play, the grid's pictures (answer-*, glass-*), and the README's animation (readme-*.gif). Needs
# ffmpeg and cwebp, and Screen Recording allowed for the terminal. It shows two windows on the main
# display, which `caffeinate -u` wakes even under a closed lid.
set -eu
cd "$(dirname "$0")/.."
root=$PWD
frames=$(mktemp -d)
caffeinate -u -t 600 &
awake=$!
trap 'kill "$awake" 2>/dev/null; rm -rf "$frames"' EXIT
WICKET_DEMO_DIR="$frames" WICKET_DEMO_WALLPAPER="$root/site/assets/seceda.webp" swift test --filter demoCapture
for theme in light dark; do
  cd "$frames/$theme"
  seconds=$(awk '/^duration/ { total += $2 } END { print total }' frames.txt)
  # One keyframe: nothing but the panel changes, so the wallpaper is stored once.
  ffmpeg -loglevel error -y -f concat -safe 0 -i frames.txt -t "$seconds" -vf "fps=60,format=yuv420p" \
    -c:v libx264 -preset veryslow -crf 27 -g 3600 -keyint_min 3600 -sc_threshold 0 -movflags +faststart -an \
    "$root/site/assets/demo-$theme.mp4"
  # GitHub shows no repository video in a README, so it gets a GIF at half size and a quarter frame rate.
  ffmpeg -loglevel error -y -i "$root/site/assets/demo-$theme.mp4" -vf "fps=15,scale=960:-1:flags=lanczos,\
split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle" \
    -loop 0 "$root/site/assets/readme-$theme.gif"
  cwebp -quiet -q 84 still.png -o "$root/site/assets/demo-$theme.webp"
  # The grid's pictures, cut to the panel: an answer, and the glass at each stop of the page's sliders.
  cwebp -quiet -q 80 -crop 340 44 1400 1100 -resize 1000 0 answer.png -o "$root/site/assets/answer-$theme.webp"
  for still in glass-*.png; do
    stop=${still#glass-}
    cwebp -quiet -q 72 -crop 320 20 1440 700 -resize 960 0 "$still" \
      -o "$root/site/assets/glass-$theme-${stop%.png}.webp"
  done
done
