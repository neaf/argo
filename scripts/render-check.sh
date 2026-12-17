#!/bin/sh
# Renders every window state offscreen from a scratch bundle and compares each PNG's name and
# pixel size with Tests/render-sizes.txt. Prints "render OK <n> states" or the differences.
# Usage: scripts/render-check.sh [--update]   (--update rewrites the manifest from this render)
# PNGs: .build/render/
set -eu
cd "$(dirname "$0")/.."

update=0
case "${1:-}" in
  "") ;;
  --update) update=1 ;;
  *) echo "usage: scripts/render-check.sh [--update]"; exit 2 ;;
esac

manifest=Tests/render-sizes.txt
renders=.build/render
log=$(mktemp)
sizes=$(mktemp)
trap 'rm -f "$log" "$sizes"' EXIT

if ! scripts/bundle.sh --out .build/verify >"$log" 2>&1; then
  cat "$log"
  echo "render: bundle failed"
  exit 1
fi
rm -rf .build/render
if ! .build/verify/Argo.app/Contents/MacOS/Argo --render-png "$renders" >"$log" 2>&1; then
  cat "$log"
  echo "render: --render-png failed"
  exit 1
fi

for png in "$renders"/*.png; do
  [ -f "$png" ] || { echo "render: no PNG in $renders"; exit 1; }
  w=$(sips -g pixelWidth "$png" | awk '/pixelWidth/ { print $2 }')
  h=$(sips -g pixelHeight "$png" | awk '/pixelHeight/ { print $2 }')
  echo "$(basename "$png" .png) $w $h"
done | LC_ALL=C sort >"$sizes"
count=$(grep -c . "$sizes")

if [ "$update" = 1 ]; then
  cp "$sizes" "$manifest"
  echo "render: wrote $manifest ($count states)"
  exit 0
fi
[ -f "$manifest" ] || { echo "render: $manifest is missing; run with --update"; exit 1; }
if diff -u "$manifest" "$sizes" >"$log"; then
  echo "render OK $count states"
  exit 0
fi
echo "render: sizes differ from $manifest (- expected, + rendered):"
tail -n +3 "$log" | grep -E '^[-+]'
exit 1
