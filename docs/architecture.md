# Architecture

How Argo is built: its modules, how data moves between them, which thread runs what, and the interfaces between them. What Argo must do, with requirement IDs: [requirements.md](requirements.md). Each external system's quirks are in the topic doc its adapter links to.

The package has four targets:

- `ArgoCore` (library target, no product): all logic and every adapter that needs no AppKit.
- `ArgoApp` (executable product `Argo`): the AppKit shell and the SwiftUI views.
- `argo-probe` (executable): the terminal check of the gateway path.
- `ArgoCoreTests`: swift-testing tests and fixtures.

Modules are folders inside those targets. Everything testable lives in `ArgoCore`, so there is no app test target.

## Overview

```
                         ArgoApp (main thread)
  +---------------------------------------------------------------------+
  |  AppDelegate (composition root, reads LaunchMode first)              |
  |    |-- Shell: ArgoPanel, PanelPlacement, PanelHeightAnimator,        |
  |    |          StatusItem + menu, LoginItem, SingleInstance,          |
  |    |          BrowserOpener, SlackOpener                             |
  |    |-- AppModel (@Observable) --- Views (SwiftUI)                    |
  |    |      ListPresenter value, PreviewCache, one scheduler task      |
  |    |-- Dev: FakeSource, FakeSetup, RenderCommand  (only via LaunchMode)
  +------|--------------------------------------------------------------+
         | ListSource (snapshot + actions)      SetupFlow (snapshot + actions)
  +------v--------------------------------------------------------------+
  |  ArgoCore                                                            |
  |  Session:  ConnectionManager --owns--> ManagedSession (active list)  |
  |            SetupFlow --candidate Gateway--> connect via manager      |
  |            LiveSetupBackend, UserMessage, LaunchMode                 |
  |  Pure:     Model, ListState + PollPlan, TextPreview + RowLabels,     |
  |            ListPresenter, WindowRules                                |
  |  Adapters: Gateway (MCP gateway, OAuth, loopback) -> MCP gateway.md  |
  |            Login (Keychain / private file)  -> Keychain and code signing.md
  |            Slack (code mode, parser, reader) -> Slack through the gateway.md
  |            SlackDesktop (root-state, slack://) -> Slack desktop app.md
  |            ClaudeCode (config suggestions)   -> Claude Code config.md
  |            Storage (state, connection, avatars) -> Data files.md
  +----------------------------------------------------------------------+
  argo-probe -> Gateway, Login, Slack, Storage (ConnectionFile, ArgoPaths)
```

Dependency rule: pure modules import Foundation only (`WindowRules` also imports CoreGraphics for its geometry types, see [Command Line Tools toolchain](Command%20Line%20Tools%20toolchain.md) "Release compiler") and touch no file, network, Keychain or clock (time is a parameter). Adapters never import AppKit. Session depends on pure modules and adapters. `ArgoApp` depends on `ArgoCore` only. Dev files are reached only from `AppDelegate`'s launch-mode switch.

## Modules

### ArgoCore, pure

1. **Model** (`Sources/ArgoCore/Model/`): value types. `Item` (channelId, channelName, ts, threadTs, kind, authorId, authorName, participants, participantIds, date, text, permalink; `listOrder` by date then ts), `ItemKind`, `DisplayRow` (DM conversations per channel, mentions per message, oldest waiting first), `DisplayKind`, `SlackQuery {mentions, dms}`, `ConnectionOwner {endpoint, userId}` with `accepts(_:)`, `QueryRead`.
2. **ListState** (`Sources/ArgoCore/List/`): what is open and what was addressed. `ListState`: owner, openItems, addressed ids, DM addressed points, one watermark per query, selfName, teamId (`selfId` is `owner.userId`). Merge, mark addressed (row), restore (undo), prune (oldest watermark minus 7 days); version 3 coding. `PollPlan`: the `after` value per query (watermark minus 120 s; first run now minus 24 h minus 120 s), how a watermark advances (read all its hits: to the poll's start time; hit the 10-page cap: to the newest hit read), interval 60 s and backoff (2, 4, 8 min, cap 15).
3. **TextPreview** (`Sources/ArgoCore/Presentation/TextPreview.swift`, `RowLabels.swift`): Slack markup to a `MessagePreview` made of runs (`plain`, `mention`, `code`) plus the first code block as snippet; `PreviewCache` keyed by message id. `RowLabels`: names, first names, initials, chip codes, where-text, ages. No SwiftUI: the views style the runs.
4. **ListPresenter** (`Sources/ArgoCore/Presentation/ListPresenter.swift`): window state as a value with time as input. Arrivals per row with their own 5 s deadline and a generation that bumps for an updated conversation; unseen list; hint (message, undo target with the source id it belongs to, 6 s or 2.6 s, 0.15 s fade); fold, quiet, opened-empty, dimmed empty bar (all require no file problem); last check; `reset()` when the source changes; `nextDeadline`.
5. **WindowRules** (`Sources/ArgoCore/Presentation/WindowRules.swift`, `KeptListHeight.swift`). `KeptListHeight`: the list's last measured height and the rows it was measured for; after the list emptied, other rows start at no height. WindowRules: default anchor (14 pt in, 12 pt down on the menu-bar screen), screen under a point, clamp, dock (saved anchor or default), max list height `max(160, min(0.6 h, 540, space below − 110))`, max card height `max(160, space below − 80)`, top-right-anchored frame, click-or-drag threshold 3 pt, menu-bar click decision (right/Option/Control = menu; hidden = show; folded or quiet = open; open = fold).

### ArgoCore, adapters (one topic doc each)

6. **Gateway** (`Sources/ArgoCore/Gateway/`), doc [MCP gateway](MCP%20gateway.md): `HTTPTransport`, `URLSessionTransport`, `RequestTimeout` (address check 10 s, OAuth 30 s, MCP 90 s, photo download 20 s) and the one `URLRequest.gateway` builder, `GatewayError` (`description` without server text, `detail` with it), `JSONValue`, `GatewayAddress.parse`, `AddressCheck.check`, `OAuthClient` (discovery, dynamic registration, PKCE S256, state, `resource` everywhere, loopback redirect, 300 s sign-in timeout, cancel safe, refresh coalescing, only `invalid_grant`/`invalid_client` sign out, sign-out wins over an in-flight refresh), `LoopbackServer` (only `/callback` with the expected `state` and a `code` or `error` ends the wait; others get 404; page text matches the outcome), `MCPClient` (one coalesced initialize, session and version headers, JSON or SSE, 401 refresh once, 404 re-initialize once also during initialize, all `tools/list` pages up to 20), `PortalTools` (tool names, server list parse, toggle, consent link), `Gateway` (endpoint + vault + `auth` + `mcp` for one endpoint).
7. **Login** (`Sources/ArgoCore/Login/`), doc [Keychain and code signing](Keychain%20and%20code%20signing.md): `Credentials` (with `resource`), `LoginError`, `LoginVault` actor (logins keyed by `endpoint.absoluteString` in one blob `{"version":1,"logins":{…}}`; reads an older single login that names its `resource` as one entry; per-endpoint generation so a refresh that finishes after `delete` does not write; no in-memory cache, so a probe login shows in the running app). Backends behind `LoginBackend`: `KeychainBackend` (generic password, service `dev.argo.gateway`, label "Argo — Slack sign-in", after first unlock this device only), `FileBackend` (`dev-login.json`, folder 0700, file 0600, temp file then rename), `MemoryBackend` (address check's throwaway client, tests, fake runs). `LoginStorage.kind` is fixed at build time and `LoginStorage.vault(paths:)` is the only builder of a `KeychainBackend`.
8. **Slack** (`Sources/ArgoCore/Slack/`), doc [Slack through the gateway](Slack%20through%20the%20gateway.md): `CodeMode` (script builders and the read-only validator), `SlackParser` (the only code that knows the text formats), `SlackRules` (hit to item, query arguments), `AvatarLookup` (lookup scripts, `photo(URL) | none | failed`, `_72` sizing), `SlackReader` actor (whoami, `read(query, selfId, after) -> QueryRead` with paging up to 10 pages and a page size per read that halves on truncation down to 2, photo lookups 4 per execute, a shared one-time Slack-server check), `SlackAccess` (after sign-in: required portal tools and `slack-mcp`; toggle once; a link means consent; no link means re-read the list and require on; while consent is open: list + profile, never toggle), `SlackError` (`forbiddenCode`, `slackAuthorization(URL)`, `noSlackServer`), `ItemFetching` (the reader's `read`, stubbed in tests).
9. **SlackDesktop** (`Sources/ArgoCore/SlackDesktop/`), doc [Slack desktop app](Slack%20desktop%20app.md): `root-state.json` path from a home folder, team id (domain match or only workspace), `slack://channel?team&id&message[&thread_ts]` or the https permalink.
10. **ClaudeCode** (`Sources/ArgoCore/ClaudeCode/`), doc [Claude Code config](Claude%20Code%20config.md): `ClaudeCodeConfig.suggestions(home:limit:)`: up to 3 remote https addresses from `~/.claude.json` and project `.mcp.json`; no `sse`, query or userinfo; deduped; never runs `claude`, never keeps headers or env.
11. **Storage** (`Sources/ArgoCore/Storage/`), doc [Data files](Data%20files.md): `ArgoPaths` (folder, state, connection, dev login, avatars; `ArgoPaths.live()` only in the composition roots), `StateFile` actor (load for an owner, save, delete, revoke; `removeSetAsideFiles(in:)` for the launch cleanup), `ConnectionFile` and `Connection.gateway(URL)` (JSON key `companyGateway`, so saved files decode; a file that exists but cannot be read throws and is never overwritten by a load), `AvatarCache` actor (index + images, `removeAll()` when the connection ends, 24 h refresh, 403/404/410 = no photo, `failed` retried next refresh, at most 5 batches per refresh). State file: version 3 with `owner` and `watermarks`; version 2 is read and converted (both watermarks = its watermark, owner endpoint = the current connection, user id = its `selfId`); no version or version 1 or undecodable moves to `state.unreadable-<unix>.json`; another owner's file is deleted (`otherOwner`); a newer version or an unreadable path makes the file read-only for the run.

### ArgoCore, session

12. **Session** (`Sources/ArgoCore/Session/`): runs the current connection and setup.
    - `ListSource` (main actor): `snapshot: SourceSnapshot`, `onChange`, `markAddressed(rowId)`, `undoLastAddressed()`, `signIn()`, `signOut()`. `ManagedSession` adds `owner`, `start()`, `close() async`. `SourceSnapshot`: rows, status (`SourceStatus.ok(lastCheck) | signedOut | error(UserMessage)`), canSignIn, selfName, teamId, lastCheck, photos (`Photo.file(URL) | sample | none`), problem (`UserMessage?`, file problems).
    - `ConnectionSession` (main actor, a `ManagedSession`): owns one endpoint's `Gateway`, `SlackReader`, `StateFile`, `AvatarCache`, poll loop, login check, sign-in, sign-out, photo and save tasks, and the once-per-session `root-state.json` read. Loads saved rows before the first poll. Runs whoami on the first poll and after every sign-in; the connection ends (FR-SETUP-14) when the load finds another owner's file, whoami answers another user id than the state owner, or the user signs out: the session deletes `state.json` (after the save in flight), the photo cache (after the photo work in flight) and the login that no longer belongs (Sign Out: its own; another endpoint's file: that endpoint's vault entry), and starts a fresh list. A login that expires ends nothing. Saves run one at a time, latest wins. `close()` cancels and awaits every task, writes the last pending save, then revokes the state file, so a closed session never writes or calls back; later callers wait for the same close. Automatic sign-in once per signed-out episode; never polls while it knows it has no login.
    - `ConnectionManager` (main actor): the single owner of the current connection (see Data flow). Built with a `ConnectionFile`, the vault, a setup-backend factory and a session factory, so fake runs and tests swap both. `shutdown()` closes setup and session for quit and awaits started login deletes.
    - `SetupFlow` (main actor) over the `SetupBackend` protocol: the setup stage machine (connect, checking, browser, saving, slack, approval, timedOut, approvalTimedOut, noSlack, confirmNewList, found), progress lines and step strip. It saves nothing: once Slack answers it calls the manager's `connect` closure, which returns `connected`, `confirmFirst(openCount:oldHost:)` or `failed(UserMessage)`. `close() async` cancels and awaits its step.
    - `LiveSetupBackend` (actor): the real `SetupBackend` over a vault, a home folder, a transport and an opener, all passed in; keeps one candidate `Gateway` and `SlackReader` per endpoint and hands the candidate to the new list (its MCP session carries on).
    - `UserMessage`: one plain sentence per failure kind; maps poll and sign-in errors.
    - `LaunchMode.parse(arguments)`: `loginStorage`, `renderPNG(dir:)`, `usage(message:)`, `fake(Scenario)`, `fakeSetup(found:)`, `live`, in that precedence; `checksSingleInstance` only for `live`. `InstanceRule.yields(_:to:)` decides which of two running Argo processes stays.

### ArgoApp

13. **Shell** (`Sources/ArgoApp/Shell/`), doc [AppKit panel and menu bar](AppKit%20panel%20and%20menu%20bar.md): the AppKit adapter. `ArgoPanel` (floating, non-activating, borderless, clear, all Spaces, full-screen auxiliary, dark, `animationBehavior = .none`, `ignoresMouseEvents = false`, first mouse through `FirstMouseHostingView`, top-right anchored frame, edit keys and ⌘Z), `PanelPlacement` and `PanelDrag` (dock, drag through `WindowRules`, `panelAnchor` in UserDefaults or in memory for fake runs, screen changes, list and card height limits), `PanelHeightAnimator` (display-link glide, one-frame lag on shrink), `StatusItem` (template Sightline + count, tooltip, mouse-down action, menu attached only while it opens, menu content), `LoginItem` (`SMAppService.mainApp` reads and changes off main, chained; menu item updated in place; `live: false` keeps the choice in memory), `BrowserOpener` (`NSWorkspace` open; alert with Copy Address when no browser opens), `SlackOpener` (Open in Slack), `SingleInstance` (another running `dev.argo.app` gets the distributed notification `<bundle id>.show` and this process exits).
    `AppDelegate` (`Sources/ArgoApp/AppDelegate.swift`) is the composition root: parses `LaunchMode`, claims the single instance when the mode checks it, builds `ArgoPaths.live()`, the vault and the live manager only in live mode (fake modes take `FakeSetup.manager(scenario:found:)`), wires model, panel and status item. Quit answers `.terminateLater`, awaits `ConnectionManager.shutdown()` with a 5 s cap, removes a fake run's folder, then replies.
14. **AppModel** (`Sources/ArgoApp/Model/AppModel.swift`, `Motion.swift`): `@Observable` glue. Holds the current `ListSource` and its snapshot, the `ListPresenter` value, the setup flow and its snapshot, tips state, the manager, the `LoginItem`, the launch-at-login choice (first setup: ticked; Change connection: the real state), the `PreviewCache` (filled when rows arrive), and one scheduler task that sleeps to `min(presenter.nextDeadline, next 30 s age tick)`. `use(_:)` bumps the source id, so the presenter resets. Renders build a presenter through its own calls and pass it in. `Motion` holds the animation curves and `Motion.reduced`, the one Reduce Motion read outside the views.
15. **Views** (`Sources/ArgoApp/Views/`), doc [SwiftUI rendering](SwiftUI%20rendering.md): all SwiftUI. `ArgoRoot.swift` (ArgoRoot, PanelFill, ArgoWindow, CardScroller, Rule, Banner, EmptyNote), `HeaderBar.swift` (HeaderBar, ClickOrDrag, Header, FoldedBar, ZeroBadge), `StatusStrip.swift` (readout and hint, UndoCell), `ItemList.swift` (plain VStack, seen marking on row-frame and viewport changes, "N new" lines), `ItemRow.swift` (keyed by row id; replays wash and tag on an arrival generation change; Chip, NewTag, Snippet), `RowAvatar.swift` (RowAvatar, Face, PhotoCache, Portrait, which draws `Photo.sample`), `Glyphs.swift` (one Sightline geometry for view and menu bar), `Theme.swift` (colours, fonts, geometry tokens incl. the button positions the tips card reads), `SetupCard.swift` and `SetupParts.swift` (setup card, address field, steps, confirm step, result step), `TipsCard.swift` (leader lines anchored on the real row's buttons via preferences). Views read Reduce Motion from the environment.
16. **Dev** (`Sources/ArgoApp/Dev/`): `FakeSource` (a `ManagedSession` on fictional data), `FakeSetup` (a `SetupBackend` with scripted answers, the fake manager over a temp folder and a memory vault, `removeRunFolder()`), `RenderCommand` (offscreen PNGs of every named state; plain views where AppKit-backed ones cannot render). Reached only from `LaunchMode`; never touches the real login, state or connection files.

### Other

17. **argo-probe** (`Sources/argo-probe/main.swift`): `login`, `logout`, `whoami`, `fetch [--since] [-v]`, `tools`, `read`, `--gateway`, `--login-storage`. Uses `LoginStorage.vault(paths:)` keyed by endpoint and `Gateway.openInBrowser`.
18. **Build** (`Package.swift`, `Resources/Info.plist`, `scripts/`), doc [Command Line Tools toolchain](Command%20Line%20Tools%20toolchain.md) "Build scripts": `ARGO_LOGIN_STORAGE` switch in `Package.swift`; `scripts/check.sh` (sandbox guard over `Tests/`, build, tests, one PASS/FAIL line); `scripts/bundle.sh [--shared] [-v] [--out <dir>]` (storage proven with `--login-storage`, signing errors reported, old app kept until the new one is signed; `--out` builds in its own scratch folder, signs ad hoc, leaves `build/` and the probes alone); `scripts/render-check.sh [--update]` (renders every state from a `--out` bundle and compares names and pixel sizes with `Tests/render-sizes.txt`).

## Data flow

1. Launch: `AppDelegate` parses `LaunchMode`. `loginStorage`, `renderPNG` and `usage` run and exit before any path, login or network object exists. `live` claims the single instance, then builds the live manager; `fake` and `fakeSetup` build the fake manager. Then `ConnectionManager.launch()`.
2. Launch with a saved connection: the manager starts a `ConnectionSession`, which loads `state.json` through `StateFile.load(owner:)` (off main), publishes saved rows, checks the vault for a login, then polls. No saved connection, or an unreadable `connection.json` (kept as it is): setup, pre-filled from a vault entry that has no connection.
3. Poll: for each `SlackQuery`, `PollPlan.after` gives the window; `SlackReader.read` pages, parses and maps hits to items; `PollPlan.advance` moves that query's watermark; `ListState.merge` adds new items; prune; team id from the `root-state.json` bytes read once; the new state goes to `StateFile.save` (off main, latest wins); the snapshot changes; photos refresh in the background through `SlackReader` and `AvatarCache`.
4. UI: `onChange` gives `AppModel` a new snapshot; `ListPresenter.apply` finds arrivals and updates; `PreviewCache` parses new message texts once; views render; `StatusItem` and `ArgoPanel` follow the model through observation.
5. Mark addressed and undo: `AppModel` calls the source, then the presenter shows the hint; undo applies only when the hint's source id is the current source.
6. Setup and Change connection: `SetupFlow` drives `LiveSetupBackend` through address check, browser sign-in (a vault entry for that endpoint), Slack access and whoami, while the current list keeps running. Then `connect`: when the current list has rows and the owner differs, the flow shows confirmNewList first; then the manager writes `connection.json` (a failure is shown and the old list goes on), closes the old session, starts the new one on the candidate `Gateway`, and deletes logins no list uses any more. The new session finds the old owner's `state.json` (at load for another endpoint, at its first whoami for another user) and deletes it with the photos. Cancel in Change connection discards the candidate and deletes the logins setup made for other endpoints.
7. Quit: `AppDelegate` awaits `ConnectionManager.shutdown()` (5 s cap), which closes setup without deleting its logins and closes the session after its last save.

## Concurrency model

- Main actor: AppKit, SwiftUI, `AppModel`, `ListPresenter` values, `ConnectionManager`, `ConnectionSession` (its state is a value; mutations are cheap), `SetupFlow`, `FakeSource`.
- Actors off main: `OAuthClient`, `MCPClient`, `LoginVault` (Keychain and login-file I/O block only it), `SlackReader` (network wait, parsing), `AvatarCache` (disk, downloads), `StateFile` (encode and atomic write), `LiveSetupBackend`.
- Detached utility tasks: the Claude Code config scan, `SMAppService.mainApp` reads and changes, the Slack desktop `root-state.json` read.
- Task ownership: every task is stored by its owner and cancelled by it. `ConnectionSession.close()` cancels and awaits its loop, login check, sign-in, sign-out, photo and save tasks. `SetupFlow` keeps its one step task and its suggestions task. `ConnectionManager` starts the flow's close when setup ends and deletes its logins once it has stopped. `AppModel` has one scheduler task, replaced when its wake time changes. `LoginItem` stores its read and change tasks; `AppDelegate` stores its quit tasks. The only unstored tasks are one-shot hops to the main actor: the observation re-arm in `AppDelegate.observeModel` and the alert of `BrowserOpener.open`.
- Coalescing: one initialize per MCP session, one refresh per endpoint, one Slack-server check per reader, one photo refresh at a time, one close per session.
- Swift 6 language mode. The `@unchecked Sendable` types are `LoopbackServer` and its one-shot box (all state on the listener's private queue), `MemoryBackend` (a lock) and the fake setup's call counter in `Dev/`.

### Real-time model

The panel height glide is the only soft real-time path: `PanelHeightAnimator` runs on a display link on the main thread, one step per display refresh. Nothing on main may block it: no network wait, no Keychain, no `SMAppService` call, no state encode or file write, no text parsing per frame or per parent re-render (previews are cached per message id). A shrinking panel waits one display frame so SwiftUI never clips the bottom ([SwiftUI rendering](SwiftUI%20rendering.md) "The list draws a frame late"). Fold, unfold and Reduce Motion resize at once.

## Interfaces between modules

```swift
// Model
public struct ConnectionOwner: Codable, Equatable, Sendable {
    public var endpoint: URL; public var userId: String?
    public func accepts(_ other: ConnectionOwner) -> Bool
}
public enum SlackQuery: String, Codable, CaseIterable, Sendable { case mentions, dms }
public struct QueryRead: Equatable, Sendable { public var items: [Item]; public var complete: Bool; public var newest: Date?; public var hits: Int; public var pages: Int }

// ListState
public struct ListState: Codable, Sendable, Equatable {
    public var owner: ConnectionOwner?
    public var watermarks: [SlackQuery: Date]
    public var rows: [DisplayRow] { get }
    public mutating func merge(_ fetched: [Item]) -> [Item]
    public mutating func markAddressed(_ rowId: DisplayRow.ID) -> AddressedAction?
    public mutating func restore(_ action: AddressedAction)
    public mutating func prune(keep: TimeInterval = 7 * 86400)
}
public enum PollPlan {
    public static func after(_ query: SlackQuery, watermarks: [SlackQuery: Date], now: Date) -> Int
    public static func advance(_ old: Date?, read: QueryRead, pollStart: Date) -> Date
    public static func delay(afterFailures failures: Int) -> TimeInterval
}

// Storage
public struct ArgoPaths: Sendable, Equatable { public var folder, state, connection, devLogin, avatars: URL; public static func live() -> ArgoPaths }
public enum StateLoad: Equatable, Sendable { case loaded(ListState), fresh, otherOwner(previous: ConnectionOwner?), unreadable(movedTo: URL), newerVersion(Int), failed(String) }
public actor StateFile {
    public func load(owner: ConnectionOwner) -> StateLoad
    public func save(_ state: ListState) throws      // StorageError.readOnly / .io
    public func delete() -> Bool
    public static func removeSetAsideFiles(in folder: URL) -> Int
    public func revoke()
}
public struct ConnectionFile: Sendable { public func load() throws -> Connection?; public func save(_ connection: Connection) throws }

// Login
public actor LoginVault {
    public init(backend: LoginBackend)
    public func load(_ endpoint: URL) throws -> Credentials?
    public func endpoints() throws -> [URL]
    public func save(_ credentials: Credentials) throws                         // keyed by credentials.resource
    public func save(_ credentials: Credentials, ifGeneration generation: Int) throws -> Bool
    public func delete(_ endpoint: URL) throws                                  // bumps that endpoint's generation
    public func generation(_ endpoint: URL) -> Int
}
public enum LoginStorage { public enum Kind: String { case file, keychain }; public static let kind: Kind; public static func vault(paths: ArgoPaths) -> LoginVault }

// Gateway
public struct Gateway: Sendable {
    public let endpoint: URL; public let vault: LoginVault; public let auth: OAuthClient; public let mcp: MCPClient
    public init(endpoint: URL, vault: LoginVault, transport: HTTPTransport = URLSessionTransport())
}
public enum AddressCheckResult: Equatable, Sendable { case ok(URL), unreachable, notMCP }
public protocol ToolCalling: Sendable { func callTool(_ name: String, arguments: [String: JSONValue]) async throws -> String }

// Slack
public protocol ItemFetching: Sendable { func read(_ query: SlackQuery, selfId: String, after: Int) async throws -> QueryRead }
public actor SlackReader {
    public init(tools: ToolCalling)
    public func whoami() async throws -> (id: String, name: String)
    public func read(_ query: SlackQuery, selfId: String, after: Int) async throws -> QueryRead
    public func avatars(_ ids: [String]) async throws -> [String: AvatarLookup.Result]   // photo(URL) | none | failed
    public func run(_ tool: String, _ arguments: [String: JSONValue]) async throws -> String  // argo-probe
}
public enum SlackAccessResult: Equatable, Sendable { case ready, noSlack, needsApproval(URL) }

// Session
@MainActor public protocol ListSource: AnyObject {
    var snapshot: SourceSnapshot { get }
    var onChange: (() -> Void)? { get set }
    func markAddressed(_ rowId: DisplayRow.ID)
    func undoLastAddressed()
    func signIn()
    func signOut()
}
@MainActor public protocol ManagedSession: ListSource {
    var owner: ConnectionOwner { get }
    func start()
    func close() async
}
public protocol SetupBackend: Sendable {
    func check(_ url: URL) async -> AddressCheckResult
    func signIn(_ endpoint: URL, beforeSave: @escaping @Sendable () async -> Void) async throws
    func slackAccess(_ endpoint: URL) async throws -> SlackAccessResult
    func slackAnswers(_ endpoint: URL) async -> Bool
    func whoami(_ endpoint: URL) async throws -> (id: String, name: String)
    func open(_ url: URL)
    func suggestions() async -> [URL]
    func gateway(_ endpoint: URL) async -> Gateway?
}
@MainActor public final class ConnectionManager {
    public typealias MakeSession = @MainActor (_ endpoint: URL, _ candidate: Gateway?) -> ManagedSession
    public init(connections: ConnectionFile, vault: LoginVault,
                makeBackend: @escaping @MainActor () -> SetupBackend, makeSession: @escaping MakeSession)
    public private(set) var session: ManagedSession?
    public private(set) var setup: SetupFlow?
    public var onSessionChange: (() -> Void)?
    public var onSetupChange: (() -> Void)?
    public func launch(); public func changeConnection(); public func cancelSetup(); public func finishSetup()
    public func shutdown() async
}

// Presentation
public struct ListPresenter: Equatable, Sendable {
    public mutating func apply(_ snapshot: SourceSnapshot, sourceId: Int, now: Date) -> Bool   // rows arrived
    public mutating func addressed(_ row: DisplayRow, now: Date)
    public mutating func undo(sourceId: Int, now: Date) -> DisplayRow.ID?
    public mutating func notice(_ message: String, now: Date)
    public mutating func fold(); public mutating func expand(); public mutating func unfold()
    public mutating func markSeen(_ ids: [DisplayRow.ID])
    public mutating func tick(now: Date); public mutating func reset()
    public func quiet(card: Bool) -> Bool; public func showsFoldedBar(card: Bool) -> Bool; public func showsEmptyBar(card: Bool) -> Bool
    public var nextDeadline: Date? { get }
}
public enum TextPreview { public static func parse(_ raw: String) -> MessagePreview }   // MessagePreview { runs: [Run], snippet: String? }
public enum LaunchMode { case renderPNG(dir: String), loginStorage, fake(Scenario), fakeSetup(found: Bool), usage(message: String), live
                         public static func parse(_ arguments: [String]) -> LaunchMode }
```

Exact names may change; the responsibilities and the direction of calls may not.

## Error handling

- Adapters throw typed errors: `GatewayError`, `SlackError`, `SlackFormatError`, `LoginError`, `StorageError`. Session maps each to a `UserMessage` (`UserMessage(pollError:host:)`, `UserMessage(signInError:host:)`). Views show only `UserMessage.text`.
- `UserMessage` cases (see `Sources/ArgoCore/Session/UserMessage.swift` for the sentences): `unreachable(host)`, `notMCP`, `noSlack`, `signedOut`, `slackUnreachable`, `browserWaiting`, `signInFailed`, `signInTimedOut` (also a closed sign-in page: the loopback cannot tell them apart), `consentNeeded`, `consentWaiting`, `saveFailed`, `loadFailed`, `newerVersion`, `unreadable`, `listReplaced`, `connectionUnreadable`, `connectionNotSaved`.
- Slack and network problems are `SourceStatus.error` (lamp, banner, backoff). State-file problems are `SourceSnapshot.problem`: they show in the banner and keep the window open, while the lamp and last check follow Slack.
- Raw server bodies never reach the UI: `GatewayError.description` holds no server text; `detail` does, and only `argo-probe -v` prints it.
- Signed out: only OAuth `invalid_grant` / `invalid_client`, or a second 401 after a refresh. A bare 401 from the token endpoint is transient and backs off ([MCP gateway](MCP%20gateway.md) "Signed out or not").
- File errors: state load and save, connection load and save, and login save failures are surfaced, never swallowed. The swallowed errors are the deletes when a connection ends: a failed login delete (the next sign-in replaces that login), a `state.json` that cannot be deleted (the new list's next save replaces it) and photo files that cannot be deleted.

## External-system adapters

| Adapter module | External system | Topic doc |
|---|---|---|
| Gateway | MCP code-mode gateway, its OAuth server, the browser loopback | [MCP gateway](MCP%20gateway.md) |
| Login | macOS Keychain, code signing identity, private login file | [Keychain and code signing](Keychain%20and%20code%20signing.md) |
| Slack | Slack's read tools through the gateway's code mode | [Slack through the gateway](Slack%20through%20the%20gateway.md) |
| SlackDesktop | Slack desktop app files and URL scheme | [Slack desktop app](Slack%20desktop%20app.md) |
| ClaudeCode | Claude Code config files | [Claude Code config](Claude%20Code%20config.md) |
| Storage | Argo's own data folder and formats | [Data files](Data%20files.md) |
| Shell | AppKit window server, status bar, login items, workspace | [AppKit panel and menu bar](AppKit%20panel%20and%20menu%20bar.md) |
| Views | SwiftUI rendering and layout | [SwiftUI rendering](SwiftUI%20rendering.md) |
| Build | Command Line Tools toolchain, bash 3.2, codesign | [Command Line Tools toolchain](Command%20Line%20Tools%20toolchain.md) |

## Requirement to module traceability

| Requirement | Module(s) |
|---|---|
| FR-GATE-01 | Storage (ConnectionFile), Session (ConnectionManager) |
| FR-GATE-02, 03, 04 | Gateway (GatewayAddress, AddressCheck) |
| FR-GATE-05, 06, 07 | Gateway (OAuthClient, LoopbackServer), Shell (BrowserOpener) |
| FR-GATE-08 | Login, Gateway |
| FR-GATE-09 | Gateway (OAuthClient), Login |
| FR-GATE-10 | Login, Build |
| FR-GATE-11 | Gateway (MCPClient) |
| FR-GATE-12 | Gateway (PortalTools), Slack (SlackAccess) |
| FR-GATE-13 | Session (ConnectionSession) |
| FR-GATE-14 | Session (UserMessage), Gateway (GatewayError) |
| FR-GATE-15 | Session (ConnectionManager) |
| FR-SETUP-01, 02 | Session (ConnectionManager), AppModel, Views (SetupCard) |
| FR-SETUP-03 | ClaudeCode, Views (SetupParts) |
| FR-SETUP-04 | ClaudeCode |
| FR-SETUP-05, 07, 08 | Session (SetupFlow), Slack (SlackAccess), Views |
| FR-SETUP-06 | Session (ConnectionManager) |
| FR-SETUP-09 | Session (SetupFlow), AppModel, Shell (LoginItem), Views |
| FR-SETUP-10 | Session (ConnectionManager, ConnectionSession), ListPresenter (reset) |
| FR-SETUP-11 | Session (ConnectionManager, SetupFlow), Login |
| FR-SETUP-12 | Shell (ArgoPanel) |
| FR-SETUP-13 | Views (TipsCard), AppModel |
| FR-SETUP-14 | Session (ConnectionManager, SetupFlow, ConnectionSession), Storage (StateFile, AvatarCache), Model (ConnectionOwner), Shell (StatusItem Sign Out confirm), AppDelegate (launch cleanup) |
| FR-SLACK-01..06, 13 | Slack |
| FR-SLACK-07, 08, 09 | ListState (PollPlan), Session (ConnectionSession) |
| FR-SLACK-10 | not built |
| FR-SLACK-11 | Slack (AvatarLookup, SlackReader), Storage (AvatarCache), Session (ConnectionSession) |
| FR-SLACK-12 | SlackDesktop, Session (ConnectionSession), Shell (SlackOpener) |
| FR-STATE-01, 02, 05, 07 | ListState, Model |
| FR-STATE-03 | ListState, Session (ConnectionSession), ListPresenter, Shell (ArgoPanel ⌘Z) |
| FR-STATE-04 | Storage (StateFile), Session (ConnectionSession), Views (Banner) |
| FR-STATE-06 | ListState, Storage (StateFile), Session (ConnectionSession, ConnectionManager) |
| FR-STATE-09 | Shell (SingleInstance), Session (LaunchMode, InstanceRule) |
| FR-LIST-01 | ListState (rows), Views |
| FR-LIST-02, 03 | TextPreview, RowLabels, AppModel (PreviewCache), Views (ItemRow, RowAvatar) |
| FR-LIST-04, 06 | ListPresenter, Views (StatusStrip, EmptyNote) |
| FR-LIST-05 | AppModel, Views (Banner) |
| FR-LIST-07, 08 | ListPresenter, Views (ItemList, ItemRow) |
| FR-LIST-09 | Views, AppModel (Motion), Shell (PanelHeightAnimator) |
| FR-LIST-10 | Views (Glyphs), Shell (StatusItem) |
| FR-LIST-11, 12, 13 | Views, AppModel (Motion) |
| FR-LIST-14 | AppModel (scheduler) |
| FR-WIN-01, 02, 04 | Shell |
| FR-WIN-03, 05, 06 | WindowRules, Shell (PanelPlacement), Views (HeaderBar, CardScroller) |
| FR-WIN-07 | Shell (PanelHeightAnimator), Views (PanelFill) |
| FR-WIN-08 | ListPresenter, Views, AppDelegate (shadow) |
| FR-WIN-09, 10, 11 | Shell (StatusItem, LoginItem), WindowRules |
| FR-WIN-12 | Session (ConnectionManager), AppDelegate |
| FR-BUILD-01..05 | Build |
| FR-DEV-01 | argo-probe |
| FR-DEV-02, 03, 04 | Dev, Session (LaunchMode) |
| FR-PUB-01..07 | repository rules; README, LICENSE, Info.plist, scripts, fixtures |
| NFR-01, 02 | Build |
| NFR-03, 05 | concurrency and real-time model |
| NFR-04 | Shell |
| NFR-06 | PollPlan, Slack |
| NFR-07 | Views (plain stack) |
| NFR-08 | Login, Gateway, Slack |
| NFR-09 | ClaudeCode |
| NFR-10 | Session (ConnectionSession) |
| NFR-11 | `Tests/ArgoCoreTests/` |
| CON-* | topic docs in `docs/` |
