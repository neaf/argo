# SwiftUI rendering

Argo's window content is SwiftUI inside an `NSHostingView`. The same views also render offscreen to PNG files with `ImageRenderer` (`Argo --render-png <dir>`). This doc lists the SwiftUI behaviour the views work around.

## Offscreen rendering

`Argo --render-png <dir>` writes one PNG per window state into `<dir>` and exits; without a folder it prints `usage: Argo --render-png <folder>` and exits with status 2, so it never starts the live app. Code: `Sources/ArgoCore/Session/LaunchMode.swift` `LaunchMode.parse`, `Sources/ArgoApp/Dev/RenderCommand.swift`; tests `LaunchModeTests`.

### `ImageRenderer` skips AppKit-backed views

- Symptom: an offscreen PNG shows an empty area where the window shows the list or the setup address field.
- Cause: `ImageRenderer` cannot draw views that SwiftUI backs with AppKit views: `ScrollView` (an `NSScrollView`) and `TextField` (an `NSTextField`).
- Workaround: an `offscreen` environment value. When set, the list renders the first screenful as a plain clipped `VStack`, the setup and tips cards render at full height without their scroll view, and the address field renders as a `Text` with the same content and placeholder.
- Code: `Sources/ArgoApp/Views/ItemList.swift` `ItemList.scroller`; `Sources/ArgoApp/Views/ArgoRoot.swift` `CardScroller`; `Sources/ArgoApp/Views/SetupCard.swift` `AddressField` (its `offscreen` branch); `Sources/ArgoApp/Dev/RenderCommand.swift`. That the scroll view draws empty is `unverified` (check: remove the `offscreen` branch and render).

## Panel height glide

The panel's height glides when rows come and go. AppKit sets the frame on each display-link tick; SwiftUI lays out the content inside.

### The list draws a frame late

- Symptom: while the panel shrinks, the bottom rows are cut for a frame.
- Cause: SwiftUI draws its frame of the list about one display frame after `CADisplayLink` fires.
- Workaround: a shrinking panel aims one frame behind (`targetTimestamp - timestamp`, at least 1/120 s); a growing panel leads, over clear pixels.
- Code: `Sources/ArgoApp/Shell/PanelHeightAnimator.swift` `PanelHeightAnimator.step`. Source: window-server and layer measurement (see "Measuring drawn content"); Reduce Motion, fold and unfold skip the glide (`AppModel.recentHeightMotion` is nil, `Motion.reduced`).

### Content laid out at its final height

- Symptom: mid-glide, the status strip at the bottom sits off the panel's bottom edge.
- Cause: a SwiftUI view laid out at its ideal size ends where its final layout ends, not where the panel's frame is this tick.
- Workaround: the `PanelFill` layout places the content at the panel's real height and a clear sibling at the content's ideal size; `onGeometryChange` on the sibling gives the size the panel fits to. A `Spacer(minLength: 0)` above the status strip takes the extra height.
- Code: `Sources/ArgoApp/Views/ArgoRoot.swift` `PanelFill`, `ArgoWindow`.

### Scroller flash on removal

- Symptom: removing a row makes every row narrow and relayout for a moment.
- Cause: during a removal the content and the window shrink a frame apart, and the scroll view shows its scroller for that frame, which takes width from the rows.
- Workaround: `.scrollIndicators(.never)` unless the content is taller than the list's maximum height plus 1 pt.
- Code: `Sources/ArgoApp/Views/ItemList.swift` `ItemList.scroller`.

### Last row and the empty note

- Symptom: marking the last row addressed, then Undo, moves the window's bottom by 1 pt (2 px), and Undo blinks.
- Cause: the empty note was 99 pt tall from its own padding (22 and 24 pt) and text, the two-line row it replaces 99.5 pt (the row insets 12 and 13 pt and its lines); the panel rounds 166.5 up to 167 pt and 166 stays 166. The note and the list were also two branches of the window's `VStack`, so during their 0.22 s fade both took their place and the content height was the sum of both: `unverified` on screen (check: a built `--fake few` run, mark every row, then Undo and mark again, and watch the bottom edge). A list fading out on its last removal also measured 0, so the list Undo brought back started at no height.
- Workaround: the note is at least the height of a two-line row (`RowHeight`, built from the row's constants and fonts); the note and the list share one `ZStack` and cross-fade in place; the list's kept height ignores 0. The render pair `last-row`, `last-addressed`, `last-back` (and the folded pair) in `Tests/render-sizes.txt` keeps their heights equal.
- Code: `Sources/ArgoApp/Views/ArgoRoot.swift` `ArgoWindow.list`, `EmptyNote`, `RowHeight`; `Sources/ArgoApp/Views/ItemList.swift` `ItemList.body`; `Sources/ArgoApp/Dev/RenderCommand.swift` `lastRow`.
- Undo changes the hint and brings the row back in one update (`AppModel.undo`): the hint changed alone left the empty list quiet, and the window folded into the empty bar for one layout pass (the fit went 40 pt, then back to the window's height).

### First arrival after the list emptied

- Symptom: the first new rows after the list emptied make the window glide to an old height and back, its status strip far below the rows for a moment.
- Cause: the list starts at its last measured content height (`ItemList.init`), and since the list's kept height ignores the 0 it measures when it empties, that height was the old list's: a list of five rows emptied by a check, then one new row, fitted the window to 517 pt, then 167 pt a frame later, within the arrival's glide.
- Workaround: the kept height remembers the rows it was measured for (`KeptListHeight`). Once the list has emptied, only those rows (Undo of the last row) start at it; other rows start at no height, and the scroll view's ideal height is then its rows' height, measured in the same pass: one fit, at the new height.
- Source: an offscreen probe that hosted `ArgoRoot` in an `NSHostingView` with no window and logged every fit (removed after use): before, 517 then 167 (one row) or 517 then 367 (three rows), from the open note and from the empty bar; after, one fit. Tests `KeptListHeightTests`. That the window now opens in one calm step on screen is `unverified` (check: with several rows listed, answer them all in Slack so one check empties the list, wait for the empty bar, then watch the next arrival; a `--fake` run empties the list only one row at a time).
- Code: `Sources/ArgoCore/Presentation/KeptListHeight.swift`; `Sources/ArgoApp/Views/ItemList.swift` `ItemList.init`, `ItemList.body`.

## Dragging the panel

- Symptom: dragging the panel by its header jitters or runs away.
- Cause: the panel moves under the pointer, so `DragGesture`'s translation, measured in the view, feeds back into the move.
- Workaround: measure the drag with `NSEvent.mouseLocation` (screen points). Under 3 pt of travel is a click (`WindowRules.isDrag`).
- Code: `Sources/ArgoApp/Views/HeaderBar.swift` `ClickOrDrag`.

### A cancelled press leaves its start behind

- Symptom: after a press that SwiftUI cancelled, the next click on the header drags the panel at once.
- Cause: a cancelled `DragGesture` does not call `onEnded`, so the press's start point stays stored: `unverified` (check: start a press on the header, switch apps with ⌘Tab before releasing, then click the header again).
- Workaround: every `onChanged` that comes with a mouse-down (`NSApp.currentEvent?.type == .leftMouseDown`) ends a drag left open and starts the measure over. That the first `onChanged` of a press runs while the mouse-down is the current event is `unverified` (check: log the event type in `onChanged`).
- Code: `Sources/ArgoApp/Views/HeaderBar.swift` `ClickOrDrag.reset`.

## Reduce Motion

Views read SwiftUI's `accessibilityReduceMotion` environment value: the row's arrival marks, the Sightline mark, the status strip's hint fade, the folded bar's hover, the scroll to a new row and the "N new below" line. Code outside a view (the model's row animations, which also decide whether the panel glides) reads `NSWorkspace.accessibilityDisplayShouldReduceMotion` through `Motion.reduced`. Both follow the same system setting ([`accessibilityReduceMotion`](https://developer.apple.com/documentation/swiftui/environmentvalues/accessibilityreducemotion)). Code: `Sources/ArgoApp/Views/` (each view's `reduceMotion`), `Sources/ArgoApp/Model/Motion.swift` `Motion.reduced`.

## View state

- `@State` is a macro in the current SDK; the Command Line Tools have no SwiftUI macro plugin, so views use the `ViewState` alias of `SwiftUI.State` ([Command Line Tools toolchain](Command%20Line%20Tools%20toolchain.md) "Macro plugins"). Code: `Sources/ArgoApp/Views/Theme.swift` `ViewState`.
- A `State` initial value passed in `init` (`State(initialValue:)`) is used only when SwiftUI first creates the view; later inits with another value keep the stored one. A row's arrival highlight is seeded this way, which covers only a newly created row; a row already shown keeps its view, so a conversation that gets another message would not light up again. Workaround: every arrival carries a generation (`ListPresenter.Arrival.generation`), and the row replays its highlight in `onChange` of it. Source: [SwiftUI `State` documentation](https://developer.apple.com/documentation/swiftui/state); test `anUpdatedConversationBumpsItsArrivalGeneration` in `Tests/ArgoCoreTests/PresenterTests.swift` covers the generation; the replay on screen is `unverified` (check: `--fake few`, wait for a message in a listed conversation, and watch the row light up). Code: `Sources/ArgoApp/Views/ItemRow.swift` `ItemRow.init`, `ItemRow.replay`.

### `onPreferenceChange` isolation

- Symptom: the compiler rejects main-actor state changes inside `onPreferenceChange`.
- Cause: in this SDK its closure is not main-actor isolated: `unverified` (check: remove `MainActor.assumeIsolated` and read the compiler diagnostic).
- Workaround: wrap the closure body in `MainActor.assumeIsolated`.
- Code: `Sources/ArgoApp/Views/ItemList.swift` `ItemList.body`.

## Measuring drawn content

To see where drawn content ends, walk the window's layer tree and read each layer's `presentation()` (the on-screen value during an animation). Skip layers of class `NSViewBackingLayer`: a SwiftUI view's own backing layer spans the whole window. Sample every 4 ms on the main thread; the lowest bottom edge of a visible, panel-wide layer is where the drawn window ends, and 1 pt panel-wide layers are the rules (the status strip's top rule rides with the window's bottom edge when the layout is right). Source: layer measurement on the build Mac; the app carries no measuring code. Window-server frames: [AppKit panel and menu bar](AppKit%20panel%20and%20menu%20bar.md) "Measuring the window".
