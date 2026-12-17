# Argo

Argo is a small macOS window that stays on top of your other windows. It lists every Slack message that mentions you and every direct message to you. Each message stays on the list until you mark it addressed. Argo reads Slack through an MCP gateway and never writes to Slack.

## What you need

- A Mac with macOS 14 or later. Argo is built and tested on macOS 26 on Apple silicon. Earlier macOS versions are not tested.
- The Xcode Command Line Tools (`xcode-select --install`). Xcode itself is not needed.
- An MCP gateway that gives you Slack. See "Which gateways work" below.
- The Slack desktop app is optional. With it, a click on a message opens it in the app. Without it, the message opens in the browser.

## Which gateways work

Argo talks to one MCP gateway address, such as `https://gateway.example/mcp`. The gateway must:

- speak MCP over streamable HTTP, at an `https` address (plain `http` only on `localhost`);
- be its own OAuth authorization server, with dynamic client registration for a public client, PKCE and a redirect to `http://127.0.0.1`;
- run in code mode: it offers the portal tools `portal_list_servers`, `portal_toggle_single_server` and `portal_codemode_execute`, and runs a short JavaScript function against its upstream servers;
- have a Slack MCP server with the id `slack-mcp`, which offers `slack_read_user_profile`, `slack_search_public_and_private` and `slack_search_users`.

The details are in [MCP gateway](docs/MCP%20gateway.md) and [Slack through the gateway](docs/Slack%20through%20the%20gateway.md). Argo cannot use Slack's own MCP server directly; that page says why.

## Build

```sh
scripts/bundle.sh
```

This builds `build/Argo.app` and prints where the build keeps your gateway sign-in:

- The default build is for your own Mac. It keeps the sign-in in a private file, `~/Library/Application Support/Argo/dev-login.json`, so a rebuild never asks for keychain access.
- `scripts/bundle.sh --shared` makes a build you give to others. It keeps the sign-in in the macOS keychain.

The script signs the app with a code-signing certificate named `Argo Local Signing` when your keychain has one, and ad hoc when it does not. With an ad hoc signature, a keychain build asks for keychain access again after every rebuild. [Keychain and code signing](docs/Keychain%20and%20code%20signing.md) explains why.

## Run

```sh
open build/Argo.app
```

Argo shows its window at the top right of the screen and an item in the menu bar. Only one Argo runs at a time: a second launch shows the window of the first.

To see the window on made-up data, with no gateway and no sign-in:

```sh
open build/Argo.app --args --fake           # a busy list
open build/Argo.app --args --fake few       # also: empty, signedout
open build/Argo.app --args --fake setup     # the setup steps with scripted answers
```

A fake run saves nothing in Argo's data folder.

## Connect a gateway

On the first launch, Argo shows its setup steps in the window:

1. Paste your gateway address. If Claude Code already uses a gateway, Argo offers its address; click it to use it.
2. Click "Sign in". Your browser opens the gateway's sign-in page. Sign in there.
3. If the gateway asks Slack for permission, your browser opens Slack's consent page. Allow it there.
4. Argo shows who you are signed in as and what it found in the last 24 hours. The "Launch at Login" box is on; clear it if you do not want Argo to start at login.
5. Click "Show my list". From then on, Argo checks Slack every minute.

A keychain build asks once for access to its keychain item "Argo — Slack sign-in". Choose "Always Allow".

To use another gateway later, choose "Change Connection…" in the menu-bar item's menu. A new gateway or a new Slack user starts a new list. Argo keeps the old list in a file and stops showing it.

## What Argo reads and stores

Argo only reads Slack. It never sends, reacts or marks anything as read. Every script it sends to the gateway passes a check that allows only Slack's read and search tools.

To suggest an address, Argo reads the MCP server entries in Claude Code's config files (`~/.claude.json` and each project's `.mcp.json`). It never reads their headers or environment values. [Claude Code config](docs/Claude%20Code%20config.md) has the details.

Argo keeps its data on your Mac:

| Where | What |
|---|---|
| `~/Library/Application Support/Argo/state.json` | the open messages and what you addressed |
| `~/Library/Application Support/Argo/connection.json` | the gateway address |
| `~/Library/Application Support/Argo/dev-login.json` | the gateway sign-in, default builds only |
| `~/Library/Application Support/Argo/avatars/` | profile photos |
| the macOS keychain, item "Argo — Slack sign-in" | the gateway sign-in, `--shared` builds only |
| the app's user defaults (`dev.argo.app`) | where the window sits |

The file formats are in [Data files](docs/Data%20files.md).

## Test

```sh
scripts/check.sh          # debug build and unit tests; prints one PASS or FAIL line
scripts/render-check.sh   # draws every window state offscreen and checks each image size
```

The tests use fictional data only. They never reach a real gateway, your sign-in or your data folder.

`argo-probe`, built next to the app in `.build/release/`, checks the gateway from the terminal. Run it without arguments for its commands.

## Docs

The `docs/` folder has one page for each system Argo depends on: the MCP gateway, Slack through the gateway, the Slack desktop app, the keychain and code signing, Claude Code's config, Argo's data files, the AppKit window and menu bar, SwiftUI rendering, and the Command Line Tools toolchain.

## License

MIT. See [LICENSE](LICENSE).
