#!/bin/bash
# Site encodes of a promo master: 1080p (inline) + 1440p (full screen) + poster, the settings the site shipped with.
#   bash tools/web-film.sh out/final/promo-zh.mp4 zh   → ../src/assets/film/promo-zh-{1080,1440}.mp4 + promo-zh-poster.jpg
set -e
cd "$(dirname "$0")/.."
F=$PWD/node_modules/@remotion/compositor-darwin-arm64; export DYLD_LIBRARY_PATH=$F
IN=$1; L=$2; OUT=../src/assets/film; mkdir -p out/web "$OUT"
for r in 1080 1440; do
  if [ $r = 1080 ]; then mr=4.5M; else mr=7M; fi
  "$F/ffmpeg" -y -hide_banner -loglevel error -i "$IN" -vf "scale=-2:${r}:flags=lanczos,format=yuv420p" -c:v libx264 -preset slow -crf 21 \
    -maxrate $mr -bufsize 12M -profile:v high -tune animation -g 60 -movflags +faststart -an -color_range tv out/web/promo-$L-$r.mp4
done
cp out/web/promo-$L-1080.mp4 out/web/promo-$L-1440.mp4 "$OUT/"
"$F/ffmpeg" -y -loglevel error -i out/web/promo-$L-1080.mp4 -frames:v 1 -q:v 3 "$OUT/promo-$L-poster.jpg"
ls -la "$OUT"/promo-$L-*
