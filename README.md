# Argo

Argo is a small macOS window that stays on top of your other windows. It lists every Slack message that mentions you and every direct message to you. Each message stays on the list until you mark it addressed. Argo reads Slack through your company's MCP gateway and never writes to Slack.

![The Argo window with four rows waiting: a group conversation, a mention in a channel, a mention in a thread and a direct message. All names are invented.](docs/images/argo-window.png)

## What you need

- A Mac with Apple silicon and macOS 14 or later. Argo is tested on macOS 26 only.
- The Xcode Command Line Tools, with Swift 6 or later (`xcode-select --install`). Xcode itself is not needed.
- An MCP gateway that reads Slack for you. "Which gateways work" below says what Argo expects of it.
- Optional: the Slack desktop app. With it, a click on a message opens the message in the app. Without it, the message opens in your browser.

## Which gateways work

An MCP gateway is a server that sits in front of several MCP servers (Slack, GitHub, a database and others). It gives you one address and one sign-in for all of them. Companies run one so that their AI tools reach internal systems through one address that the company controls.

Argo works with a gateway that does all of these:

- It speaks MCP over streamable HTTP at an `https` address. Plain `http` is accepted only on `localhost`.
- It signs you in with OAuth itself: dynamic client registration for a public client, PKCE, and a redirect to `http://127.0.0.1`.
- It runs in code mode. In code mode, the gateway does not list its servers' tools. It offers a few portal tools instead, and runs a short JavaScript function that calls the servers' tools. Argo needs the portal tools `portal_list_servers`, `portal_toggle_single_server` and `portal_codemode_execute`.
- Its Slack server has the id `slack-mcp` and offers the tools `slack_read_user_profile`, `slack_search_public_and_private` and `slack_search_users`.

Argo does not come with a gateway, and this page names no gateway product as tested. If your company runs a gateway, ask the team that runs it for its address. The exact tool names, arguments and answers are in [MCP gateway](docs/MCP%20gateway.md) and [Slack through the gateway](docs/Slack%20through%20the%20gateway.md).

Argo cannot connect to Slack's own MCP server directly. That server accepts only registered Slack apps with a fixed client id, listed in the Slack Marketplace or internal to one workspace. Argo registers a new client each time you sign in, which Slack's server does not allow.

## Build

Clone this repository and build it:

```sh
git clone https://github.com/neaf/argo.git
cd argo
scripts/bundle.sh
```

The script builds `build/Argo.app` and prints where this build keeps your gateway sign-in:

- The default build is for your own Mac. It keeps the sign-in in a private file, `~/Library/Application Support/Argo/dev-login.json`. A rebuild never asks for keychain access.
- `scripts/bundle.sh --shared` makes a build that you give to other people. It keeps the sign-in in the macOS keychain.

The script signs the app. You do not need a certificate: without one, the script signs ad hoc. A `--shared` build signed ad hoc asks for keychain access again after every rebuild. To stop that, create a code-signing certificate once:

1. Open Keychain Access and choose Keychain Access > Certificate Assistant > Create a Certificate.
2. Enter the name `Argo Local Signing`, set Identity Type to Self Signed Root and Certificate Type to Code Signing, then click Create.

The script uses that certificate when your keychain has it. [Keychain and code signing](docs/Keychain%20and%20code%20signing.md) explains why.

## Run

```sh
open build/Argo.app
```

Argo shows its window at the top right of the screen and an item in the menu bar. Only one Argo runs at a time: a second launch shows the window of the first one.

To see the window on invented data, with no gateway and no sign-in:

```sh
open build/Argo.app --args --fake           # a busy list
open build/Argo.app --args --fake few       # also: empty, signedout
open build/Argo.app --args --fake setup     # the setup steps with scripted answers
```

A fake run writes only to its own temporary folder, and removes that folder when you quit it from its menu. It never changes the sign-in, the list or the window position of your real Argo.

## Connect a gateway

At the first launch, Argo shows its setup steps in the window:

1. Paste your gateway's address. If Claude Code on this Mac already uses a gateway, Argo shows that address under "Found in Claude Code"; click "Use" to take it.
2. Click "Sign in to Slack". Your browser opens the gateway's sign-in page. Sign in there.
3. If your browser then opens Slack's approval page, allow the gateway to use Slack for you. Argo checks every few seconds until Slack answers.
4. Argo shows who you are signed in as, and how many conversations, mentions and thread messages from the last 24 hours wait for you. The "Launch at Login" box is ticked; clear it if Argo must not start when you log in. Click "Next".
5. Argo shows a short tour of its controls. Click "Show my list". From then on, Argo checks Slack every minute.

A `--shared` build asks once to use its keychain item "Argo — Slack sign-in". Choose "Always Allow".

Each row has two buttons on its right: "Open in Slack" and "Mark addressed". "Mark addressed" removes the row from the list; Command-Z brings it back.

To use another gateway later, choose "Change Connection…" in the menu of Argo's menu-bar item (right-click or Option-click the item). A new gateway or another Slack user starts a new list. Argo moves the old list to a file named `state.set-aside-<unix time>.json` in its data folder, and keeps it there.

## What Argo reads and stores

Argo only reads Slack. It never sends, reacts or marks anything as read. Every script it sends to the gateway must pass a check that allows only Slack's read and search tools.

To suggest an address, Argo reads the MCP server entries in Claude Code's config files (`~/.claude.json` and each project's `.mcp.json`). It never reads their headers or environment values. [Claude Code config](docs/Claude%20Code%20config.md) has the details.

Argo keeps its data on your Mac. Its data folder is `~/Library/Application Support/Argo/`.

| Where | What |
|---|---|
| `state.json` in the data folder | the messages on the list and the ones you addressed |
| `connection.json` in the data folder | the gateway address |
| `dev-login.json` in the data folder | the gateway sign-in, default builds only |
| `avatars/` in the data folder | profile photos |
| the macOS keychain, item "Argo — Slack sign-in" | the gateway sign-in, `--shared` builds only |
| the user defaults of `dev.argo.app` (Argo's bundle id) | where the window sits |

The file formats are in [Data files](docs/Data%20files.md).

## Test

```sh
scripts/check.sh          # debug build and unit tests; prints one PASS or FAIL line
scripts/render-check.sh   # draws every window state offscreen and checks each image size
```

`scripts/bundle.sh` also builds `argo-probe`, a terminal tool that checks the gateway path: sign-in, who you are, and a fetch of your messages. Run `.build/release/argo-probe` without a command to see its commands. It uses the gateway that setup saved, or the one you pass with `--gateway <address>`.

## Docs

- [Requirements](docs/requirements.md): what Argo does, rule by rule
- [Architecture](docs/architecture.md): the modules, how data flows and how the work is split across threads

One page for each system Argo depends on:

- [MCP gateway](docs/MCP%20gateway.md): portal tools, code mode, sign-in and transport
- [Slack through the gateway](docs/Slack%20through%20the%20gateway.md): the Slack tools, search and result formats
- [Slack desktop app](docs/Slack%20desktop%20app.md): opening a message in the app
- [Keychain and code signing](docs/Keychain%20and%20code%20signing.md): where the sign-in lives
- [Claude Code config](docs/Claude%20Code%20config.md): where address suggestions come from
- [Data files](docs/Data%20files.md): what Argo writes, and its formats
- [AppKit panel and menu bar](docs/AppKit%20panel%20and%20menu%20bar.md): the window and the menu-bar item
- [SwiftUI rendering](docs/SwiftUI%20rendering.md): layout, animation and offscreen rendering
- [Command Line Tools toolchain](docs/Command%20Line%20Tools%20toolchain.md): building without Xcode

## License

MIT. See [LICENSE](LICENSE).
