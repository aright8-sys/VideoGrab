#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export VG_TEST_FFMPEG="$PWD/Resources/bin/ffmpeg"
mkdir -p .build
(cd engine && go build -o ../.build/vg-engine .)
export VG_TEST_ENGINE="$PWD/.build/vg-engine"
export VG_TEST_MOVIE="$work/test.mp4"
"$VG_TEST_FFMPEG" -loglevel error -f lavfi -i 'testsrc2=size=480x270:rate=30' -t 4 -c:v libx264 "$VG_TEST_MOVIE"
swift test
cd "$work"
"$VG_TEST_FFMPEG" -loglevel error -i test.mp4 -vf ass=test.ass -t 1 -c:v libx264 burn.mp4
ffprobe -v error -select_streams v -show_entries stream=duration,nb_frames -of csv=p=0 'test [0.5-2.5s].mp4' | grep '^2.000000,60$'
