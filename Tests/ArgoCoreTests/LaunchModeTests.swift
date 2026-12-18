import Foundation
import Testing
@testable import ArgoCore

/// The launch modes and which of several running processes stays.
@Suite struct LaunchModeTests {
    @Test func launchModeParsesEveryFlag() {
        func parse(_ args: String...) -> LaunchMode { LaunchMode.parse(["Argo"] + args) }
        #expect(parse() == .live)
        #expect(parse("--render-png", "/tmp/out") == .renderPNG(dir: "/tmp/out"))
        #expect(parse("--render-png") == .usage(message: "usage: Argo --render-png <folder>"))
        #expect(parse("--render-png", "--fake") == .usage(message: "usage: Argo --render-png <folder>"))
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
                                   .fakeSetup(found: true), .usage(message: "usage"), .live]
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
    }

    /// One time unknown: the known one stays, seen from either side, so exactly one exits.
    @Test func aKnownLaunchTimeStaysOverAnUnknownOne() {
        let known = InstanceRule.Instance(pid: 900, launched: Date(timeIntervalSince1970: 1_000_000))
        let unknown = InstanceRule.Instance(pid: 100, launched: nil)
        #expect(InstanceRule.yields(known, to: [known, unknown]) == nil)
        #expect(InstanceRule.yields(unknown, to: [known, unknown]) == known)
    }
}
