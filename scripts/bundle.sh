#!/bin/sh
# Release build of Argo and argo-probe, then the signed app bundle. Proves each binary's login
# storage by running it with `--login-storage`. Prints the storage line and the app path.
# Usage: scripts/bundle.sh [--shared] [-v] [--out <dir>]
#   default      a dev build into build/Argo.app: the login lives in a private file, so rebuilds
#                don't prompt; the probes in .build are signed like the app
#   --shared     a build you give to others: the login lives in the keychain
#   --out <dir>  builds in <dir>/.build and writes <dir>/Argo.app, signed ad hoc; build/, the
#                .build/release products and the probes are left alone
#   -v           shows the build output
set -eu
cd "$(dirname "$0")/.."

usage() { echo "usage: scripts/bundle.sh [--shared] [-v] [--out <dir>]"; exit 2; }
shared=0
verbose=0
out=""
while [ $# -gt 0 ]; do
  case "$1" in
    --shared) shared=1 ;;
    -v) verbose=1 ;;
    --out) [ $# -ge 2 ] || usage; out=$2; shift ;;
    *) usage ;;
  esac
  shift
done

# The one storage switch, read by Package.swift (docs/Keychain and code signing.md "Choosing the
# storage at build time").
if [ "$shared" = 1 ]; then kind=keychain; else kind=file; fi
ARGO_LOGIN_STORAGE=$kind
export ARGO_LOGIN_STORAGE

if [ -n "$out" ]; then
  mkdir -p "$out"
  dest=$(cd "$out" && pwd)
  set -- --scratch-path "$dest/.build"
else
  mkdir -p build
  dest="$(pwd)/build"
  set --
fi

log=$(mktemp)
stage=""
trap 'rm -f "$log"; if [ -n "$stage" ]; then rm -rf "$stage"; fi' EXIT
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
for b in Argo argo-probe; do
  [ -x "$binpath/$b" ] || { echo "bundle: $binpath/$b is missing after the build"; exit 1; }
done

# Each binary says which storage it was built with; a mismatch means the switch did not apply.
check_storage() {
  got=$("$1" --login-storage 2>/dev/null) || got="no answer"
  if [ "$got" != "$kind" ]; then
    echo "bundle: $1 keeps the login in: $got (expected $kind); refusing to bundle"
    exit 1
  fi
}
check_storage "$binpath/argo-probe"

# A stable local certificate keeps the keychain's "Always Allow" valid across builds; ad hoc
# signing (a new identity every build) is the fallback on a Mac without it, and always for --out.
identity="-"
if [ -z "$out" ]; then
  # Without -v: the self-signed certificate is untrusted, and -v would hide it.
  security find-identity -p codesigning 2>/dev/null | grep -q '"Argo Local Signing"' && identity="Argo Local Signing"
fi

sign() {
  if ! codesign --force --sign "$identity" --timestamp=none "$@" >"$log" 2>&1; then
    echo "bundle: codesign failed for ${*##* }"
    head -5 "$log"
    exit 1
  fi
}

# The new app is assembled and signed next to the old one, which is replaced only at the end.
stage=$(mktemp -d "$dest/.Argo.app.XXXXXX")
app="$stage/Argo.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binpath/Argo" "$app/Contents/MacOS/Argo"
cp Resources/Info.plist "$app/Contents/Info.plist"
sign "$app"
check_storage "$app/Contents/MacOS/Argo"

if [ -z "$out" ]; then
  for probe in .build/debug/argo-probe "$binpath/argo-probe"; do
    if [ -f "$probe" ]; then sign --identifier dev.argo.probe "$probe"; fi
  done
fi

if [ -e "$dest/Argo.app" ]; then mv "$dest/Argo.app" "$stage/Argo.old.app"; fi
mv "$app" "$dest/Argo.app"

if [ "$shared" = 1 ]; then
  echo "login storage: keychain (shared build)"
else
  echo "login storage: file ~/Library/Application Support/Argo/dev-login.json (dev build; use --shared for builds you give to others)"
fi
echo "$dest/Argo.app"
