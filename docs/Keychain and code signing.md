# Keychain and code signing

Argo keeps its gateway logins (OAuth tokens) either in the macOS Keychain or, in development builds, in a private file. Which one is fixed when the binary is built. This doc says how the logins are stored, why there are two places, and how signing decides whether the Keychain asks the person for access.

## Stored logins

Argo holds one login per gateway endpoint, in one blob. Code: `Sources/ArgoCore/Login/LoginVault.swift` `LoginVault`; `Sources/ArgoCore/Login/Credentials.swift` `Credentials`.

```json
{"logins":{"https:\/\/gateway.example\/mcp":{"accessToken":"…","clientId":"…","expiresAt":787708800,"redirectURI":"http:\/\/127.0.0.1:53682\/callback","refreshToken":"…","resource":"https:\/\/gateway.example\/mcp","tokenEndpoint":"https:\/\/gateway.example\/token"}},"version":1}
```

| Key | Meaning |
|---|---|
| `version` | `1` |
| `logins` | MCP endpoint (the full URL as a string) → login |
| login `clientId`, `redirectURI` | the client registered at sign-in and its loopback redirect |
| login `tokenEndpoint` | where refreshes go |
| login `accessToken`, `refreshToken` | the tokens; `refreshToken` may be absent |
| login `expiresAt` | `JSONEncoder`'s default date form: seconds since 1 January 2001, not since 1970 as in `state.json` |
| login `resource` | the MCP endpoint the login was issued for, the same as its key |

A login is used only for the endpoint it is stored under: the token for one gateway is never sent to another, and a sign-in at a new gateway leaves the other logins as they are. Signing out deletes only that endpoint's login; when no login is left the Keychain item or the file is deleted. A sign-out while a refresh or a sign-in runs wins: Argo counts the deletes per endpoint and drops a save that started before the last one. Tested in `Tests/ArgoCoreTests/LoginTests.swift` and `Tests/ArgoCoreTests/GatewayTests.swift`.

Change connection signs in to the new gateway under its own endpoint while the current list goes on with its login. Once the new list starts, Argo deletes the old endpoint's login and every login that setup run made for an endpoint no list uses; Cancel deletes the logins setup made for endpoints other than the current one. A first setup that signed in but did not finish keeps its login, and the next setup fills its address in, also when `connection.json` cannot be read. Quitting during setup keeps those logins too (`ConnectionManager.shutdown`). Code: `Sources/ArgoCore/Session/ConnectionManager.swift` `ConnectionManager`; tests `ConnectionManagerTests` in `Tests/ArgoCoreTests/ConnectionManagerTests.swift`.

| Stored blob | What Argo does |
|---|---|
| the shape above | reads it |
| a single login with `resource` (what older builds stored) | reads it as one entry keyed by its `resource`; the next save writes the shape above |
| a single login without `resource` (from builds before guided setup) | not used: nothing says which gateway it is for; setup runs |
| `version` 2 or higher | left as it is; reading fails and Argo saves no login over it |
| anything else | reading fails; the next sign-in replaces it |

## The Keychain item

Code: `Sources/ArgoCore/Login/KeychainBackend.swift` `KeychainBackend`, the only code that calls `SecItem*`.

| Attribute | Value |
|---|---|
| Class | generic password (`kSecClassGenericPassword`) |
| Service | `dev.argo.gateway` |
| Account | `default` |
| Label | `Argo — Slack sign-in` |
| Description (kind) | `Slack / MCP gateway login` |
| Data | the stored logins (previous section) |
| Accessibility | `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, passed when the item is added and on every update, so an item an older build added without it gets it on the next save. That `SecItemUpdate` changes accessibility on a login-keychain item is `unverified` (check: in a Keychain build, save once, then read the item's `kSecAttrAccessible` with `SecItemCopyMatching` and `kSecReturnAttributes`) |
| Keychain | the legacy file-based login keychain: Argo does not pass `kSecUseDataProtectionKeychain` |

One item holds the logins of every gateway. Argo reads the item only in builds that store the login in the Keychain. It never reads other apps' items, such as Claude Code's own login.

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

To create the certificate once:

1. Open Keychain Access and choose Keychain Access > Certificate Assistant > Create a Certificate.
2. Enter the name `Argo Local Signing`, set Identity Type to Self Signed Root and Certificate Type to Code Signing, then click Create.

The local certificate is self-signed and untrusted. `security find-identity -p codesigning` lists it with `CSSMERR_TP_NOT_TRUSTED`, and `codesign` still signs with it. With `-v` (valid identities only) the list hides it, so the script runs without `-v`. Source: command output on the build Mac.

`argo-probe` is signed with the same identity and the identifier `dev.argo.probe`, so it gets its own entry in the item's access list. `bundle.sh --out <dir>` signs its app ad hoc and leaves the probes as they are. Code: `scripts/bundle.sh`.

## The private login file

Development builds keep the logins in `~/Library/Application Support/Argo/dev-login.json` and never read the Keychain: that read alone would prompt. Code: `Sources/ArgoCore/Login/FileBackend.swift` `FileBackend`.

| Fact | Value |
|---|---|
| Folder | `~/Library/Application Support/Argo/`, mode 0700, set again on every write |
| File | mode 0600 from creation: a temporary file `.dev-login.json.<uuid>` is created 0600 with the data, then renamed over the old file |
| Content | the same blob as the Keychain item ("Stored logins"); a file older builds wrote with one login reads as one entry, pinned by `Tests/ArgoCoreTests/FormatTests.swift` |

## Choosing the storage at build time

The compile flag `ARGO_DEV_LOGIN_FILE` selects the file; without it the build uses the Keychain. `Package.swift` alone sets the flag, from the environment variable `ARGO_LOGIN_STORAGE`. Code: `Package.swift` `loginFile`; `Sources/ArgoCore/Login/LoginVault.swift` `LoginStorage`, which builds a `KeychainBackend` only in Keychain builds.

| Build | `ARGO_LOGIN_STORAGE` | Storage |
|---|---|---|
| `swift build` (debug) | not set | file |
| `swift build -c release` | not set | Keychain |
| `scripts/bundle.sh` | `file` | file |
| `scripts/bundle.sh --shared` | `keychain` | Keychain |
| any build | another value | the manifest stops with an error |

SwiftPM evaluates the manifest again when the variable changes, so switching between a dev and a shared build rebuilds with the right flag. Source: a scripted check (release build with `file`, then `keychain`, then unset, then `file` again; `argo-probe --login-storage` printed `file`, `keychain`, `keychain`, `file`).

`Argo --login-storage` and `argo-probe --login-storage` print `file` or `keychain` and exit before reading any file. `bundle.sh` runs both on the binaries it built, and stops when either names the other storage. Code: `Sources/ArgoCore/Session/LaunchMode.swift` `LaunchMode.parse` (the flag wins over every other), `Sources/ArgoApp/AppDelegate.swift` `applicationDidFinishLaunching`; `Sources/argo-probe/main.swift`.
