# Argo

Argo is a small macOS window, always on top, that lists every Slack mention and direct message to you until you mark it addressed.

![The Argo window with four rows waiting: a group conversation, a mention in a channel, a mention in a thread and a direct message. All names are invented.](docs/images/argo-window.png)

## Install

1. If your Mac has no Command Line Tools yet, install them:

   ```sh
   xcode-select --install
   ```

2. Get the code and build the app. The build ends with the path of the app, `…/argo/build/Argo.app`.

   ```sh
   git clone https://github.com/neaf/argo.git
   cd argo
   scripts/bundle.sh
   ```

3. Copy the app into your Applications folder:

   ```sh
   mkdir -p ~/Applications
   ditto build/Argo.app ~/Applications/Argo.app
   ```

4. Open it:

   ```sh
   open ~/Applications/Argo.app
   ```

   Argo's window shows at the top right of the screen, and an item shows in the menu bar.

To update Argo later, run `git pull` and steps 2 to 4 again.

## First run

The window shows the setup card "Argo keeps a list of what waits for you in Slack".

1. Under "Your MCP gateway", paste your gateway's address, for example `https://mcp-gateway.example.com/mcp`. If Claude Code on this Mac already uses a gateway, its address shows under "Found in Claude Code": click "Use".
2. Click "Sign in to Slack". Your browser opens the gateway's sign-in page. Sign in there.
3. If the card says "One more page in your browser", allow your MCP gateway to use Slack on Slack's page. Argo checks again every few seconds.
4. The card says "Signed in as" your name, and counts what waits for you from the last 24 hours. "Launch at Login" is ticked; clear it if Argo must not start when you log in. Click "Next".
5. Read the short tour, then click "Show my list". From now on, Argo checks Slack every minute.

Click a row to open it in Slack. The check at the row's right edge marks it addressed. To use another gateway, right-click or Option-click the menu-bar item and choose "Change Connection…".

Argo only reads Slack. It never sends, reacts or marks anything as read.

## What you need

- A Mac with Apple silicon and macOS 14 or later. Argo is tested on macOS 26 only.
- The Xcode Command Line Tools with Swift 6 or later. Xcode itself is not needed.
- An MCP gateway that gives you Slack. A gateway is a server that offers several MCP servers at one address with one sign-in. Argo does not come with one: ask the team that runs yours for its address. [MCP gateway](docs/MCP%20gateway.md) says what Argo expects of the gateway.

## More

- [Keychain and code signing](docs/Keychain%20and%20code%20signing.md): where your sign-in is kept, `scripts/bundle.sh --shared` for a build you give to others, and the signing certificate that stops repeated keychain prompts
- [Data files](docs/Data%20files.md): what Argo stores on your Mac
- [Claude Code config](docs/Claude%20Code%20config.md): where the suggested gateway addresses come from
- [Command Line Tools toolchain](docs/Command%20Line%20Tools%20toolchain.md): tests, the window on invented data (`--fake`) and the `argo-probe` terminal tool
- [Requirements](docs/requirements.md) and [architecture](docs/architecture.md): what Argo does, rule by rule, and how the code is split
- Other topics: [Slack through the gateway](docs/Slack%20through%20the%20gateway.md), [Slack desktop app](docs/Slack%20desktop%20app.md), [AppKit panel and menu bar](docs/AppKit%20panel%20and%20menu%20bar.md), [SwiftUI rendering](docs/SwiftUI%20rendering.md)

## License

MIT. See [LICENSE](LICENSE).
