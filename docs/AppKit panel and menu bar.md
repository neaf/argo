# AppKit panel and menu bar

Argo is an accessory app (`LSUIElement`): no Dock icon and no menu bar of its own. It shows one floating panel and one menu-bar item. This doc lists how both are set up and the AppKit behaviour that shaped them.

Code: `Sources/ArgoApp/Shell/` (`ArgoPanel.swift`, `PanelPlacement.swift`, `PanelHeightAnimator.swift`, `StatusItem.swift`, `LoginItem.swift`, `SingleInstance.swift`, `SlackOpener.swift`, `BrowserOpener.swift`), `Sources/ArgoApp/AppDelegate.swift` (builds them for the launch mode, `Sources/ArgoCore/Session/LaunchMode.swift`). The geometry and the menu-bar press are plain rules in `Sources/ArgoCore/Presentation/WindowRules.swift`, tested in `Tests/ArgoCoreTests/WindowRulesTests.swift`.

## Panel setup

| Setting | Value | Why |
|---|---|---|
| Class, style | `NSPanel`, `[.borderless, .nonactivatingPanel]` | clicking Argo does not take focus from the app in front |
| `isFloatingPanel`, `level` | `true`, `.floating` | stays above normal windows |
| `collectionBehavior` | `[.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]` | on every Space and over full-screen apps; not in the window cycle |
| `backgroundColor`, `isOpaque` | `.clear`, `false` | SwiftUI draws the rounded shape |
| `ignoresMouseEvents` | `false`, set explicitly | see "Pointer falls through the window" |
| `animationBehavior` | `.none` | see "Slow hide" |
| `hidesOnDeactivate` | `false` | stays when another app is active |
| `becomesKeyOnlyIfNeeded` | `false` | a click makes the panel key, so the setup field takes typing at once |
| `isReleasedWhenClosed` | `false` | the delegate owns the panel; hiding never frees it |
| `acceptsMouseMovedEvents` | `true` | hover states (rows, buttons, the folded bar) follow the pointer |
| `isMovable` | `false` | the header drags the panel itself |
| `canBecomeKey`, `canBecomeMain` | `true`, `false` | the setup field can take typing |
| `appearance` | `.darkAqua` | one dark theme |
| Content view | `NSHostingView` subclass with `acceptsFirstMouse` returning `true` | the first click on an inactive panel acts at once instead of only focusing it |

The panel keeps its top-right corner at an anchor point: every frame change is moved so that its top-right corner lands on the anchor, so the window grows down and to the left in every state (open, folded, setup, tips). The anchor is set before the panel first shows, so the first frame is already in place. Code: `ArgoPanel.anchored`, `WindowRules.frame`.

| Rule | Value | Code |
|---|---|---|
| Default anchor | 14 pt in from the right, 12 pt down from the top of the visible frame of the first screen in `NSScreen.screens` (the one with the menu bar) | `WindowRules.defaultAnchor`, `WindowRules.dock` |
| Saved anchor | clamped so the whole header bar (panel width by header height) stays on the visible frame holding it; a saved point on no screen falls back to the default | `WindowRules.clamp`, `WindowRules.dock` |
| Drag | under 3 pt of pointer travel is a click; a drag clamps the anchor to the screen under the pointer and saves it at the end | `WindowRules.isDrag`, `PanelPlacement.makeDrag` |
| Screen change | `NSApplication.didChangeScreenParametersNotification` docks again | `PanelPlacement.init` |
| List height limit | max(160, min(0.6 × visible height, 540, anchor y − visible bottom − 110)) | `WindowRules.maxListHeight` |
| Card height limit | max(160, anchor y − visible bottom − 80): the setup and tips cards scroll past it, so with the header and the step strip they end above the screen's bottom | `WindowRules.maxCardHeight`, `CardScroller` in `Sources/ArgoApp/Views/ArgoRoot.swift` |
| Shadow | off while the dimmed empty bar shows; set only when that flips, with the frame change of the fold | `AppDelegate.updateShadow` |

Where the anchor is saved: [Data files](Data%20files.md) "Window position". Fake runs keep it in memory and never write the app's user defaults. That a card scrolls on a low anchor with its address field still taking typing is `unverified` (check: drag the window near the bottom of the screen in a `--fake setup` run, then scroll the card and type an address).

Docking uses `NSScreen.visibleFrame`, which excludes the menu bar and the Dock. How it behaves on a Mac with a notch and an auto-hiding menu bar is `unverified` (check: dock on a notched MacBook with "Automatically hide and show the menu bar" on).

### Pointer falls through the window

- Symptom: clicking the panel while it redraws (folding, for example) flashes the I-beam or acts on the app behind it.
- Cause: a clear, non-opaque window lets mouse events pass through its transparent pixels; for the frame of a redraw the spot under the pointer is transparent. The mechanism was not reproduced in isolation: `unverified` (check: a clear panel without the setting, click during a resize, watch the cursor).
- Workaround: set `ignoresMouseEvents = false` explicitly, which makes the whole frame the window's.
- Code: `ArgoPanel.init`.

### Slow hide

- Symptom: hiding the panel takes about 225 ms.
- Cause: the panel's default `animationBehavior` fades it out.
- Workaround: `animationBehavior = .none`; hide then takes under 10 ms.
- Code: `ArgoPanel.init`. Source: window-server measurement (see "Measuring the window"); the numbers are `unverified` outside that run (check: time `orderOut` with `kCGWindowIsOnscreen` polling, with and without the setting).

### No Edit menu

- Symptom: Command-V, C, X, A and Z do nothing in a text field.
- Cause: an accessory app shows no menu bar, so there is no Edit menu whose items carry these key equivalents.
- Workaround: the panel's `performKeyEquivalent` sends the matching action (`paste:`, `copy:`, `cut:`, `selectAll:`, `undo:`, `redo:`) when a text view has focus.
- Code: `ArgoPanel.performKeyEquivalent`, `ArgoPanel.editAction`. On macOS 26 the paste path is `unverified` (check: paste an address in the setup field of a built app).

## Menu-bar item

| Setting | Value |
|---|---|
| Item | `NSStatusBar.system.statusItem(withLength: variableLength)`, template image and count |
| Action timing | `sendAction(on: [.leftMouseDown, .rightMouseDown])`: acts on the press, as the system's own items do |
| Plain click | hidden: shows the panel open; folded or quiet: opens it; open: folds it |
| Right-click, Option-click, Control-click | opens the menu |
| Image, title, tooltip | Sightline template image, the count (none at 0), "Argo: N to address" or "Argo: nothing to address" |

Code: `StatusItem.pressed` applies `WindowRules.menuBarAction`; `StatusItem.update`.

The menu, built each time it opens (`StatusItem.menuNeedsUpdate`): the connection line "host, as name" (not during setup); the status summary or "Setting up Argo"; Hide Argo or Show Argo; Show Tips, Sign in to Slack… (when the list offers it), Change Connection…, and Sign Out (unless signed out), none of them during setup; Launch at Login with a check mark; Quit Argo (Command-Q).

### Command-click never arrives

- Symptom: Command-click on the menu-bar item does nothing in the app.
- Cause: macOS keeps Command-click (and Command-drag) on menu-bar items for moving them.
- Workaround: Option-click, Control-click and right-click open the menu. Command is not a menu key; a press with it, if one arrives, counts as a plain click.
- Code: `WindowRules.menuBarAction`, `StatusItem.pressed`. Source: tried on a built app; the handler never sees the event.

### Menu opens on every click

- Symptom: once `statusItem.menu` is set, every click opens the menu and the button's action never runs.
- Cause: a status item with a menu shows it on any click.
- Workaround: attach the menu only inside the click handler, call `performClick(nil)` on the button (it returns when the menu closes), then set `statusItem.menu = nil`.
- Code: `StatusItem.pressed`.

### Launch at Login status is slow

- Symptom: opening the menu stalls.
- Cause: `SMAppService.mainApp.status` makes a round trip to a system service; so do `register()` and `unregister()`.
- Workaround: read the status in a detached task at launch and after the menu closes; the menu shows the last value read. A read that lands while the menu is open sets the item's check mark in place, so a menu opened right after launch shows the real state once the read is in. A change (the menu item flips the last value read; setup's result step sets its box) cancels a read still running, then reads, registers or unregisters and reads again in a detached task; changes run one after another, and no read starts while one runs, so an older value never lands after it. A failed change shows an alert "Couldn't change Launch at Login".
- Code: `LoginItem.refresh`, `LoginItem.set`, `LoginItem.toggle`, `StatusItem.menuDidClose`, `StatusItem.init` (`loginItem.onChange`). Fake runs get a `LoginItem(live: false)`, which keeps the choice in memory and never reaches the system service, from the menu or from setup.

## One running Argo

Only one live Argo runs per user, so two processes never poll and write the same list.

- At launch, the live mode (and no other: renders, `--login-storage` and `--fake` runs skip it) lists `NSRunningApplication.runningApplications(withBundleIdentifier:)`. When another Argo is running, this one posts the distributed notification `<bundle id>.show` with `deliverImmediately: true` and exits; the running one shows its panel open.
- A running Argo already passed this check, so any other found came first. Two started together: the one launched earlier (`launchDate`) stays, the lower process id on a tie or when neither time is known; with one time unknown, the one with the known time stays, so both sides agree and exactly one exits (`InstanceRule.yields`; tests `LaunchModeTests`).
- `deliverImmediately: true` delivers to observers even while their app holds distributed notifications back, which AppKit does for an app that is not active. Source: Apple's documentation of `DistributedNotificationCenter.postNotificationName(_:object:userInfo:deliverImmediately:)` and of `suspended`. That the first Argo comes forward on screen is `unverified` (check: with Argo running, launch a second copy of the same bundle and watch the panel open and the second process end).
- Code: `SingleInstance.claim`, called by `AppDelegate.applicationDidFinishLaunching` when `LaunchMode.checksSingleInstance` is true, before anything is read; the rule is `InstanceRule.yields` (tests in `Tests/ArgoCoreTests/LaunchModeTests.swift`).

## Quit

Quit Argo (Command-Q) waits until the list wrote its last pending save and the login deletes already started are done: `applicationShouldTerminate` answers `.terminateLater`, awaits `ConnectionManager.shutdown()`, then replies. It waits 5 s at most, so a hung write never blocks quitting. A fake run then removes its temp folder (`argo-fake-<pid>`). A second Command-Q during the wait starts nothing new. Code: `AppDelegate.applicationShouldTerminate`, `AppDelegate.finishQuit`. That the reply ends the app on macOS 26 after a pending save is `unverified` (check: quit a built app right after marking a row addressed, then read `state.json`).

## Browser that does not open

The app opens the sign-in page and Slack's approval page with `NSWorkspace.open`. When that returns false (no default browser, for example), an alert "Couldn't open your browser" shows the address with a Copy Address button, instead of the sign-in waiting for its timeout. `argo-probe` still opens pages through `/usr/bin/open`. Code: `Sources/ArgoApp/Shell/BrowserOpener.swift` `BrowserOpener.open`, passed to the live setup and session by `AppDelegate.liveManager`; `Sources/ArgoCore/Gateway/Gateway.swift` `Gateway.openInBrowser`. The alert is `unverified` (check: a built app on an account with no browser able to open https).

## Measuring the window

Animation and frame timing are measured from outside the app's drawing, through the window server, with no screen capture and no synthetic input. The app itself carries no measuring code; a measurement is a throwaway build. Method and facts for anyone measuring again:

- Start the action (a fold, a hide, a row removal) from code in the app, and from that call poll the window server off the main thread every 1 ms for 0.5 to 1.5 s, recording each change of the window's frame.
- For show and hide, record three times per toggle: the call returned, the window server lists the window on or off screen (`kCGWindowIsOnscreen`), and its alpha is final (fully opaque, or gone), so any system fade is over. Report median and 90th percentile over many toggles.
- For the height glide, also sample the drawn content on the main thread every 4 ms (see the last row) and compare it with the window server's height in the same frame: a negative gap means the window cuts the content off.
- Let the first layout settle (1 to 1.5 s) before the first step.

| Fact | Detail | Source |
|---|---|---|
| Window frames | `CGWindowListCopyWindowInfo([.optionIncludingWindow], <window number>)` gives `kCGWindowBounds` (origin top-left), `kCGWindowIsOnscreen`, `kCGWindowAlpha` | Apple's `CGWindowListCopyWindowInfo` documentation; used in the measurements behind "Slow hide" and "The list draws a frame late" |
| Permission | reading the app's own window needed no Screen Recording permission on the build Mac; `unverified` on a fresh account (check: run a measurement on a new user account and watch for a privacy prompt) | |
| App Nap | `ProcessInfo.beginActivity(options: [.userInitiated, .latencyCritical])` keeps timers on time while measuring | Apple's `ProcessInfo.beginActivity` documentation |
| Drawn content | see [SwiftUI rendering](SwiftUI%20rendering.md) "Measuring drawn content" | |

### Timers late under a background shell

- Symptom: timers in an app launched from a background-priority shell (an agent's or a script's) fire only about every 100 ms, so measurements are useless.
- Cause: the process inherits the shell's background priority. Why that gives about 100 ms: cause unknown.
- Workaround: `taskpolicy -B -p <pid>` right after launch, plus the activity above. Only measurement runs need it; the app itself does not.
- Code: none in the app; the measuring build applies it.
