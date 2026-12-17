#!/bin/sh
# Records the landing page from the real panel: site/assets/demo-{light,dark}.mp4, the stills shown before
# they play, the picture shared links show (og.jpg), the grid pictures (answer-*, glass-shot-*), and the
# README's animation (readme-*.gif). Needs ffmpeg and cwebp, and Screen Recording allowed for the
# terminal. It shows two windows on the main display, which `caffeinate -u` wakes even under a closed lid.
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
  # GitHub shows no repository video in a README, so use a smaller GIF at 12 fps.
  ffmpeg -loglevel error -y -i "$root/site/assets/demo-$theme.mp4" -vf "fps=12,scale=800:-1:flags=lanczos,\
split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle" \
    -loop 0 "$root/site/assets/readme-$theme.gif"
  cwebp -quiet -q 84 still.png -o "$root/site/assets/demo-$theme.webp"
  # The picture a shared link shows (og:image), cut to the 1200×630 link cards use.
  [ "$theme" = light ] && ffmpeg -loglevel error -y -i still.png \
    -vf "crop=2080:1092:0:0,scale=1200:630:flags=lanczos" -q:v 3 "$root/site/assets/og.jpg"
  # The grid's answer picture, cut to the panel.
  cwebp -quiet -q 96 -crop 340 44 1400 1170 answer.png -o "$root/site/assets/answer-$theme.webp"
  # A close-up of the search field and the leading icons in the results.
  cwebp -quiet -q 96 -crop 140 0 850 606 glass.png -o "$root/site/assets/glass-shot-$theme.webp"
done
