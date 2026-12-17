# Data files

Everything Argo writes on the Mac. All files are JSON written atomically (a temporary file, then a rename), pretty-printed with sorted keys, dates as seconds since 1970 unless a section says otherwise.

| Path | Holds | Section |
|---|---|---|
| `~/Library/Application Support/Argo/state.json` | open messages and what was addressed | State |
| `~/Library/Application Support/Argo/connection.json` | the gateway address from setup | Connection |
| `~/Library/Application Support/Argo/dev-login.json` | the login, development builds only | [Keychain and code signing](Keychain%20and%20code%20signing.md) "The private login file" |
| `~/Library/Application Support/Argo/avatars/` | profile photos and `index.json` | Avatars |
| UserDefaults of `dev.argo.app`, key `panelAnchor` | where the window sits | Window position |

`--fake` and `--render-png` runs write nothing in the `Argo` folder. A `--fake` run still saves the window position when the window is dragged.

## State

`state.json`, version 2. Code: `Sources/ArgoCore/Store.swift` `ArgoState`, `Store`.

| Key | Type | Meaning |
|---|---|---|
| `version` | number | `2` |
| `openItems` | array of Item | messages waiting, oldest first |
| `addressed` | object: message id → date | mentions marked addressed, kept so a later read never brings them back |
| `dmAddressedUpTo` | object: channel id → ts string | per DM conversation, the newest message the person addressed; only a later message brings the conversation back |
| `watermark` | date | where the last complete read ended |
| `selfId`, `selfName` | string | the Slack user the state belongs to |
| `teamId` | string | Slack team id for `slack://` links ([Slack desktop app](Slack%20desktop%20app.md)) |

A message id is `<channel id>:<ts>`. Addressed ids and points older than the watermark minus 7 days are dropped.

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

A file with no `version` key is the first format; Argo converts it on load. A file that does not decode moves to `state.unreadable-<unix time>.json` in the same folder and Argo starts with an empty list; the file is never deleted.

## Connection

`connection.json` holds the gateway address. Code: `Sources/ArgoCore/Connection.swift` `Connection`, `ConnectionStore`.

```json
{
  "companyGateway" : {
    "_0" : "https:\/\/gateway.example\/mcp"
  }
}
```

The shape is Swift's synthesized `Codable` for an enum case with one unlabeled value: the case name as key, the value under `_0` ([SE-0295](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0295-codable-synthesis-for-enums-with-associated-values.md)). The URL is a string with escaped slashes, as `JSONEncoder` writes it. Source: a scripted encode of the same enum. `argo-probe` reads the same file.

## Avatars

`avatars/` holds `<user id>.<ext>` images (72 px Slack photos) and `index.json`. Code: `Sources/ArgoCore/AvatarCache.swift` `AvatarCache`. How photos are found: [Slack through the gateway](Slack%20through%20the%20gateway.md) "Profile photos".

`index.json` maps a user id to an entry:

| Key | Type | Meaning |
|---|---|---|
| `url` | string, optional | the sized photo URL; absent means "no photo" |
| `checked` | date | when it was last looked up |
| `file` | string, optional | the image's file name in `avatars/`, once downloaded |

An entry is looked up again after 24 hours, or when its file is gone. A download answering 403, 404 or 410 records "no photo". Only ids starting `U` are looked up, never `U00`.

## Window position

UserDefaults of `dev.argo.app`, key `panelAnchor`: an array of two numbers, the open window's top-right corner in screen coordinates (points, origin bottom-left). Saved at the end of a drag. A saved point on a screen that is gone falls back to the default: 14 pt in from the right and 12 pt below the top of the visible area of the screen with the menu bar. Code: `Sources/ArgoApp/AppDelegate.swift` `AppDelegate.savedAnchor`.
