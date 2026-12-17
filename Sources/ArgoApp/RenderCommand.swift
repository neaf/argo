import AppKit
import ArgoCore
import SwiftUI

/// Debug: `Argo --render-png <dir>` draws the main states offscreen to PNG files and exits.
/// Lets an agent check layout without screen capture. Live hover is not rendered (the empty
/// bar's hover state is drawn on purpose in `empty-bar-hover`).
@MainActor
enum RenderCommand {
    static func run(into dir: String) {
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var count = 0
        func out(_ model: AppModel, _ name: String, hover: Bool = false) {
            if render(model, name, hover: hover, into: url) { count += 1 }
        }

        out(AppModel(source: FakeSource(scenario: .few, arrivalsEvery: 3600)), "few")

        let busy = AppModel(source: FakeSource(scenario: .busy, arrivalsEvery: 3600))
        if let last = busy.rows.last?.id {
            busy.debugSet(fresh: [last: .arriving], unseen: [last])
        }
        out(busy, "busy")

        let toast = AppModel(source: FakeSource(scenario: .few, arrivalsEvery: 3600))
        toast.debugSet(toast: "Marked addressed: Maya Okafor")
        if let id = toast.rows.first(where: { $0.isGroup })?.id { toast.debugSet(fresh: [id: .updated]) }
        out(toast, "toast-fresh")

        let back = AppModel(source: FakeSource(scenario: .few, arrivalsEvery: 3600))
        back.debugSet(toast: "Back in the list: Maya Okafor", canUndo: false)
        out(back, "toast-back")

        let signedOut = AppModel(source: FakeSource(scenario: .signedout))
        signedOut.debugSet(lastCheck: Date().addingTimeInterval(-34 * 60))
        out(signedOut, "signedout")

        let pill = AppModel(source: FakeSource(scenario: .few, arrivalsEvery: 3600))
        pill.debugSet(fresh: [:], collapsed: true)
        out(pill, "pill")

        let pillOut = AppModel(source: FakeSource(scenario: .signedout))
        pillOut.debugSet(fresh: [:], collapsed: true)
        out(pillOut, "pill-signedout")

        out(AppModel(source: FakeSource(scenario: .empty, arrivalsEvery: 3600)), "empty-bar")
        out(AppModel(source: FakeSource(scenario: .empty, arrivalsEvery: 3600)), "empty-bar-hover", hover: true)

        let empty = AppModel(source: FakeSource(scenario: .empty, arrivalsEvery: 3600))
        empty.expand()
        out(empty, "empty")

        renderSetup(out)

        print("rendered \(count) PNGs to \(url.path)")
    }

    /// Setup's states (`setup-*`) and the tips card, with an invented gateway.
    private static func renderSetup(_ out: (AppModel, String, Bool) -> Void) {
        let address = "https://mcp-gateway.northwind.example/mcp"
        let host = "mcp-gateway.northwind.example"
        func setup(_ name: String, _ snapshot: SetupFlow.Snapshot, source: ListSource? = nil) {
            out(AppModel(source: source, setup: snapshot), "setup-\(name)", false)
        }
        let typo = SetupFlow.Problem.message(.unreachable(host: "mcp-gatway.northwind.example"))
        setup("welcome", .init())
        setup("welcome-found", .init(found: FakeSetup.found))
        setup("unreachable-found", .init(address: "https://mcp-gatway.northwind.example/mcp", problem: typo,
                                         found: FakeSetup.found))
        setup("filled", .init(address: address))
        setup("checking", .init(stage: .checking, address: address, host: host))
        setup("browser", .init(stage: .browser, address: address, host: host))
        setup("keychain", .init(stage: .saving, address: address, host: host))
        setup("slack", .init(stage: .slack, address: address, host: host))
        setup("approval", .init(stage: .approval, address: address, host: host))
        setup("unreachable", .init(address: "https://mcp-gatway.northwind.example/mcp", problem: typo))
        setup("notmcp", .init(address: "https://www.northwind.example", problem: .message(.notMCP)))
        setup("timedout", .init(stage: .timedOut, address: address, host: host))
        setup("approval-timedout", .init(stage: .approvalTimedOut, address: address, host: host))
        setup("noslack", .init(stage: .noSlack, address: address, host: host))
        let current = FakeSource(scenario: .few, arrivalsEvery: 3600)
        setup("confirm", .init(stage: .confirmNewList(openCount: current.snapshot.rows.count,
                                                      oldHost: FakeSetup.listEndpoint.host ?? ""),
                               address: address, host: host, isChange: true), source: current)
        setup("found", .init(stage: .found, address: address, host: host, signedInAs: "Sam Keller"),
              source: FakeSource(scenario: .few, arrivalsEvery: 3600))
        setup("found-lookingback", .init(stage: .found, address: address, host: host, signedInAs: "Sam Keller"))
        setup("change", .init(address: address, isChange: true), source: FakeSource(scenario: .few, arrivalsEvery: 3600))

        let tips = AppModel(source: FakeSource(scenario: .few, arrivalsEvery: 3600))
        tips.debugSet(tips: .afterSetup)
        out(tips, "tips", false)
        let tipsMenu = AppModel(source: FakeSource(scenario: .busy, arrivalsEvery: 3600))
        tipsMenu.debugSet(tips: .fromMenu)
        out(tipsMenu, "tips-menu", false)
        let tipsEmpty = AppModel(source: FakeSource(scenario: .empty, arrivalsEvery: 3600))
        tipsEmpty.debugSet(tips: .afterSetup)
        out(tipsEmpty, "tips-empty", false)
    }

    private static func render(_ model: AppModel, _ name: String, hover: Bool, into dir: URL) -> Bool {
        // The folded bars drawn on their own, so they pin at the top-right like the panel does.
        let root: AnyView = model.showsPill ? AnyView(PillView(model: model, previewHover: hover).fixedSize())
                                            : AnyView(ArgoRoot(model: model))
        let view = root
            // Same pinning as the panel: every state at the window's top-right corner.
            .frame(width: Theme.width, alignment: .topTrailing)
            .padding(.leading, 40)
            .padding(20)
            .background(LinearGradient(colors: [Color(hex: 0x6F8790), Color(hex: 0x47606A), Color(hex: 0x2E434C)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
            .environment(\.offscreen, true)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let cg = renderer.cgImage else { print("render failed: \(name)"); return false }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard (try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))) != nil
        else { return false }
        return true
    }
}
