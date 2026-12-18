# Requirements

What Argo does: a macOS menu-bar app that keeps one floating list of the Slack messages waiting for the user (direct mentions, DMs and group DMs) until the user marks each one addressed. It reads Slack only through an MCP gateway with a code-mode portal.

Each requirement has an ID (`FR-<AREA>-NN`, `NFR-NN`, `CON-<SYSTEM>-NN`) that code reviews, tests and agents cite. `Code:` names where it is built. How the modules fit together: [architecture.md](architecture.md). Facts about external systems live in the topic docs linked under "Constraints from external systems".

Areas: GATE (gateway connection and sign-in), SETUP (guided setup and change of connection), SLACK (reading Slack), STATE (addressed state and the saved file), LIST (window content), WIN (panel, menu bar, app shell), BUILD (package and scripts), DEV (developer tools), PUB (public repository).

## GATE: gateway connection and sign-in

- FR-GATE-01: The gateway address is user data saved in `connection.json` next to the state file. No gateway address is compiled into the code.
  Code: `Sources/ArgoCore/Storage/ConnectionFile.swift`, `Sources/ArgoCore/Session/ConnectionManager.swift`
- FR-GATE-02: Address input accepts a bare host or a full URL, adds `https://`, trims whitespace and newlines, lowercases the host, drops the fragment, and rejects inner spaces, other schemes and hosts without a dot (except `localhost`).
  Code: `Sources/ArgoCore/Gateway/GatewayAddress.swift`
- FR-GATE-03: Plain `http` is accepted only for the host name `localhost` (not `127.0.0.1`). An address with user or password parts is rejected, so no secret is saved or shown.
  Code: `Sources/ArgoCore/Gateway/GatewayAddress.swift`
- FR-GATE-04: Before sign-in, Argo checks the address: an unauthenticated MCP `initialize` must answer 401 with a `Bearer` challenge, and protected-resource metadata must lead to authorization-server metadata with a registration endpoint. A bare host also tries `<origin>/mcp`. Results: ok(url), unreachable, not an MCP gateway. No answer after the 401 step counts as unreachable. The check's requests time out after 10 s.
  Code: `Sources/ArgoCore/Gateway/AddressCheck.swift`
- FR-GATE-05: Browser sign-in uses OAuth discovery (protected-resource metadata at `/.well-known/oauth-protected-resource<path>`, RFC 8414 metadata, fallback `/authorize` `/token` `/register` on the origin), dynamic client registration as a public client, PKCE S256, `state`, the `resource` parameter on authorize, token and refresh, and a loopback redirect `http://127.0.0.1:<random port>/callback`. One client registration per sign-in. The app opens the browser through the workspace and shows an alert with Copy Address when no browser opens; `argo-probe` opens it through `/usr/bin/open`.
  Code: `Sources/ArgoCore/Gateway/OAuthClient.swift`, `Sources/ArgoApp/Shell/BrowserOpener.swift`
- FR-GATE-06: The loopback listener accepts only a `/callback` request that carries the expected `state` and a `code` or an `error`. Any other request gets 404 and does not end the wait. A request line that arrives in pieces still counts. The browser page says "signed in" only on success and states the failure otherwise.
  Code: `Sources/ArgoCore/Gateway/LoopbackServer.swift`
- FR-GATE-07: Sign-in times out after 300 s and can be cancelled at every step without hanging. Cancel before the token is saved leaves the stored login untouched. The listener start finishes on every listener state, and a cancel that races the wait still ends it. Discovery, registration and token requests time out after 30 s.
  Code: `Sources/ArgoCore/Gateway/OAuthClient.swift`, `Sources/ArgoCore/Gateway/LoopbackServer.swift`, `Sources/ArgoCore/Gateway/HTTP.swift`
- FR-GATE-08: Logins are stored per gateway endpoint (`Credentials.resource`). A login is used and its token sent only for the endpoint it was issued for; no login for this endpoint means "not signed in". A sign-in for a new endpoint never replaces the login of the active connection.
  Code: `Sources/ArgoCore/Login/LoginVault.swift`, `Sources/ArgoCore/Gateway/OAuthClient.swift`
- FR-GATE-09: Token use refreshes when the access token expires within 60 s and a refresh token exists. Concurrent refreshes share one request. A refresh that returns no new refresh token keeps the old one. Only an OAuth `invalid_grant` or `invalid_client` answer means signed out, and the login is deleted only if it still holds the refresh token that refresh used. A bare HTTP 401 from the token endpoint is a transient error. Sign-out during a refresh wins: the refresh does not recreate the login.
  Code: `Sources/ArgoCore/Gateway/OAuthClient.swift`, `Sources/ArgoCore/Login/LoginVault.swift`
- FR-GATE-10: Logins are stored either in one Keychain generic password (service `dev.argo.gateway`, label "Argo — Slack sign-in", accessible after first unlock, this device only, also set on update) or, for builds chosen at build time, in a private file `~/Library/Application Support/Argo/dev-login.json` (folder 0700, file 0600, written via temp file and rename). Both hold one blob `{"version":1,"logins":{"<endpoint>":Credentials}}`. A single login written by older builds is read as one entry when it names its `resource`, and ignored otherwise. A newer blob version is never overwritten; a damaged blob is replaced by the next save, and deleting it removes the item. A file build never reads the Keychain.
  Code: `Sources/ArgoCore/Login/LoginVault.swift`, `Sources/ArgoCore/Login/KeychainBackend.swift`, `Sources/ArgoCore/Login/FileBackend.swift`, `Package.swift`
- FR-GATE-11: MCP over streamable HTTP: one `initialize` + `notifications/initialized` per session even when callers start at once; `Mcp-Session-Id` and `MCP-Protocol-Version` (`2025-06-18`, then the server's) headers; JSON or SSE replies (SSE read whole, `data:` lines, notifications skipped by id); on 401 one refresh and retry, a second 401 = signed out; on 404 with a session one re-initialize, also when it happens during initialize, and a second 404 drops the session; `tools/list` read across pages (at most 20); 90 s request timeout.
  Code: `Sources/ArgoCore/Gateway/MCPClient.swift`
- FR-GATE-12: After sign-in Argo confirms Slack: the gateway lists `portal_codemode_execute` and `portal_list_servers` and a `slack-mcp` server. A server read as off is toggled once. A toggle reply with an https link means Slack's own consent page is needed. A toggle without a link is followed by a re-read of the server list; a server still off means no Slack (setup shows it; polls back off).
  Code: `Sources/ArgoCore/Gateway/PortalTools.swift`, `Sources/ArgoCore/Slack/SlackAccess.swift`
- FR-GATE-13: The app opens the gateway sign-in in the browser by itself when there is no usable login, at most once per signed-out episode. Sign in in the banner and the menu stays for retries; a click while Slack's consent page is pending reopens that page. Sign Out ends the connection (FR-SETUP-14): it deletes this endpoint's login, the list and its photos, stops polling, and disables the automatic sign-in until the user clicks Sign in. A login that expires or fails to refresh is not Sign Out: the list stays and the next sign-in goes on with it. A session that knows it has no login never polls.
  Code: `Sources/ArgoCore/Session/ConnectionSession.swift`
- FR-GATE-14: Errors shown to the user are plain sentences per failure kind (unreachable, not an MCP gateway, no Slack, sign-in failed, sign-in closed or timed out, signed out, Slack unreachable, consent needed, file problems). Raw error dumps and server response bodies never reach the UI; `argo-probe -v` prints them.
  Code: `Sources/ArgoCore/Session/UserMessage.swift`, `Sources/ArgoCore/Gateway/HTTP.swift`
- FR-GATE-15: One install has exactly one active connection. Its login and its saved state belong to it (FR-GATE-08, FR-STATE-06).
  Code: `Sources/ArgoCore/Session/ConnectionManager.swift`

## SETUP: guided setup and change of connection

- FR-SETUP-01: With no saved connection, setup runs inside the floating window and ends as the list. No separate setup window.
  Code: `Sources/ArgoCore/Session/ConnectionManager.swift`, `Sources/ArgoApp/Views/SetupCard.swift`
- FR-SETUP-02: Setup asks one question: the company MCP gateway address. There is no option to connect to Slack directly and nothing about it is shown. No setup link or config file.
  Code: `Sources/ArgoApp/Views/SetupCard.swift`
- FR-SETUP-03: The address step shows how to find the address from Claude (Claude Code `claude mcp list` with Copy; Claude Desktop under Settings, Connectors) and up to 3 one-click suggestions read from `~/.claude.json` (`mcpServers`, `projects.<abs path>.mcpServers`) and `<project>/.mcp.json`: remote https entries only, no query, no user or password, deduped by host case and one trailing slash. Argo never runs `claude` and never keeps headers or env values.
  Code: `Sources/ArgoCore/ClaudeCode/ClaudeCodeConfig.swift`, `Sources/ArgoApp/Views/SetupParts.swift`
- FR-SETUP-04: Suggestions leave out `type: sse` entries (any letter case), since the address check speaks streamable HTTP only.
  Code: `Sources/ArgoCore/ClaudeCode/ClaudeCodeConfig.swift`
- FR-SETUP-05: Setup progress shows only what the person sees or does: Address checked, Sign in in your browser, Connect to Slack (saving the login and switching Slack on fold in here), Look back 24 hours. Stages: connect, checking, browser, saving, slack, approval, found; side states timedOut (browser sign-in), approvalTimedOut, noSlack, confirmNewList. Actions: Cancel, Open again, Check again, Start a new list, Change connection.
  Code: `Sources/ArgoCore/Session/SetupFlow.swift`
- FR-SETUP-06: Setup saves nothing itself. `connection.json` is written only after Slack answers, before the old list closes. A failed write shows "Argo can't save this connection." on the address step and the old list goes on untouched.
  Code: `Sources/ArgoCore/Session/ConnectionManager.swift`
- FR-SETUP-07: In a Keychain build, before macOS's Keychain prompt first appears, the window says in one line what Argo stores there and to choose Always Allow (a short pause so the person reads it). File builds skip the line and the pause.
  Code: `Sources/ArgoCore/Session/SetupFlow.swift`, `Sources/ArgoApp/Views/SetupParts.swift`
- FR-SETUP-08: When Slack's consent page appears, it is its own step, titled "One more page in your browser", saying Slack asks whether the MCP gateway may use Slack for the person and that Argo only reads. While it is open Argo polls the server list and whoami without toggling. After the 300 s wait the step times out; Check again asks Slack once more with the existing login and waits a fresh 300 s; it never starts a new sign-in.
  Code: `Sources/ArgoCore/Session/SetupFlow.swift`, `Sources/ArgoCore/Slack/SlackAccess.swift`
- FR-SETUP-09: Result step: "Signed in as <name>", through <host>, counts of conversations, mentions and in-thread mentions over the last 24 hours (dashes pulse while looking back), a Launch at Login box, Next. At first setup the box is ticked. During Change connection it starts from the current login-item state.
  Code: `Sources/ArgoApp/Views/SetupParts.swift`, `Sources/ArgoApp/Model/AppModel.swift`
- FR-SETUP-10: Change connection keeps the old list, connection and login running until the new connection is found. Cancel at any step of Change connection returns to the old list with its own login (at first setup Cancel goes back to the address). Once the new connection is found, the old list closes completely (polling, sign-in, photo work) after writing its last change, and never writes the state file again; the window's per-list state (pending undo, hint, arrival marks, unseen marks, last check, opened-empty) resets. Logins no list uses any more are deleted: the old endpoint's when the endpoint changed, and those setup made for other endpoints. A first-setup Cancel deletes nothing.
  Code: `Sources/ArgoCore/Session/ConnectionManager.swift`, `Sources/ArgoCore/Session/ConnectionSession.swift`, `Sources/ArgoCore/Presentation/ListPresenter.swift`
- FR-SETUP-11: A setup that signed in but did not finish pre-fills the address from a stored login that has no connection at next open, also under the "can't read its saved connection" line. An unreadable `connection.json` is kept as it is until setup saves a new one.
  Code: `Sources/ArgoCore/Session/ConnectionManager.swift`, `Sources/ArgoCore/Session/SetupFlow.swift`
- FR-SETUP-12: The address field takes paste, copy, cut, select all, undo and redo although the accessory app has no Edit menu.
  Code: `Sources/ArgoApp/Shell/ArgoPanel.swift`
- FR-SETUP-13: Tips card after setup and from "Show Tips" in the menu: five tips on one card with thin lines to the real controls (header fold, menu-bar click to fold or open, Option- or right-click for the menu, drawn on a sketched menu-bar corner, "Click a row" to open it in Slack, its line ending on the row's message part, and Mark addressed, its line ending on the row's Mark addressed cell). It uses the first real row, or a sample row when the list is empty. "Show my list" closes it. After setup it carries the step strip in its done state.
  Code: `Sources/ArgoApp/Views/TipsCard.swift`
- FR-SETUP-14: A connection ends when Change connection switches to another gateway or another Slack user, when setup or the first poll finds a saved list of another owner (endpoint or Slack user), or when the user chooses Sign Out. Then Argo deletes that connection's saved list (`state.json`), its photo cache (photos and `index.json`) and its login (another endpoint's login; on the same endpoint the login is the new user's and stays), and the new connection starts a fresh list. Nothing is set aside: `state.set-aside-*.json` files an older Argo left in the data folder are deleted at launch. `connection.json` stays. When the list that ends has rows, Argo asks first: setup's confirmNewList in Change connection (an unknown user id compares endpoints only), an alert for Sign Out ("Sign out and delete your list?", Sign Out or Cancel). Cancel keeps everything. A login that expires or fails to refresh ends nothing.
  Code: `Sources/ArgoCore/Session/ConnectionManager.swift`, `Sources/ArgoCore/Session/ConnectionSession.swift`, `Sources/ArgoCore/Storage/StateFile.swift`, `Sources/ArgoCore/Storage/AvatarCache.swift`, `Sources/ArgoCore/Model/SlackQuery.swift`, `Sources/ArgoApp/Shell/StatusItem.swift`, `Sources/ArgoApp/AppDelegate.swift`

## SLACK: reading Slack through the gateway

- FR-SLACK-01: Argo is read-only. It reaches Slack only through `portal_codemode_execute`, one `codemode.slack_mcp_slack_(read|search)_<tool>(args)` call per script (or a batch of up to 4 calls of one tool with `Promise.allSettled`). Every script passes a validator before sending; anything that could reach a write tool is refused.
  Code: `Sources/ArgoCore/Slack/CodeMode.swift`, `Sources/ArgoCore/Slack/SlackReader.swift`
- FR-SLACK-02: Who am I: `slack_read_user_profile {response_format: detailed}`; id from `User ID:`, name from Display Name, then Real Name, Username, else the id.
  Code: `Sources/ArgoCore/Slack/SlackParser.swift`
- FR-SLACK-03: Scope: every message that mentions the user directly and every DM or group DM sent to the user. `@here`, `@channel` and `@everyone` broadcasts are not fetched. Mentions query: keyword `<@selfId>`. DM query: `channel_types: "im,mpim"`, `filters: "-from:<@selfId>"`, `include_bots: false`. Both: `after`, sort by timestamp ascending, detailed response, `limit`, `cursor`.
  Code: `Sources/ArgoCore/Slack/SlackRules.swift`
- FR-SLACK-04: Item rules: own messages dropped; a DM or group DM is a `#mpdm-` channel, `Channel: DM` or any participants line; group DM when more than one other participant or a channel id not starting `D`; thread mention when the permalink's `thread_ts` differs from `ts`; a thread parent (`thread_ts == ts`) is a channel mention. Argo never scores, triages or hides by importance.
  Code: `Sources/ArgoCore/Slack/SlackRules.swift`
- FR-SLACK-05: Bot-flagged DMs (Slackbot, app DMs, reminders) are shown like any other DM.
  Code: `Sources/ArgoCore/Slack/SlackRules.swift`
- FR-SLACK-06: Results page until no cursor or 10 pages per query per poll. On a `--- TRUNCATED ---` answer the page size halves (minimum 2) and the page is retried; a page cut at size 2 fails that poll. The smaller size applies to that read only; the next read starts at the full size (20).
  Code: `Sources/ArgoCore/Slack/SlackReader.swift`
- FR-SLACK-07: No message is lost. Each query keeps its own watermark. A query that read all its hits advances to the poll's start time; a query that hit the page cap advances only to the newest hit it read and continues from there on the next poll. Each poll asks from watermark minus 120 s and dedupes by id. A quiet period does not re-fetch days of hits.
  Code: `Sources/ArgoCore/List/PollPlan.swift`, `Sources/ArgoCore/Session/ConnectionSession.swift`
- FR-SLACK-08: First run looks back 24 hours.
  Code: `Sources/ArgoCore/List/PollPlan.swift`
- FR-SLACK-09: Check Slack every 60 s. After consecutive failures wait 2, 4, 8 minutes, capped at 15.
  Code: `Sources/ArgoCore/List/PollPlan.swift`
- FR-SLACK-10: Not built: mentions of user groups the user belongs to. The gateway offers no tool for group membership; see [Slack through the gateway](Slack%20through%20the%20gateway.md) "User groups". No code or hooks exist for it.
- FR-SLACK-11: Photos: for the last message's author, and for a group DM one other participant. Looked up with `slack_search_users` (`<@U…>` in both `keywords` and `natural_language_query`), 4 per execute, at most 5 executes per refresh; the photo comes from the result block whose `User ID:` matches exactly. The Slack-hosted URL is resized to `_72` and downloaded without a token (20 s timeout). Non-Slack hosts (Gravatar) mean no photo. Cached in `Argo/avatars/<id>.<ext>` + `index.json`, looked up again after 24 h or when the file is missing; 403/404/410 cache "no photo". Only ids matching `U[A-Z0-9]+` and not starting `U00` are looked up. A rejected or failed lookup is retried at the next refresh, never cached as "no photo".
  Code: `Sources/ArgoCore/Slack/AvatarLookup.swift`, `Sources/ArgoCore/Storage/AvatarCache.swift`, `Sources/ArgoCore/Session/ConnectionSession.swift`
- FR-SLACK-12: Open in Slack opens the Slack desktop app on the message: `slack://channel?team=<T…>&id=<channel>&message=<ts>[&thread_ts=]` when Slack is installed and the team id is known; the https permalink otherwise. The team id comes from Slack desktop's `root-state.json` (workspace whose domain matches the permalink host, or the only one) and is stored in state. The file is read once per session, also when missing; while no team id is known each poll matches the bytes read against new permalinks.
  Code: `Sources/ArgoCore/SlackDesktop/SlackDesktop.swift`, `Sources/ArgoCore/Session/ConnectionSession.swift`, `Sources/ArgoApp/Shell/SlackOpener.swift`
- FR-SLACK-13: Knowledge of the gateway's text formats (search markdown, cursor sentence, profile text, server list lines, truncation marker) lives in one parser and is tested against fictional fixtures in the real format. A cursor is read from the quoted form first; an unquoted all-lowercase word is no cursor.
  Code: `Sources/ArgoCore/Slack/SlackParser.swift`, `Sources/ArgoCore/Gateway/PortalTools.swift`, `Tests/ArgoCoreTests/Fixtures/`

## STATE: addressed state and the saved file

- FR-STATE-01: An item leaves the list only when the user marks it addressed in Argo. Replying, reacting or reading in Slack does not clear it. Open items never age out.
  Code: `Sources/ArgoCore/List/ListState.swift`
- FR-STATE-02: Mentions are one row per message and addressed per message id. DMs and group DMs are one row per conversation, addressed up to a message ts; only a later message brings the conversation back, with a count of messages waiting since then. Rows are ordered by (date, ts), oldest first.
  Code: `Sources/ArgoCore/List/ListState.swift`, `Sources/ArgoCore/Model/DisplayRow.swift`, `Sources/ArgoCore/Model/Item.swift`
- FR-STATE-03: Undo restores the last addressed action only, from the hint's Undo or ⌘Z, and only on the list it was made on. Undo lives in memory and does not survive a restart.
  Code: `Sources/ArgoCore/List/ListState.swift`, `Sources/ArgoCore/Presentation/ListPresenter.swift`, `Sources/ArgoApp/Shell/ArgoPanel.swift`
- FR-STATE-04: State is saved in `~/Library/Application Support/Argo/state.json` (version 3, dates as unix seconds, pretty, sorted keys, atomic write). A version 2 file is read and rewritten as version 3. A file with no version, version 1, or one that cannot be decoded moves to `state.unreadable-<unix>.json`, never deleted. A newer version, or a file that exists but cannot be read, is left untouched and saving stops for the run. Save and load problems show as a sentence in the window's banner; Slack's lamp and last check in the status strip stay as they are.
  Code: `Sources/ArgoCore/Storage/StateFile.swift`, `Sources/ArgoCore/Session/ConnectionSession.swift`
- FR-STATE-05: Addressed ids and DM points older than the oldest watermark minus 7 days are pruned on every poll.
  Code: `Sources/ArgoCore/List/ListState.swift`
- FR-STATE-06: Saved state is bound to its connection: it records the gateway endpoint and the Slack user id (`owner`). Whoami runs on the first poll of each session and after every sign-in. State for another endpoint or user is never merged into, filtered with, or shown for the current one; it is deleted (FR-SETUP-14).
  Code: `Sources/ArgoCore/List/ListState.swift`, `Sources/ArgoCore/Storage/StateFile.swift`, `Sources/ArgoCore/Session/ConnectionSession.swift`
- FR-STATE-07: Messages already in the list keep their captured text when edited or deleted in Slack.
  Code: `Sources/ArgoCore/List/ListState.swift`
- FR-STATE-09: Only one live Argo process runs per user. A second live launch tells the first to show its window open and exits. Of two that start at once, the one launched first (then the lower process id) stays. Renders, the storage check and fake runs skip the check.
  Code: `Sources/ArgoApp/Shell/SingleInstance.swift`, `Sources/ArgoCore/Session/LaunchMode.swift`

## LIST: window content

- FR-LIST-01: One list, oldest waiting first. No tabs, type bar, filters or order toggle. The expanded header shows no count; the folded bar shows the total.
  Code: `Sources/ArgoApp/Views/HeaderBar.swift`, `Sources/ArgoApp/Views/ItemList.swift`
- FR-LIST-02: A row shows a 36 pt photo (group DM: two 24 pt faces on the diagonal, the front face 12 pt down and right, latest sender in front; photo, else initials), the name (group: first names joined), the age only (no clock time), a type chip DM / CH / TH (group DMs count as DM), where it was, "N msgs" when more than one, a two-line preview (group: "First: " prefix, left out when the preview is empty), the first code block as a two-line snippet, and one button, Mark addressed. A click anywhere on the message part of the row (photo, names, chip, preview, empty space), also the window's first click, opens it in Slack; Mark addressed never also opens Slack. Mark addressed is a cell at the row's right edge: 40 pt wide, the row's full height, behind a 1 pt line, its check on the name line's middle, where the name and the age share their baseline. The pointer stays the arrow. No selection state, no row keyboard navigation, no coloured left edge.
  Code: `Sources/ArgoApp/Views/ItemRow.swift`, `Sources/ArgoApp/Views/RowAvatar.swift`, `Sources/ArgoCore/Presentation/RowLabels.swift`
- FR-LIST-03: Slack markup in the preview: code blocks cut out (first kept as the snippet), `<@U|name>`, `<#C|name>`, `<!subteam^S|@handle>` and `<url|label>` resolved, `*bold*` stripped (not inside inline code or `<…>` tokens), HTML entities decoded (`&lt; &gt; &amp; &quot; &#39;`), whitespace collapsed; mentions (also `<!here>`, `<!channel>`, `<!everyone>`) and resolved names bold and kept whole when multi-word; inline code in mono. `<!date^…|fallback>` shows its fallback text, not a mention. An email address is not bolded as a mention. Message text containing private-use characters renders correctly. Each message is parsed once, not per frame or re-render.
  Code: `Sources/ArgoCore/Presentation/TextPreview.swift`
- FR-LIST-04: Status strip with three cells: lamp + Connected / Checking / Signed out / No link; Checked or Last check time; age of the oldest item or "none". After a row action, for 6 s ("Back in the list": 2.6 s), the first two cells merge into the message ("Marked addressed: <name>" / "Back in the list: <name>") and the third becomes Undo ⌘Z (empty for "Back in the list"). A click on a row with no Slack link shows "This message has no Slack link" in the strip for 2.6 s, with the last cell empty. Cross-fade 0.15 s, instant under Reduce Motion. The strip and the window height never change for the hint.
  Code: `Sources/ArgoApp/Views/StatusStrip.swift`, `Sources/ArgoCore/Presentation/ListPresenter.swift`
- FR-LIST-05: When the source is not OK or has a problem, a red banner under the header shows "Signed out of Slack.", the error or the file problem, "The list below is from the last check." when rows exist, and Sign in when sign-in is possible. Rows dim to 0.62 while the list is stale.
  Code: `Sources/ArgoApp/Views/ArgoRoot.swift`, `Sources/ArgoApp/Views/ItemRow.swift`
- FR-LIST-06: Empty list opened by hand shows the empty note: no text, one row's height, three dots centred in it like an ellipsis (4 pt dots, 4 pt gaps), a little darker than the panel and gently pressed in (darkest at the top, a faint lighter edge 1 px below). No motion. VoiceOver reads it as one element, "Nothing to address" (or "Not watching yet" when signed out).
  Code: `Sources/ArgoApp/Views/ArgoRoot.swift`, `Sources/ArgoApp/Views/Theme.swift`
- FR-LIST-07: When unseen arrivals sit outside the viewport, a "N new below" (or "N new above") line shows at that edge; a click scrolls to it in 0.35 s. Rows that come into view, also by a viewport size change, are marked seen.
  Code: `Sources/ArgoApp/Views/ItemList.swift`, `Sources/ArgoCore/Presentation/ListPresenter.swift`
- FR-LIST-08: Arrival: a new row slides in (opacity + 4 pt), a faint white wash over the whole row, the Mark addressed cell included, holds 2.5 s and fades by 5 s, a "New" tag fades out at 4-5 s. A conversation row that gets a new message replays the wash and tag. Each arrival's marks last 5 s from its own time, also when another arrival comes in meanwhile. Under Reduce Motion both drop at 5 s without animation.
  Code: `Sources/ArgoCore/Presentation/ListPresenter.swift`, `Sources/ArgoApp/Views/ItemRow.swift`
- FR-LIST-09: Removal fades the row out and the panel height glides with `Motion.rowChange` (0.22 s).
  Code: `Sources/ArgoApp/Model/Motion.swift`, `Sources/ArgoApp/Shell/PanelHeightAnimator.swift`
- FR-LIST-10: Sightline mark: four viewfinder corners, a filled white diamond while something waits, an empty frame when nothing does; arrival plays once (frame 1.2→1 in 1.1 s, diamond fades in 0.9 s). The menu bar uses a template variant. One diamond geometry for both. Never circles or eyes.
  Code: `Sources/ArgoApp/Views/Glyphs.swift`
- FR-LIST-11: Look: single dark theme, system sans and mono, real photos, type colours DM #6CC4F0, CH #F0E442, TH #F29A2E, calm padding.
  Code: `Sources/ArgoApp/Views/Theme.swift`
- FR-LIST-12: Reduce Motion is honoured by every animation: row settle, Sightline, hint fade, folded-bar hover, scroll to new, new-line transition, the result step's pulsing dash.
  Code: `Sources/ArgoApp/Views/`, `Sources/ArgoApp/Model/Motion.swift`
- FR-LIST-13: Rows read as one VoiceOver element with a label; its default action is Open in Slack, and Open in Slack and Mark addressed are named actions. The Mark addressed cell is a button, "Mark addressed: <name>", that Tab reaches when keyboard navigation is on in macOS; Tab does not stop on rows. Header and folded bar are buttons with labels.
  Code: `Sources/ArgoApp/Views/ItemRow.swift`, `Sources/ArgoApp/Views/HeaderBar.swift`
- FR-LIST-14: Age labels refresh every 30 s.
  Code: `Sources/ArgoApp/Model/AppModel.swift`
- FR-LIST-15: The row's spacing, on a 4 pt unit: padding 12 at the top and bottom, 14 at the left (the window's edge line); 12 between the photo and the text, and between the text and the cell's line. Name line 16, gap 4, details line 16 (the chip is 16 tall). 8 to the preview, preview lines 18. 8 to the code snippet, snippet lines 16, inset 4 at the top and bottom and 8 at the sides, its line included. The age sits on the name's baseline.
  Code: `Sources/ArgoApp/Views/ItemRow.swift`, `Sources/ArgoApp/Views/Theme.swift`
- FR-LIST-16: The pointer on the message part lights it in the hover colour; a press darkens it to the header colour. The pointer on the Mark addressed cell lights it in the tile colour; a press turns it white with a green check. Only one part lights at a time.
  Code: `Sources/ArgoApp/Views/ItemRow.swift`

## WIN: panel, menu bar and app shell

- FR-WIN-01: Accessory app: no Dock icon, no app menu bar.
  Code: `Sources/ArgoApp/main.swift`, `Resources/Info.plist`
- FR-WIN-02: One floating, non-activating, borderless, transparent, always-on-top panel on all Spaces and over full-screen apps, dark appearance, no system show/hide animation. The pointer never falls through the window's transparent pixels while it redraws.
  Code: `Sources/ArgoApp/Shell/ArgoPanel.swift`
- FR-WIN-03: The panel hugs its content and keeps its top-right corner fixed in every state (open, folded, setup, tips), from the first frame on.
  Code: `Sources/ArgoApp/Shell/ArgoPanel.swift`, `Sources/ArgoCore/Presentation/WindowRules.swift`
- FR-WIN-04: The first click on the panel acts even when Argo is not active.
  Code: `Sources/ArgoApp/Shell/ArgoPanel.swift`
- FR-WIN-05: Default place: top-right of the menu-bar screen's visible frame, 14 pt in, 12 pt down. Dragging the header or the folded bar moves the panel; a movement under 3 pt is a click. The top-right point is saved (UserDefaults `panelAnchor`; fake runs keep it in memory), clamped to the screen under the pointer; a saved place on a gone screen falls back to the default; screen changes re-dock. A cancelled press does not leave a stale drag start.
  Code: `Sources/ArgoCore/Presentation/WindowRules.swift`, `Sources/ArgoApp/Shell/PanelPlacement.swift`, `Sources/ArgoApp/Views/HeaderBar.swift`
- FR-WIN-06: Max list height = max(160, min(0.6 × visible screen height, 540, space below the anchor − 110)). Setup and tips cards scroll past max(160, space below the anchor − 80).
  Code: `Sources/ArgoCore/Presentation/WindowRules.swift`, `Sources/ArgoApp/Views/ArgoRoot.swift`
- FR-WIN-07: Panel height glides frame by frame with row changes (arrival, mark addressed, undo) and never clips the bottom; fold, unfold and Reduce Motion resize at once.
  Code: `Sources/ArgoApp/Shell/PanelHeightAnimator.swift`, `Sources/ArgoApp/Views/ArgoRoot.swift`
- FR-WIN-08: Header click folds to a bar of the header's height (mark + count badge, red lamp when signed out or Slack unreachable). Nothing to address = the same bar dimmed (half opacity, no shadow, empty frame + hollow 0, 85% on hover with a "Nothing to address" tooltip); a click opens the empty note. A file problem keeps the window open on its banner. The window shows its shadow otherwise, changed together with the frame.
  Code: `Sources/ArgoCore/Presentation/ListPresenter.swift`, `Sources/ArgoApp/Views/HeaderBar.swift`, `Sources/ArgoApp/AppDelegate.swift`
- FR-WIN-09: Menu-bar item: Sightline template image and the count, tooltip "Argo: N to address" / "Argo: nothing to address". A plain click (acting on mouse-down) toggles: hidden → shown open; folded or quiet → open; open → folded. Right-click, Option-click or Control-click opens the menu.
  Code: `Sources/ArgoApp/Shell/StatusItem.swift`, `Sources/ArgoCore/Presentation/WindowRules.swift`
- FR-WIN-10: Menu: connection line "host, as name" (hidden in setup); status summary or "Setting up Argo"; Hide/Show Argo; Show Tips, Sign in to Slack… when possible, Change Connection…, Sign Out when signed in (asks first while rows wait, FR-SETUP-14) (these four not during setup); Launch at Login with a check mark that shows the real state, also right after launch and while the menu is open; Quit Argo (⌘Q).
  Code: `Sources/ArgoApp/Shell/StatusItem.swift`
- FR-WIN-11: Launch at Login uses `SMAppService.mainApp`. Its status is read, and register and unregister run, off the main thread, at launch and when the menu closes; changes run one after another; a failure shows an alert. Fake runs keep the choice in memory.
  Code: `Sources/ArgoApp/Shell/LoginItem.swift`
- FR-WIN-12: Start-up: a saved connection starts the list (saved rows show at once, then polling); none starts setup. Quit waits for the list's last save and started login deletes, at most 5 s, then exits.
  Code: `Sources/ArgoCore/Session/ConnectionManager.swift`, `Sources/ArgoApp/AppDelegate.swift`

## BUILD: package and scripts

- FR-BUILD-01: Swift package built with Command Line Tools only (no Xcode): library target `ArgoCore`, app target `ArgoApp` (product `Argo`), CLI `argo-probe`, unit tests `ArgoCoreTests` with swift-testing and fixtures. Swift 6 language mode. No library product.
  Code: `Package.swift`
- FR-BUILD-02: `scripts/check.sh` first refuses tests that name the real login, Keychain, data folder, home folder or browser (sandbox guard), then runs debug build and tests, prints one PASS/FAIL line with failing test names, logs to `.build/`, exits 0 only on PASS, and also works when the swift-testing plugin folder is absent.
  Code: `scripts/check.sh`
- FR-BUILD-03: `scripts/bundle.sh [--shared] [-v] [--out <dir>]` builds release, assembles `build/Argo.app`, signs with the "Argo Local Signing" identity when present (else ad hoc), and signs `argo-probe` with identifier `dev.argo.probe`. The default build keeps logins in the private file; `--shared` uses the Keychain. One switch, `ARGO_LOGIN_STORAGE` (`file` | `keychain`; unset: file for debug, Keychain for release), sets the storage in `Package.swift`. The script proves each binary's storage by running it with `--login-storage`, reports any signing failure (also of the probe), keeps the previous app until the new one is signed, and gives a clear error when a binary is missing. `--out <dir>` builds in its own scratch folder, signs ad hoc, and leaves `build/` and the probes alone.
  Code: `scripts/bundle.sh`, `Package.swift`
- FR-BUILD-04: Info.plist: LSUIElement, bundle id `dev.argo.app`, executable Argo, version (the MCP client version matches it), minimum macOS equal to Package.swift's. Bundle id and probe id stay stable, as Keychain access depends on them.
  Code: `Resources/Info.plist`, `Sources/ArgoCore/Gateway/MCPClient.swift`
- FR-BUILD-05: `scripts/render-check.sh [--update]` renders every window state from a `--out` bundle and compares each PNG's name and pixel size with `Tests/render-sizes.txt`; it prints "render OK <n> states" or the differences.
  Code: `scripts/render-check.sh`, `Tests/render-sizes.txt`

## DEV: developer tools

- FR-DEV-01: `argo-probe` checks the gateway path from the terminal: `login`, `logout`, `whoami`, `fetch [--since <unix ts>]` (per query "all read" or "stopped at the page cap" and the newest hit), `tools <search script>` (code-mode catalogue search), `read <slack tool> '<json>'` (through the read-only validator), `--gateway <address>`, `--login-storage`, `-v` (items, and the server's text on an error). Endpoint from `connection.json` unless `--gateway`. Never prints tokens itself. It uses the same per-endpoint vault, so its login never replaces the app's login for another endpoint.
  Code: `Sources/argo-probe/main.swift`
- FR-DEV-02: `--fake [busy|few|empty|signedout]` runs the window on fictional data (arrivals every 30 s, 8 s when empty) through a connection manager with a temporary connection file and an in-memory vault. It never touches the login, state or connection files, Launch at Login or the saved window place; the temporary folder is removed at quit.
  Code: `Sources/ArgoApp/Dev/FakeSource.swift`, `Sources/ArgoApp/Dev/FakeSetup.swift`, `Sources/ArgoCore/Session/LaunchMode.swift`
- FR-DEV-03: `--fake setup [none]` walks setup with scripted answers keyed by address words (typo, notmcp, closed, noslack) and a temporary connection file. Change Connection… in a fake list reaches the confirm step.
  Code: `Sources/ArgoApp/Dev/FakeSetup.swift`
- FR-DEV-04: `--render-png <dir>` renders the named window states offscreen to PNG and exits; the offscreen path draws plain views where AppKit-backed ones cannot render. Without a folder it prints `usage: Argo --render-png <folder>` and exits with status 2.
  Code: `Sources/ArgoApp/Dev/RenderCommand.swift`, `Sources/ArgoCore/Session/LaunchMode.swift`

## PUB: public repository

- FR-PUB-01: The published history holds no company names, internal hosts or URLs, Slack ids, people's names, tokens or personal paths.
- FR-PUB-02: No company-specific string anywhere in the tree, docs, comments, fixtures or test data: no company or team names, gateway hosts, Slack user, team or channel ids, people's names or personal paths. Examples use fictional data (`example.com`, `example-org.slack.com`, `*.example`).
  Code: `Tests/ArgoCoreTests/Fixtures/`, `Sources/ArgoApp/Dev/`
- FR-PUB-03: The README serves outsiders: what Argo is, requirements (macOS version, Command Line Tools), build, run, test, and what kind of gateway works (an MCP gateway with a code-mode portal, OAuth dynamic registration and a Slack server).
  Code: `README.md`
- FR-PUB-04: Docs and code comments read without company context: no private requirement ids, no dated history, no internal people; comments cite `docs/` sections.
- FR-PUB-05: The repository carries an MIT `LICENSE`.
  Code: `LICENSE`
- FR-PUB-06: Internal-only material stays out of the tree: no window-server benches, no design prototypes, no private notes.
- FR-PUB-07: User-visible strings suit any user: the Info.plist copyright names the MIT License; build messages speak of "builds you give to others".
  Code: `Resources/Info.plist`, `scripts/bundle.sh`

## Non-functional

- NFR-01: Platform: macOS 14 or later as declared (`Package.swift`, `Resources/Info.plist`); built and run on macOS 26 with Swift 6 on arm64. Running on macOS 14-25 is `unverified` (check: launch the bundle on a macOS 14 machine).
- NFR-02: Toolchain: Command Line Tools only. No SwiftUI macro plugin (no `@State`; a `ViewState` alias stands in), swift-testing needs the plugin path flag, scripts run on `/bin/bash` 3.2. See [Command Line Tools toolchain](Command%20Line%20Tools%20toolchain.md).
- NFR-03: The main thread never waits on the network, the Keychain, the login-item service or file writes. Network work runs in actors off the UI; `SMAppService` reads and changes run off main; Keychain and login-file reads block only the vault actor.
- NFR-04: Interaction latency: the menu-bar item acts on mouse-down; show and hide take under 10 ms; the first click on the panel acts.
- NFR-05: Soft real-time path: the panel height glide runs once per display frame on the main thread (display link). Nothing heavy runs on main during it; message text is parsed once per message, not per frame or per parent re-render.
- NFR-06: Per-poll cost: at most 2 queries × 10 pages and at most 5 photo executes of 4 lookups each. A poll finishes well within the 60 s interval.
- NFR-07: List size: smooth with up to about 200 rows in a plain stack (rows are per DM conversation, so bot DMs do not multiply rows). Larger lists are `unverified`.
- NFR-08: Security: tokens are never printed or logged by Argo; the Keychain item is this-device-only; the login file is 0600 in a 0700 folder; a token goes only to its own gateway (FR-GATE-08); Slack access is read-only (FR-SLACK-01); addresses with credentials are not saved (FR-GATE-03).
- NFR-09: Privacy: Claude Code config is read only for MCP server URLs; headers and env values are never kept or shown; `claude` is never run. Reading project folders under Desktop, Documents or Downloads may trigger a macOS folder-access prompt: `unverified` (see [Claude Code config](Claude%20Code%20config.md) "Folder access prompts").
- NFR-10: Start-up: the saved list shows before the first poll answers. Start-up time is not measured.
- NFR-11: Testability: core logic (rules, parser, list state, poll plan, setup stages, connection switch, address parsing, script validator, text preview, window rules, launch modes) is tested in `ArgoCoreTests` without network, Keychain, home folder or UI. `scripts/check.sh` runs in about 10 s.

## Constraints from external systems

Each fact lives in one topic doc, with its source and, where open, the word `unverified` and its check.

| IDs | External system | Topic doc |
|---|---|---|
| CON-GW-01..08 | Portal tools, OAuth discovery and registration, loopback redirect, Slack consent toggle, execute truncation (about 8k tokens), 4 parallel calls per execute, MCP protocol version and session expiry | [MCP gateway](MCP%20gateway.md) |
| CON-SLACK-01..06, 08 | Search arguments (`<@U…>` dropped in `filters`), bot hits, result format, group DMs, profile photos, timestamps, why Slack's own MCP server cannot be used directly | [Slack through the gateway](Slack%20through%20the%20gateway.md) |
| CON-SLACK-07 | `root-state.json` and the `slack://` link | [Slack desktop app](Slack%20desktop%20app.md) |
| CON-MAC-01 | Keychain access tied to the signing identity; prompt after every ad hoc rebuild | [Keychain and code signing](Keychain%20and%20code%20signing.md) |
| CON-MAC-02..05, 10 | Command-click, menu attachment, no Edit menu, slow login-item status, pointer fall-through, slow hide, timers under a background shell | [AppKit panel and menu bar](AppKit%20panel%20and%20menu%20bar.md) |
| CON-MAC-06..08 | `ImageRenderer` limits, late list frame, `onPreferenceChange` isolation | [SwiftUI rendering](SwiftUI%20rendering.md) |
| CON-MAC-09 | Macro plugins, release compiler crash, bash 3.2 | [Command Line Tools toolchain](Command%20Line%20Tools%20toolchain.md) |
| CON-CC-01 | `~/.claude.json` and `.mcp.json` server entries | [Claude Code config](Claude%20Code%20config.md) |
| (file formats) | `state.json`, `connection.json`, avatars, window position | [Data files](Data%20files.md) |

## Not part of Argo

- FR-GATE-16 (migrating a login from before guided setup into `connection.json`) and FR-STATE-08 (migrating the first state file format): not supported. Such files are ignored or moved aside as unreadable.
- FR-DEV-05 (window-server benches) and FR-DEV-06 (design prototypes): not in the tree.
- A "Slack directly" connection; a separate setup window; a setup link or config file for sharing.
- A separate undo toast over the list; a quiet mark at the screen edge as the empty state.
- An order toggle or newest-first option; per-type tabs, bar or filters; an "N to address" header count.
- Row selection, focus border and row keyboard keys.
- Fetching `@here` / `@channel` broadcasts; an "Earlier" section for aging items.
- Notarization, a Developer ID signature and an app icon.
