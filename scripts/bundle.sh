#!/bin/sh
# Release build -> build/Argo.app (Info.plist, signed) and the release argo-probe. Prints the
# login storage line and the app path.
# Usage: scripts/bundle.sh [--shared] [-v]
#   default   a dev build: the login lives in a private file, so rebuilds don't prompt
#   --shared  a build for colleagues or publishing: the login lives in the keychain
#   -v        shows the build output
set -eu
cd "$(dirname "$0")/.."

shared=0
verbose=0
for arg in "$@"; do
  case "$arg" in
    --shared) shared=1 ;;
    -v) verbose=1 ;;
    *) echo "usage: scripts/bundle.sh [--shared] [-v]"; exit 2 ;;
  esac
done

# The one switch: only a dev build defines ARGO_DEV_LOGIN_FILE (see LoginStorage).
if [ "$shared" = 1 ]; then
  set --
else
  set -- -Xswiftc -DARGO_DEV_LOGIN_FILE
fi

log=$(mktemp)
trap 'rm -f "$log"' EXIT
if [ "$verbose" = 1 ]; then
  swift build -c release "$@"
else
  if ! swift build -c release "$@" >"$log" 2>&1; then
    grep -E "error:" "$log" | head -20
    echo "bundle: release build failed"
    exit 1
  fi
fi

binpath="$(swift build -c release --show-bin-path "$@")"
bin="$binpath/Argo"
# The file path is compiled in only with the flag: a shared build must not hold it, and a dev
# build must (so this check can be trusted).
for b in "$bin" "$binpath/argo-probe"; do
  if grep -q "Argo/dev-login.json" "$b"; then has_file=1; else has_file=0; fi
  if [ "$shared" = 1 ] && [ "$has_file" = 1 ]; then
    echo "bundle: --shared build still uses the dev login file ($b); refusing to bundle"
    exit 1
  fi
  if [ "$shared" = 0 ] && [ "$has_file" = 0 ]; then
    echo "bundle: dev build lacks the dev login file ($b); the build flag did not apply"
    exit 1
  fi
done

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
if [ "$shared" = 1 ]; then
  echo "login storage: keychain (shared build)"
else
  echo "login storage: file ~/Library/Application Support/Argo/dev-login.json (dev build; use --shared for colleagues)"
fi
echo "$(pwd)/$app"
