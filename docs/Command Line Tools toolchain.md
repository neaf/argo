# Command Line Tools toolchain

Argo builds with the Command Line Tools alone: no Xcode, no Xcode project. SwiftPM builds and tests; `scripts/bundle.sh` assembles and signs the app; `scripts/check.sh` runs build and tests.

## Build host

| Fact | Value | Source |
|---|---|---|
| Toolchain | Apple Swift 6.4 (`swiftlang-6.4.0.34.1`), target `arm64-apple-macosx26.0` | `swift --version` |
| Developer folder | `/Library/Developer/CommandLineTools` | `xcode-select -p` |
| Package | tools version 6.0, Swift 6 language mode | `Package.swift` |
| Deployment target | macOS 14 | `Package.swift` `platforms`; `Resources/Info.plist` `LSMinimumSystemVersion` |
| Architecture | arm64 only | `swift --version`; no universal build |
| Shell | `/bin/bash` 3.2.57 | `/bin/bash --version` |

Built and run on macOS 26 only. Running on macOS 14 to 25 is `unverified` (check: launch the bundle on a macOS 14 Mac).

## Macro plugins

The Command Line Tools ship these compiler plugins in `/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/`: `libObservationMacros.dylib`, `libSwiftMacros.dylib` and `testing/libTestingMacros.dylib`. Source: `ls` of that folder.

| Macro | Works | Why |
|---|---|---|
| `@Observable` | yes | Observation macros ship |
| `@Test`, `#expect` (swift-testing) | with a flag | the plugin sits in `testing/`, where SwiftPM does not look without Xcode |
| SwiftUI's `@State` | no | no SwiftUI macro plugin ships |

### swift-testing macros not found

- Symptom: `swift test` cannot expand `@Test` and `#expect`.
- Cause: SwiftPM does not find the testing macro plugin outside Xcode. That plain `swift test` fails is `unverified` here (check: run `swift test` without the flag).
- Workaround: pass `-Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing` when that folder exists.
- Code: `scripts/check.sh` (`TESTING_FLAGS`).

### No `@State`

- Symptom: `@State` does not compile in a view.
- Cause: in the current SDK `@State` is a macro, and the SwiftUI macro plugin is missing.
- Workaround: `typealias ViewState<Value> = SwiftUI.State<Value>`, used as `@ViewState`, reaches the property wrapper directly. The exact compiler error is `unverified` (check: write `@State` in a view and build).
- Code: `Sources/ArgoApp/Views/Theme.swift` `ViewState`.

## Release compiler

### Crash on geometry types across modules

- Symptom: `swift build -c release` stops with a `swift-frontend` crash (stack dump, then only `error: Build failed`) while compiling `ArgoApp`, at "While deserializing SIL function" of an `ArgoCore` function that builds a `CGRect`. Debug builds and tests pass.
- Cause: `ArgoCore` used `CGRect`, `CGPoint` and `CGSize` through Foundation alone, which has the structs but not CoreGraphics' accessors, while the app sees them through CoreGraphics. The release build's cross-module optimisation (`-enable-default-cmo`) inlines the core function into the app and fails on that mismatch. That this is the exact cause is `unverified`; the crash went away with the import below.
- Workaround: an `ArgoCore` file that uses these types imports `CoreGraphics` (geometry only; no drawing or window server). The release build is part of `scripts/bundle.sh`, so `scripts/render-check.sh` catches the crash.
- Code: `Sources/ArgoCore/Presentation/WindowRules.swift` (imports).

## Bash 3.2

### Empty array under `set -u`

- Symptom: a script stops with `unbound variable` at `"${a[@]}"`.
- Cause: bash 3.2 treats an empty array as unset under `set -u`.
- Workaround: expand with `${a[@]+"${a[@]}"}`, which gives nothing for an empty array and keeps each element whole otherwise.
- Code: `scripts/check.sh` (`TESTING_FLAGS`). Source: `/bin/bash -c 'set -u; a=(); echo "${a[@]}"'` prints `a[@]: unbound variable`; the workaround form was run under `/bin/bash` 3.2 with an empty and a two-element array.

## Build scripts

All run from the repository root and write only under `build/` and `.build/`.

| Command | What it does | Prints |
|---|---|---|
| `scripts/check.sh` | refuses tests that name the real login, data folder, home folder or browser (`LoginStorage`, `KeychainBackend(`, `Store()` or `ConnectionFile()` without a URL, `defaultURL`, `defaultDirectory`, `Gateway.openInBrowser`, `ArgoPaths.live`, `homeDirectoryForCurrentUser`, `NSHomeDirectory`); then debug build and `swift test`; logs in `.build/check-build.log`, `.build/check-test.log` | one `PASS` or `FAIL` line, then the offending lines or failing tests |
| `scripts/bundle.sh [--shared] [-v]` | release build, proves each binary's login storage with `--login-storage`, assembles and signs the app next to `build/Argo.app` and replaces it only once signed, signs `argo-probe` | the storage line and the app path |
| `scripts/bundle.sh --out <dir>` | the same build in `<dir>/.build`, app at `<dir>/Argo.app`, signed ad hoc; `build/`, `.build/release` and the probes stay as they are | as above |
| `scripts/render-check.sh [--update]` | `bundle.sh --out .build/verify`, then `Argo --render-png .build/render`, then compares each PNG's name and pixel size with `Tests/render-sizes.txt`; `--update` rewrites that file | `render OK <n> states` or the differing lines |

Pixel sizes are those of the build Mac's renders; another Mac may render other sizes, and `--update` records its own. The `--out` bundle is for checks: being signed ad hoc, it gets a Keychain prompt in a shared build ([Keychain and code signing](Keychain%20and%20code%20signing.md) "Access prompts and signing identity").

## Trying a build

To see the window on invented data, with no gateway and no sign-in:

```sh
open build/Argo.app --args --fake           # a busy list
open build/Argo.app --args --fake few       # also: empty, signedout
open build/Argo.app --args --fake setup     # the setup steps with scripted answers
```

A fake run writes only to its own temporary folder and removes it when you quit from its menu. It never changes the sign-in, the list or the window position of your real Argo.

`scripts/bundle.sh` also builds `argo-probe`, a terminal tool that checks the gateway path: sign-in, who you are, and a fetch of your messages. Run `.build/release/argo-probe` without a command to see its commands. It uses the gateway that setup saved, or the one you pass with `--gateway <address>`.
