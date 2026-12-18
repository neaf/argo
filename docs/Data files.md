# Data files

Everything Argo writes on the Mac. All files are JSON written atomically (a temporary file, then a rename), pretty-printed with sorted keys, dates as seconds since 1970 unless a section says otherwise. `dev-login.json` is the exception: compact, sorted keys, dates as seconds since 2001 ([Keychain and code signing](Keychain%20and%20code%20signing.md) "Stored logins").

| Path | Holds | Section |
|---|---|---|
| `~/Library/Application Support/Argo/state.json` | open messages and what was addressed | State |
| `~/Library/Application Support/Argo/connection.json` | the gateway address from setup | Connection |
| `~/Library/Application Support/Argo/dev-login.json` | the gateway logins, one per endpoint, development builds only | [Keychain and code signing](Keychain%20and%20code%20signing.md) "The private login file" |
| `~/Library/Application Support/Argo/avatars/` | profile photos and `index.json` | Avatars |
| UserDefaults of `dev.argo.app`, key `panelAnchor` | where the window sits | Window position |

`--fake` and `--render-png` runs write nothing in the `Argo` folder, and a `--fake` run keeps the window position in memory only.

## State

`state.json`, version 3. Code: `Sources/ArgoCore/List/ListState.swift` `ListState` (the content), `Sources/ArgoCore/Storage/StateFile.swift` `StateFile` (reading and writing, off the main thread), `Sources/ArgoCore/Storage/ArgoPaths.swift` `ArgoPaths` (the folder).

| Key | Type | Meaning |
|---|---|---|
| `version` | number | `3` |
| `owner` | object: `endpoint` (string), `userId` (string, optional) | the gateway endpoint and the Slack user the list belongs to |
| `openItems` | array of Item | messages waiting, oldest first |
| `addressed` | object: message id → date | mentions marked addressed, kept so a later read never brings them back |
| `dmAddressedUpTo` | object: channel id → ts string | per DM conversation, the newest message the person addressed; only a later message brings the conversation back |
| `watermarks` | object: `mentions`, `dms` → date | per search, where its next read starts (minus 120 s) |
| `selfName` | string, optional | the Slack user's name, for the menu |
| `teamId` | string, optional | Slack team id for `slack://` links ([Slack desktop app](Slack%20desktop%20app.md)) |

A message id is `<channel id>:<ts>`. Addressed ids and points older than the oldest watermark minus 7 days are dropped; while no watermark exists yet, nothing is dropped.

A search that read all its hits moves its watermark to the time its poll started. A search that stopped at the 10-page cap moves it only to the newest hit it read, so the next poll continues from there. Code: `Sources/ArgoCore/List/PollPlan.swift` `PollPlan`.

The list belongs to one owner. A file whose `owner.endpoint` is not the current connection, or whose `owner.userId` is another Slack user than the one signed in, belongs to a connection that ended: Argo deletes it, with the photo cache (`avatars/`), and starts a new list. Sign Out ends the connection too: the login, `state.json` and `avatars/` are deleted, and the next sign-in starts a new list. A login that expires or fails to refresh ends nothing: the file stays and the next sign-in goes on with it. `connection.json` stays in every case. A file whose owner has no `userId` yet takes the first user that signs in.

Nothing is set aside. Older Argo versions moved another owner's file to `state.set-aside-<unix time>.json`; the app deletes every such file in the data folder at launch (`StateFile.removeSetAsideFiles(in:)`, called from `AppDelegate` in the live mode only).

Item:

| Key | Type | Meaning |
|---|---|---|
| `channelId` | string | `C…`, `D…` or `G…` |
| `channelName` | string, optional | `#name` for a channel, absent for a DM |
| `ts` | string | Slack message ts |
| `threadTs` | string, optional | the thread's ts, for a reply in a thread |
| `kind` | string | `dm`, `groupDM`, `channelMention`, `threadMention` |
| `authorId`, `authorName` | string | sender |
| `participants`, `participantIds` | arrays of strings | the other people in a group DM, same order; empty otherwise |
| `date` | date | from `ts` |
| `text` | string | the message in Slack markup |
| `permalink` | string, optional | the https permalink |

Older and newer files:

| File on disk | What Argo does |
|---|---|
| version 2 | reads it once: both watermarks take its single `watermark`, the owner is the current endpoint and its `selfId`; the next save writes version 3. Its other keys are as above, with `selfId` in place of `owner`; items may lack `participantIds` |
| no `version` key (the first format), or version 1 | not converted: moved to `state.unreadable-<unix time>.json` |
| version 4 or higher | left untouched; Argo keeps the list in memory, saves nothing and says so in the banner |
| does not decode | moved to `state.unreadable-<unix time>.json`; Argo starts with an empty list |
| cannot be read (for example no permission) | left untouched; Argo saves nothing and says so in the banner |

An unreadable file moved aside is never deleted, so a parse bug never loses the user's list. When the name is taken, `-2`, `-3`… is added before `.json`. A failed save shows and the list goes on in memory.

Where these show: every problem with the state file is one sentence in the window's banner (`UserMessage` in `Sources/ArgoCore/Session/UserMessage.swift`), kept apart from Slack's status, so the status strip's lamp and last check stay true. Lasting problems (a newer version, a file that cannot be read, a failed save) stay while they last; the notes that a file was moved aside or another owner's list was deleted show for 5 minutes. Tests: `SessionTests` in `Tests/ArgoCoreTests/SessionTests.swift`.

A replaced connection's session is closed before the next one reads the file: `ConnectionSession.close()` writes its last change, then refuses every later write. A second `close()` waits for the first. For quit, `ConnectionManager.shutdown()` closes setup and the list and returns once that last save and the login deletes already started are done; the app has to wait for it before it exits, or a row marked just before quitting comes back. Test: `shutdownFinishesThePendingSave` in `Tests/ArgoCoreTests/ConnectionManagerTests.swift`.

## Connection

`connection.json` holds the gateway address. Code: `Sources/ArgoCore/Storage/ConnectionFile.swift` `Connection`, `ConnectionFile`. Setup saves only an address that passed `Sources/ArgoCore/Gateway/GatewayAddress.swift` `GatewayAddress.parse` ([MCP gateway](MCP%20gateway.md) "Address rules"), so the file never holds a user or password part, and plain `http` only for `localhost`.

```json
{
  "companyGateway" : {
    "_0" : "https:\/\/gateway.example\/mcp"
  }
}
```

The shape is Swift's synthesized `Codable` for an enum case with one unlabeled value: the case's coding key as key, the value under `_0` ([SE-0295](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0295-codable-synthesis-for-enums-with-associated-values.md)). The Swift case is `Connection.gateway`; its `CodingKeys` keep the key `companyGateway` that files already saved carry, so they still read. The URL is a string with escaped slashes, as `JSONEncoder` writes it. Source: a scripted encode of the same enum. `argo-probe` reads the same file.

| File on disk | What Argo does |
|---|---|
| absent | first open: setup runs, its address filled in from a stored login when there is one |
| the shape above | starts the list on that gateway |
| cannot be read or does not decode | left as it is; setup runs and says "Argo can't read its saved connection."; the file is replaced only when setup saves a new connection. `argo-probe` stops with the error unless `--gateway` names an address |

Setup writes the file once Slack answers, before the old list stops. A write that fails shows "Argo can't save this connection." on the address step and the old list goes on as it was. Code: `Sources/ArgoCore/Session/ConnectionManager.swift` `ConnectionManager`; tests `ConnectionManagerTests` in `Tests/ArgoCoreTests/ConnectionManagerTests.swift`. The format is pinned by `Tests/ArgoCoreTests/FormatTests.swift`.

## Avatars

`avatars/` holds `<user id>.<ext>` images (72 px Slack photos) and `index.json`. The whole folder is deleted when its connection ends ("State"). Code: `Sources/ArgoCore/Storage/AvatarCache.swift` `AvatarCache`; tests `AvatarTests` in `Tests/ArgoCoreTests/SlackTests.swift`. How photos are found: [Slack through the gateway](Slack%20through%20the%20gateway.md) "Profile photos".

`index.json` maps a user id to an entry:

| Key | Type | Meaning |
|---|---|---|
| `url` | string, optional | the sized photo URL; absent means "no photo" |
| `checked` | date | when it was last looked up |
| `file` | string, optional | the image's file name in `avatars/`, once downloaded |

An entry is looked up again after 24 hours, or when its file is gone. A lookup that finds no Slack photo (a Gravatar default) or a download answering 403, 404 or 410 records "no photo". A lookup that fails (its call rejected, a rate limit, no answer, or the whole execute failing) changes nothing in the index, so that user is looked up again at the next refresh (the next poll). A download with any other status or a network error keeps the old entry too. Downloads time out after 20 s. Only ids of `U` and capital letters or digits are looked up, never `U00`: the id becomes the file name, and `state.json` can be edited by hand. A `file` name from `index.json` that holds a `/` counts as no file. At most 5 executes of 4 lookups per refresh.

## Window position

UserDefaults of `dev.argo.app`, key `panelAnchor`: an array of two numbers, the open window's top-right corner in screen coordinates (points, origin bottom-left). Saved at the end of a drag; fake runs keep it in memory and never read or write the key. A saved point on a screen that is gone falls back to the default: 14 pt in from the right and 12 pt below the top of the visible area of the screen with the menu bar. The screen frames and the clamp are `Sources/ArgoCore/Presentation/WindowRules.swift` `WindowRules.dock` ([AppKit panel and menu bar](AppKit%20panel%20and%20menu%20bar.md) "Panel setup"). Code: `Sources/ArgoApp/Shell/PanelPlacement.swift` `PanelPlacement`.
