#!/bin/sh
# Release build -> build/Argo.app (Info.plist, ad-hoc signed). Prints one line with the path.
# Usage: scripts/bundle.sh [-v]   (-v shows the build output)
set -eu
cd "$(dirname "$0")/.."

log=$(mktemp)
trap 'rm -f "$log"' EXIT
if [ "${1:-}" = "-v" ]; then
  swift build -c release --product Argo
else
  if ! swift build -c release --product Argo >"$log" 2>&1; then
    grep -E "error:" "$log" | head -20
    echo "bundle: release build failed"
    exit 1
  fi
fi

bin="$(swift build -c release --show-bin-path)/Argo"
app="build/Argo.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/Argo"
cp Resources/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$app" >/dev/null 2>&1 || { echo "bundle: codesign failed"; exit 1; }
echo "$(pwd)/$app"
