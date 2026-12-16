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
# A stable local certificate keeps the keychain's "Always Allow" valid across builds; ad hoc
# signing (a new identity every build) is the fallback on a Mac without it.
identity="Argo Local Signing"
security find-identity -p codesigning 2>/dev/null | grep -q "\"$identity\"" || identity="-"
codesign --force --sign "$identity" --timestamp=none "$app" >/dev/null 2>&1 || { echo "bundle: codesign failed"; exit 1; }
for probe in .build/debug/argo-probe .build/release/argo-probe; do
    [ -f "$probe" ] && codesign --force --sign "$identity" --identifier dev.argo.probe --timestamp=none "$probe" >/dev/null 2>&1
done
echo "$(pwd)/$app"
