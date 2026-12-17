# Keychain and code signing

Argo keeps its gateway login (OAuth tokens) either in the macOS Keychain or, in development builds, in a private file. Which one is fixed when the binary is built. This doc says why, and how signing decides whether the Keychain asks the person for access.

## The Keychain item

Code: `Sources/ArgoCore/Gateway/CredentialStore.swift` `KeychainCredentialStore`.

| Attribute | Value |
|---|---|
| Class | generic password (`kSecClassGenericPassword`) |
| Service | `dev.argo.gateway` |
| Account | `default` |
| Label | `Argo — Slack sign-in` |
| Description (kind) | `Slack / MCP gateway login` |
| Data | the login as JSON: `clientId`, `redirectURI`, `tokenEndpoint`, `accessToken`, `refreshToken`, `expiresAt`, `resource` |
| Accessibility | `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, set when the item is added; an update changes only the attributes it passes, so it leaves the stored value as it is |
| Keychain | the legacy file-based login keychain: Argo does not pass `kSecUseDataProtectionKeychain` |

The item, like the file below, holds one login, whatever the gateway; `resource` records which MCP address it belongs to. Argo reads the item only in builds that store the login in the Keychain. It never reads other apps' items, such as Claude Code's own login.

## Access prompts and signing identity

| Fact | Source |
|---|---|
| Without an Apple Team ID, the login keychain ties an item's access list to the code signature of the app that created it; another signature gets an access prompt | seen on rebuilt apps; `unverified` by a scripted test (check: sign two ad hoc builds and read the item with each) |
| Ad hoc signing (`codesign --sign -`) gives every build a new identity, so the prompt returns after each rebuild | as above |
| A stable self-signed identity gives a designated requirement of `identifier "dev.argo.app" and certificate leaf = H"<hash>"`, with no Team ID | `codesign -dr - build/Argo.app` |
| With that requirement, "Always Allow" given to one build stays valid for the next build signed by the same certificate | seen on rebuilt apps; `unverified` (check: rebuild with the local certificate, read the item, and watch for a prompt) |
| The prompt's text cannot be set by the app; it names the item by its label | [item attribute keys](https://developer.apple.com/documentation/security/item-attribute-keys-and-values): no prompt text attribute |

### Prompt after every rebuild

- Symptom: each rebuilt Argo asks for Keychain access again.
- Cause: ad hoc signing changes the code identity every build, and without a Team ID the Keychain trusts only the exact identity.
- Workaround: sign with a stable self-signed code-signing certificate named `Argo Local Signing` when the login keychain has one; fall back to ad hoc signing without it. Development builds keep the login in a file instead (next section), so they never touch the Keychain.
- Code: `scripts/bundle.sh` (the `identity` lines).

The local certificate is self-signed and untrusted. `security find-identity -p codesigning` lists it with `CSSMERR_TP_NOT_TRUSTED`, and `codesign` still signs with it. With `-v` (valid identities only) the list hides it, so the script runs without `-v`. Source: command output on the build Mac.

`argo-probe` is signed with the same identity and the identifier `dev.argo.probe`, so it gets its own entry in the item's access list. `bundle.sh --out <dir>` signs its app ad hoc and leaves the probes as they are. Code: `scripts/bundle.sh`.

## The private login file

Development builds keep the login in `~/Library/Application Support/Argo/dev-login.json` and never read the Keychain: that read alone would prompt. Code: `Sources/ArgoCore/Gateway/CredentialStore.swift` `FileCredentialStore`.

| Fact | Value |
|---|---|
| Folder | `~/Library/Application Support/Argo/`, mode 0700, set again on every write |
| File | mode 0600 from creation: a temporary file `.dev-login.json.<uuid>` is created 0600 with the data, then renamed over the old file |
| Content | the same JSON as the Keychain item: one login, `expiresAt` in `JSONEncoder`'s default date form (seconds since 1 January 2001, not since 1970 as in `state.json`); pinned by `Tests/ArgoCoreTests/FormatTests.swift` |

## Choosing the storage at build time

The compile flag `ARGO_DEV_LOGIN_FILE` selects the file; without it the build uses the Keychain. `Package.swift` alone sets the flag, from the environment variable `ARGO_LOGIN_STORAGE`. Code: `Package.swift` `loginFile`; `Sources/ArgoCore/Gateway/CredentialStore.swift` `LoginStorage`.

| Build | `ARGO_LOGIN_STORAGE` | Storage |
|---|---|---|
| `swift build` (debug) | not set | file |
| `swift build -c release` | not set | Keychain |
| `scripts/bundle.sh` | `file` | file |
| `scripts/bundle.sh --shared` | `keychain` | Keychain |
| any build | another value | the manifest stops with an error |

SwiftPM evaluates the manifest again when the variable changes, so switching between a dev and a shared build rebuilds with the right flag. Source: a scripted check (release build with `file`, then `keychain`, then unset, then `file` again; `argo-probe --login-storage` printed `file`, `keychain`, `keychain`, `file`).

`Argo --login-storage` and `argo-probe --login-storage` print `file` or `keychain` and exit before reading any file. `bundle.sh` runs both on the binaries it built, and stops when either names the other storage. Code: `Sources/ArgoApp/AppDelegate.swift` `applicationDidFinishLaunching`; `Sources/argo-probe/main.swift`.
