#!/bin/bash
# Headless smoke test: loads the given media and runs every export path on the last file.
#   scripts/selftest.sh video.mp4 [more files…]     (the last file must be a video)
set -euo pipefail
cd "$(dirname "$0")/.."
[ -x build/Playhead.app/Contents/MacOS/Playhead ] || ./build.sh
OUT="$(mktemp -d)"
FILES="$(printf '%s:' "$@")"
PLAYHEAD_SELFTEST="$OUT" PLAYHEAD_SELFTEST_FILES="${FILES%:}" \
  build/Playhead.app/Contents/MacOS/Playhead 2>/dev/null | grep -E "PASS|FAIL|RESULT"
echo "Exports written to $OUT"
