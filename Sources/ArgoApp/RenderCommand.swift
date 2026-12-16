import AppKit
import ArgoCore
import SwiftUI

/// Debug: `Argo --render-png <dir>` draws the main states offscreen to PNG files and exits.
/// Lets an agent check layout without screen capture. Hover and live blur are not rendered.
@MainActor
enum RenderCommand {
    static func run(into dir: String) {
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

        let few = AppModel(source: FakeSource(scenario: .few, arrivalsEvery: 3600))
        render(few, "few", into: url)

        let busy = AppModel(source: FakeSource(scenario: .busy, arrivalsEvery: 3600))
        busy.maxListHeight = 560
        if let last = busy.items.last?.id {
            busy.debugSet(fresh: [last], unseen: [last])
        }
        render(busy, "busy", into: url)

        let toast = AppModel(source: FakeSource(scenario: .few, arrivalsEvery: 3600))
        toast.debugSet(toast: "Marked addressed: Maya Okafor")
        if let first = toast.items.first?.id { toast.debugSet(fresh: [first]) }
        render(toast, "toast-fresh", into: url)

        let out = AppModel(source: FakeSource(scenario: .signedout))
        out.expand()
        render(out, "signedout", into: url)

        let pill = AppModel(source: FakeSource(scenario: .few, arrivalsEvery: 3600))
        pill.debugSet(fresh: [], collapsed: true)
        render(pill, "pill", into: url)

        let quiet = AppModel(source: FakeSource(scenario: .empty, arrivalsEvery: 3600))
        render(quiet, "quiet", into: url)

        print("rendered 6 PNGs to \(url.path)")
    }

    private static func render(_ model: AppModel, _ name: String, into dir: URL) {
        let view = ArgoRoot(model: model)
            .frame(width: Theme.width + 40, alignment: .topTrailing)
            .padding(20)
            .background(LinearGradient(colors: [Color(hex: 0x4F6C71), Color(hex: 0x33505A)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))
            .environment(\.offscreen, true)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let cg = renderer.cgImage else { print("render failed: \(name)"); return }
        let rep = NSBitmapImageRep(cgImage: cg)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
    }
}
