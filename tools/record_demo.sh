#!/bin/bash
# Records docs/demo.mp4, docs/demo.gif and the Mac screenshots from the real board code. Needs ffmpeg.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cp tools/record_demo.swift "$T/main.swift"
swiftc -O -swift-version 5 Sources/{Board,BoardFile,Store}.swift "$T/main.swift" -o "$T/record"
"$T/record" "$T" docs/sample-art/*.jpg | ffmpeg -loglevel error -y -f rawvideo -pix_fmt rgba -s 1440x1000 -r 30 -i - \
  -c:v libx264 -crf 21 -pix_fmt yuv420p -movflags +faststart docs/demo.mp4
ffmpeg -loglevel error -y -i docs/demo.mp4 -vf "fps=10,scale=760:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=128[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle" docs/demo.gif &
for n in mac-board mac-selection; do ffmpeg -loglevel error -y -i "$T/$n.png" -vf scale=1400:-1 -q:v 3 "docs/$n.jpg" & done
ffmpeg -loglevel error -y -i "$T/Demo.refb/overview.jpg" -vf scale=1200:-1 -q:v 4 docs/overview.jpg &
wait
