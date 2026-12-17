# AppKit panel and menu bar

Argo is an accessory app (`LSUIElement`): no Dock icon and no menu bar of its own. It shows one floating panel and one menu-bar item. This doc lists how both are set up and the AppKit behaviour that shaped them.

Code: `Sources/ArgoApp/AppDelegate.swift` (`ArgoPanel`, `AppDelegate`), `Sources/ArgoApp/Motion.swift` `PanelHeightAnimator`.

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
| `isMovable` | `false` | the header drags the panel itself |
| `canBecomeKey`, `canBecomeMain` | `true`, `false` | the setup field can take typing |
| `appearance` | `.darkAqua` | one dark theme |
| Content view | `NSHostingView` subclass with `acceptsFirstMouse` returning `true` | the first click on an inactive panel acts at once instead of only focusing it |

The panel keeps its top-right corner at an anchor point: every frame change is moved so that its top-right corner lands on the anchor, so the window grows down and to the left. Code: `ArgoPanel.anchored`. Where the anchor is saved: [Data files](Data%20files.md) "Window position".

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
| Plain click | toggles the panel |
| Right-click, Option-click, Control-click | opens the menu |

### Command-click never arrives

- Symptom: Command-click on the menu-bar item does nothing in the app.
- Cause: macOS keeps Command-click (and Command-drag) on menu-bar items for moving them.
- Workaround: Option-click, Control-click and right-click open the menu.
- Code: `AppDelegate.statusClicked`. Source: tried on a built app; the handler never sees the event.

### Menu opens on every click

- Symptom: once `statusItem.menu` is set, every click opens the menu and the button's action never runs.
- Cause: a status item with a menu shows it on any click.
- Workaround: attach the menu only inside the click handler, call `performClick(nil)` on the button (it returns when the menu closes), then set `statusItem.menu = nil`.
- Code: `AppDelegate.statusClicked`.

### Launch at Login status is slow

- Symptom: opening the menu stalls.
- Cause: `SMAppService.mainApp.status` makes a round trip to a system service.
- Workaround: read it in a detached task at launch and after the menu closes; the menu shows the last value read.
- Code: `AppDelegate.refreshLaunchAtLogin`, `AppDelegate.menuDidClose`.

## Measuring the window

Animation and frame timing were measured from outside the app's drawing, through the window server. Facts for anyone measuring again:

| Fact | Detail | Source |
|---|---|---|
| Window frames | `CGWindowListCopyWindowInfo([.optionIncludingWindow], <window number>)` gives `kCGWindowBounds` (origin top-left), `kCGWindowIsOnscreen`, `kCGWindowAlpha` | `Sources/ArgoApp/FoldBench.swift`, `ToggleBench.swift` |
| Permission | reading the app's own window needed no Screen Recording permission on the build Mac; `unverified` on a fresh account (check: run a measurement on a new user account and watch for a privacy prompt) | |
| App Nap | `ProcessInfo.beginActivity(options: [.userInitiated, .latencyCritical])` keeps timers on time while measuring | `FoldBench.swift`, `HeightBench.swift` |
| Drawn content | see [SwiftUI rendering](SwiftUI%20rendering.md) "Measuring drawn content" | |

### Timers late under a background shell

- Symptom: timers in an app launched from a background-priority shell (an agent's or a script's) fire only about every 100 ms, so measurements are useless.
- Cause: the process inherits the shell's background priority. Why that gives about 100 ms: cause unknown.
- Workaround: `taskpolicy -B -p <pid>` right after launch, plus the activity above. Only measurement runs need it; the app itself does not.
- Code: `Sources/ArgoApp/HeightBench.swift`, `FoldBench.swift` (header comments).
