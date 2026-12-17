# Slack desktop app

"Open in Slack" opens a message in the Slack desktop app when it can, else the message's https permalink in the browser. The desktop app lands on the message only when the link names the workspace's team id, and the gateway's results never give a team id. Argo reads it from the desktop app's own state file.

Code: `Sources/ArgoCore/SlackDesktop/SlackDesktop.swift` `SlackDesktop`; the app-side opener in `Sources/ArgoApp/Shell/SlackOpener.swift` `SlackOpener.open`.

## Team id from `root-state.json`

| Fact | Value | Source |
|---|---|---|
| File | `~/Library/Application Support/Slack/storage/root-state.json` | checked once on a Mac with Slack installed |
| Format | the desktop app's private JSON, no version field; it can change with any Slack release | |
| Keys read | `workspaces`, either an object of workspace entries or an array of them; each entry's `id` and `domain` | `SlackDesktop.teamId`; tests in `Tests/ArgoCoreTests/SlackDesktopTests.swift` |
| `id` | a team id starting `T`, or an Enterprise Grid id starting `E`; other entries are skipped | `SlackDesktop.teamId` |
| `domain` | the workspace subdomain: permalinks are `https://<domain>.slack.com/…` | `SlackDesktop.teamId` |

Which team id Argo picks: the workspace whose `<domain>.slack.com` matches the permalink's host, else the only workspace when there is one, else none. Argo reads the file once per connection, off the main thread, also when it is missing: a Mac without the desktop app is not asked again every poll. While it has no team id, it matches the file it read against each poll's permalinks, and keeps the id it finds in its state file ([Data files](Data%20files.md) "State"). Slack installed while Argo runs is seen at the next launch. Code: `Sources/ArgoCore/Session/ConnectionSession.swift` `ConnectionSession.resolveTeamId`; tests `TeamIdTests` in `Tests/ArgoCoreTests/SlackDesktopTests.swift`.

The shape is checked on one Slack version only; other versions are `unverified` (check: open `root-state.json` after a Slack update and look for `workspaces[].id` and `.domain`).

## The `slack://` link

| Parameter | Value |
|---|---|
| scheme and path | `slack://channel` |
| `team` | team id (`T…` or `E…`) |
| `id` | channel id (`C…`, `D…`, `G…`) |
| `message` | message ts, `seconds.microseconds` |
| `thread_ts` | the thread's ts, only for a reply in a thread |

Example: `slack://channel?team=T0EXAMPLE&id=C0EXAMPLE&message=1797243332.356739`.

### No team id

- Symptom: a `slack://channel?id=…&message=…` link brings Slack to the front but does not open the message.
- Cause: the desktop app needs the team id to find the workspace. Cause inside Slack unknown.
- Workaround: build the `slack://` link only with a team id and only when an app handles `slack://` (`NSWorkspace.urlForApplication(toOpen:)` on `slack://open`); else open the https permalink.
- Code: `SlackDesktop.url`; `Sources/ArgoApp/Shell/SlackOpener.swift` `SlackOpener.open`. Source: checked by hand with and without the team id.
