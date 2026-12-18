import AppKit
import ArgoCore
import SwiftUI

/// `Argo --render-png <dir>` draws the main states offscreen to PNG files and exits, so the
/// layout can be checked without opening a window or capturing the screen. Live hover is not
/// rendered (the empty bar's hover state is drawn on purpose in `empty-bar-hover`).
@MainActor
enum RenderCommand {
    static func run(into dir: String) {
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var count = 0
        func out(_ model: AppModel, _ name: String, hover: Bool = false) {
            if render(model, name, hover: hover, into: url) { count += 1 }
        }

        out(model(.few), "few")

        // The last row arrives below the others, out of view.
        out(model(.busy) { p, s in
            var before = s
            before.rows.removeLast()
            p.apply(before, sourceId: 0, now: Date())
            p.apply(s, sourceId: 0, now: Date())
        }, "busy")

        // A row marked addressed, while a group conversation already listed gets a message.
        out(model(.few) { p, s in
            guard let group = s.rows.firstIndex(where: \.isGroup), s.rows[group].count > 1,
                  let maya = s.rows.first(where: { RowLabels.name($0) == "Maya Okafor" }) else { return }
            var before = s
            let row = s.rows[group]
            before.rows[group] = DisplayRow(id: row.id, kind: row.kind, messages: Array(row.messages.dropLast()))
            p.apply(before, sourceId: 0, now: Date())
            p.apply(s, sourceId: 0, now: Date())
            p.markSeen([row.id])
            p.addressed(maya, now: Date())
        }, "toast-fresh")

        out(model(.few) { p, s in
            guard let maya = s.rows.first(where: { RowLabels.name($0) == "Maya Okafor" }) else { return }
            p.addressed(maya, now: Date())
            _ = p.undo(sourceId: 0, now: Date())
        }, "toast-back")

        out(model(.signedout) { p, s in
            var before = s
            before.lastCheck = Date().addingTimeInterval(-34 * 60)
            p.apply(before, sourceId: 0, now: Date())
        }, "signedout")

        // A problem with the saved list: the banner over current rows.
        out(model(FakeSource(scenario: .few, arrivalsEvery: 3600, problem: .saveFailed)), "problem")

        out(model(.few) { p, _ in p.fold() }, "pill")
        out(model(.signedout) { p, _ in p.fold() }, "pill-signedout")

        out(model(.empty), "empty-bar")
        out(model(.empty), "empty-bar-hover", hover: true)
        out(model(.empty) { p, _ in p.expand() }, "empty")

        // The last row and the window once it is marked addressed, open and folded: each pair
        // must keep the same height, so Undo and marking it again never move the window.
        for folded in [false, true] {
            let suffix = folded ? "-folded" : ""
            out(lastRow(addressed: false, folded: folded), "last-row\(suffix)")
            out(lastRow(addressed: true, folded: folded), "last-addressed\(suffix)")
        }
        out(lastRow(addressed: true, folded: false, undone: true), "last-back")

        renderSetup(out)

        print("rendered \(count) PNGs to \(url.path)")
    }

    /// A model over fake data whose window state `build` sets up through the presenter's own
    /// calls, on the same source id the model then uses.
    private static func model(_ scenario: FakeSource.Scenario, tips: AppModel.Tips? = nil,
                              _ build: (inout ListPresenter, SourceSnapshot) -> Void = { _, _ in }) -> AppModel {
        model(FakeSource(scenario: scenario, arrivalsEvery: 3600), tips: tips, build)
    }

    private static func model(_ source: FakeSource, tips: AppModel.Tips? = nil,
                              _ build: (inout ListPresenter, SourceSnapshot) -> Void = { _, _ in }) -> AppModel {
        var presenter = ListPresenter()
        presenter.apply(source.snapshot, sourceId: 0, now: Date())
        build(&presenter, source.snapshot)
        return AppModel(source: source, tips: tips, presenter: presenter)
    }

    /// One row left ("Maya Okafor"), that row just marked addressed with its hint, or brought
    /// back by Undo ("Back in the list").
    private static func lastRow(addressed: Bool, folded: Bool, undone: Bool = false) -> AppModel {
        let source = FakeSource(scenario: .few, arrivalsEvery: 3600)
        let rows = source.snapshot.rows
        guard let last = rows.first(where: { RowLabels.name($0) == "Maya Okafor" }) else { return model(source) }
        for row in rows where row.id != last.id { source.markAddressed(row.id) }
        if addressed { source.markAddressed(last.id) }
        let model = model(source) { p, _ in
            if folded { p.fold() }
            if addressed { p.addressed(last, now: Date()) }
        }
        if undone { model.undo() }
        return model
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

        out(model(.few, tips: .afterSetup), "tips", false)
        out(model(.busy, tips: .fromMenu), "tips-menu", false)
        out(model(.empty, tips: .afterSetup), "tips-empty", false)
    }

    private static func render(_ model: AppModel, _ name: String, hover: Bool, into dir: URL) -> Bool {
        // The folded bars drawn on their own, so they pin at the top-right like the panel does.
        let root: AnyView = model.showsPill ? AnyView(FoldedBar(model: model, previewHover: hover).fixedSize())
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
