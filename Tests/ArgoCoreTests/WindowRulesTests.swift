import Foundation
import CoreGraphics
import Testing
@testable import ArgoCore

// CoreGraphics for its Equatable geometry types.

/// Panel geometry, the menu-bar press, the launch modes and which process stays.
@Suite struct WindowRulesTests {
    /// A 1440 x 875 visible area under a 25 pt menu bar on a 900 pt high screen.
    let main = CGRect(origin: CGPoint(x: 0, y: 0), size: CGSize(width: 1440, height: 875))
    /// A second screen to the right.
    let side = CGRect(origin: CGPoint(x: 1440, y: 0), size: CGSize(width: 1920, height: 1080))
    let width: CGFloat = 452
    let header: CGFloat = 42

    @Test func theDefaultAnchorIs14In12DownOnTheMenuBarScreen() {
        #expect(WindowRules.defaultAnchor(menuBarScreen: main) == CGPoint(x: 1426, y: 863))
        #expect(WindowRules.dock(saved: nil, screens: [main, side], width: width, headerHeight: header)
            == CGPoint(x: 1426, y: 863))
    }

    @Test func aSavedAnchorOnAGoneScreenFallsBackToTheDefault() {
        let saved = CGPoint(x: 3000, y: 500)
        #expect(WindowRules.dock(saved: saved, screens: [main, side], width: width, headerHeight: header) == saved)
        #expect(WindowRules.dock(saved: saved, screens: [main], width: width, headerHeight: header)
            == CGPoint(x: 1426, y: 863))
        #expect(WindowRules.dock(saved: saved, screens: [], width: width, headerHeight: header) == nil)
    }

    @Test func clampKeepsTheHeaderOnScreen() {
        // Too far left: the header's left edge stays on the screen.
        #expect(WindowRules.clamp(CGPoint(x: 100, y: 500), to: main, width: width, headerHeight: header)
            == CGPoint(x: 452, y: 500))
        // Too low: the header's bottom stays above the visible area's bottom.
        #expect(WindowRules.clamp(CGPoint(x: 900, y: 10), to: main, width: width, headerHeight: header)
            == CGPoint(x: 900, y: 42))
        // Past the top right corner.
        #expect(WindowRules.clamp(CGPoint(x: 2000, y: 2000), to: main, width: width, headerHeight: header)
            == CGPoint(x: 1440, y: 875))
        // Inside: unchanged.
        #expect(WindowRules.clamp(CGPoint(x: 900, y: 500), to: main, width: width, headerHeight: header)
            == CGPoint(x: 900, y: 500))
    }

    @Test func aPointOnAScreenEdgeBelongsToThatScreen() {
        #expect(WindowRules.screen(containing: CGPoint(x: 1440, y: 875), in: [main]) == main)
        #expect(WindowRules.screen(containing: CGPoint(x: 1442, y: 500), in: [main]) == nil)
    }

    @Test func maxListHeightFormula() {
        // max(160, min(0.6 h, 540, anchor.y - minY - 110)).
        #expect(WindowRules.maxListHeight(anchor: CGPoint(x: 1426, y: 863), visible: main) == 525)
        let tall = CGRect(origin: .zero, size: CGSize(width: 1920, height: 1300))
        #expect(WindowRules.maxListHeight(anchor: CGPoint(x: 1900, y: 1288), visible: tall) == 540)
        #expect(WindowRules.maxListHeight(anchor: CGPoint(x: 900, y: 400), visible: main) == 290)
        #expect(WindowRules.maxListHeight(anchor: CGPoint(x: 900, y: 200), visible: main) == 160)
        // Below the anchor on a screen that starts higher up.
        let raised = CGRect(origin: CGPoint(x: 0, y: 100), size: CGSize(width: 1440, height: 800))
        #expect(WindowRules.maxListHeight(anchor: CGPoint(x: 900, y: 500), visible: raised) == 290)
    }

    @Test func theFrameKeepsItsTopRightCornerOnTheAnchor() {
        let anchor = CGPoint(x: 1426, y: 863)
        for size in [CGSize(width: 452, height: 600), CGSize(width: 120, height: 42), CGSize(width: 452, height: 42)] {
            let f = WindowRules.frame(size: size, anchor: anchor)
            #expect(f.origin.x + f.size.width == anchor.x)
            #expect(f.origin.y + f.size.height == anchor.y)
            #expect(f.size == size)
        }
    }

    @Test func aTwoPointMoveIsAClickAndThreeADrag() {
        #expect(!WindowRules.isDrag(CGSize(width: 2, height: 0)))
        #expect(!WindowRules.isDrag(CGSize(width: 1.5, height: 1.5)))
        #expect(WindowRules.isDrag(CGSize(width: 3, height: 0)))
        #expect(WindowRules.isDrag(CGSize(width: 0, height: -3)))
    }

    @Test func menuBarPressDecisionTable() {
        typealias A = WindowRules.MenuBarAction
        func press(right: Bool = false, option: Bool = false, control: Bool = false,
                   visible: Bool = true, folded: Bool = false) -> A {
            WindowRules.menuBarAction(rightButton: right, option: option, control: control,
                                      panelVisible: visible, folded: folded)
        }
        #expect(press(right: true) == .menu)
        #expect(press(option: true) == .menu)
        #expect(press(control: true) == .menu)
        #expect(press(right: true, visible: false) == .menu)
        // Command is not a menu key: a Command press, if one arrives, is a plain click.
        #expect(press() == .fold)
        #expect(press(visible: false) == .show)
        #expect(press(visible: false, folded: true) == .show)
        #expect(press(folded: true) == .open)
    }

    @Test func launchModeParsesEveryFlag() {
        func parse(_ args: String...) -> LaunchMode { LaunchMode.parse(["Argo"] + args) }
        #expect(parse() == .live)
        #expect(parse("--render-png", "/tmp/out") == .renderPNG(dir: "/tmp/out"))
        #expect(parse("--render-png") == .live)
        #expect(parse("--login-storage") == .loginStorage)
        #expect(parse("--login-storage", "--fake", "few") == .loginStorage)
        #expect(parse("--fake") == .fake(.busy))
        #expect(parse("--fake", "busy") == .fake(.busy))
        #expect(parse("--fake", "few") == .fake(.few))
        #expect(parse("--fake", "empty") == .fake(.empty))
        #expect(parse("--fake", "signedout") == .fake(.signedout))
        #expect(parse("--fake", "unknown") == .fake(.busy))
        #expect(parse("--fake", "setup") == .fakeSetup(found: true))
        #expect(parse("--fake", "setup", "none") == .fakeSetup(found: false))
    }

    @Test func onlyTheLiveModeChecksForAnotherInstance() {
        let modes: [LaunchMode] = [.renderPNG(dir: "/tmp/out"), .loginStorage, .fake(.few), .fakeSetup(found: false),
                                   .fakeSetup(found: true), .live]
        #expect(modes.filter(\.checksSingleInstance) == [.live])
    }

    @Test func theFirstLaunchedInstanceStays() {
        let t = Date(timeIntervalSince1970: 1_000_000)
        let first = InstanceRule.Instance(pid: 900, launched: t)
        let second = InstanceRule.Instance(pid: 400, launched: t.addingTimeInterval(5))
        // The running list includes this process itself.
        #expect(InstanceRule.yields(first, to: [first]) == nil)
        #expect(InstanceRule.yields(first, to: [first, second]) == nil)
        #expect(InstanceRule.yields(second, to: [first, second]) == first)
        // Same launch time: the lower process id stays.
        let twin = InstanceRule.Instance(pid: 901, launched: t)
        #expect(InstanceRule.yields(twin, to: [first, twin]) == first)
        #expect(InstanceRule.yields(first, to: [first, twin]) == nil)
        // Neither time known: the lower process id stays.
        let a = InstanceRule.Instance(pid: 950, launched: nil), b = InstanceRule.Instance(pid: 951, launched: nil)
        #expect(InstanceRule.yields(a, to: [a, b]) == nil)
        #expect(InstanceRule.yields(b, to: [a, b]) == a)
        // One time unknown: the one checking gives way, whichever it is.
        #expect(InstanceRule.yields(first, to: [first, a]) == a)
        #expect(InstanceRule.yields(a, to: [first, a]) == first)
    }
}
