import ArgoCore
import Foundation

/// Sample data for UI work (`--fake [busy|few|empty|signedout]`). All names and text are fictional.
@MainActor
final class FakeSource: ItemSource {
    enum Scenario: String { case busy, few, empty, signedout }

    private(set) var items: [Item]
    private(set) var status: SourceStatus
    var onChange: (() -> Void)?

    private var last: Item?
    private var arrivalIndex = 0
    private var arrivals: Task<Void, Never>?

    /// Reads `--fake` and its optional scenario from the launch arguments.
    static func fromArguments(_ args: [String]) -> FakeSource? {
        guard let i = args.firstIndex(of: "--fake") else { return nil }
        let next = args.indices.contains(i + 1) ? args[i + 1] : ""
        return FakeSource(scenario: Scenario(rawValue: next) ?? .busy)
    }

    init(scenario: Scenario, arrivalsEvery seconds: Double = 30) {
        let now = Date()
        switch scenario {
        case .busy: items = Self.few(now) + Self.more(now)
        case .few: items = Self.few(now)
        case .empty: items = []
        case .signedout: items = []
        }
        status = scenario == .signedout ? .signedOut : .ok(lastCheck: now)
        if scenario != .signedout { startArrivals(every: scenario == .empty ? 8 : seconds) }
    }

    func markAddressed(_ id: Item.ID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        last = items.remove(at: i)
        onChange?()
    }

    func undoLastAddressed() {
        guard let item = last else { return }
        last = nil
        items.append(item)
        onChange?()
    }

    func signIn() async {
        try? await Task.sleep(for: .seconds(1))
        status = .ok(lastCheck: Date())
        items = Self.few(Date())
        onChange?()
        startArrivals(every: 30)
    }

    private func startArrivals(every seconds: Double) {
        arrivals?.cancel()
        arrivals = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(seconds))
                guard let self, self.arrivalIndex < Self.arrivalTemplates.count else { return }
                self.arrive()
            }
        }
    }

    private func arrive() {
        let t = Self.arrivalTemplates[arrivalIndex]
        arrivalIndex += 1
        items.append(Self.item(t, minutesAgo: 0, now: Date(), seq: 900 + arrivalIndex))
        status = .ok(lastCheck: Date())
        onChange?()
    }

    // MARK: Sample data (from prototype/index.html, without @here / @channel: requirement R5)

    struct Template {
        let kind: ItemKind
        let who: String
        var channel: String? = nil
        var members: [String] = []
        let text: String
    }

    private static func few(_ now: Date) -> [Item] {
        [
            item(.init(kind: .dm, who: "Maya Okafor",
                       text: "Got a sec after standup? Want to sanity-check the retry logic before I merge."), minutesAgo: 6, now: now, seq: 1),
            item(.init(kind: .threadMention, who: "Jonas Lindqvist", channel: "backend",
                       text: "<@U0SAM|sam> does this timeout look right to you, or should we bump it?\n```await queue.drain({ timeoutMs: 5_000 });\nprocess.exit(0);```"), minutesAgo: 14, now: now, seq: 2),
            item(.init(kind: .channelMention, who: "Ravi Shah", channel: "backend",
                       text: "@sam heads up, the nightly reconciliation job failed twice this week on the same shard."), minutesAgo: 47, now: now, seq: 3),
            item(.init(kind: .groupDM, who: "Tomás Ferreira", members: ["Tomás Ferreira", "Ines Bauer"],
                       text: "Okay so here is where we landed after the call: we keep the old webhook endpoint alive until the end of January, mobile switches to the new one in their next release, and @sam owns the migration script plus the backfill for the 40k accounts that never got a region set. Ines will write the comms. Shout if any of that is wrong, otherwise I'll put it in the doc tonight."), minutesAgo: 72, now: now, seq: 4),
        ]
    }

    private static func more(_ now: Date) -> [Item] {
        let list: [(Template, Int)] = [
            (.init(kind: .channelMention, who: "Adaeze Nwosu", channel: "design-review",
                   text: "@sam can you check if the empty state for the export page is technically doable? Figma link in the thread above."), 9),
            (.init(kind: .threadMention, who: "Kenji Mori", channel: "backend",
                   text: "+1 to Jonas, 5s felt short in staging. @sam you wrote the original, what was the reasoning?"), 11),
            (.init(kind: .threadMention, who: "Priya Raman", channel: "incidents",
                   text: "@sam you're listed as the last deploy to `ledger-worker`, can you add what changed to the timeline?"), 19),
            (.init(kind: .dm, who: "Maya Okafor",
                   text: "Also, did you see my comment on the backoff cap? 2s might be too low for the bulk path."), 38),
            (.init(kind: .dm, who: "Elena Duarte",
                   text: "Thanks for the review yesterday! Pushed the changes, would love a second look when you can."), 55),
            (.init(kind: .groupDM, who: "Ines Bauer", members: ["Tomás Ferreira", "Ines Bauer"],
                   text: "Draft comms are up. @sam can you confirm the cutoff date is the 31st?"), 64),
            (.init(kind: .threadMention, who: "Sofia Marchetti", channel: "design-review",
                   text: "@sam are the new spacing tokens safe to ship in the web build, or does anything still read the old ones?"), 88),
            (.init(kind: .groupDM, who: "Oskar Weiss", members: ["Oskar Weiss", "Hana Kobayashi", "Felix Arnaud"],
                   text: "Lunch Friday for Hana's last week? Sam, you in?"), 140),
            (.init(kind: .dm, who: "Felix Arnaud",
                   text: "Can I borrow you for 15 min tomorrow about the flaky integration tests?"), 190),
            (.init(kind: .channelMention, who: "Hana Kobayashi", channel: "backend",
                   text: "@sam I think your migration from last week dropped the index on `ledger_entries.account_id`, query plans look off:\n```EXPLAIN SELECT * FROM ledger_entries WHERE account_id = $1;\n  Seq Scan on ledger_entries  (cost=0.00..48211.90 rows=12 width=96)```"), 260),
            (.init(kind: .dm, who: "Jonas Lindqvist",
                   text: "No rush, but the RFC on idempotency keys is ready for comments."), 1460),
        ]
        return list.enumerated().map { i, e in item(e.0, minutesAgo: e.1, now: now, seq: 100 + i) }
    }

    private static let arrivalTemplates: [Template] = [
        .init(kind: .dm, who: "Maya Okafor",
              text: "Never mind the call, I left the question in the PR instead. Whenever you have a minute."),
        .init(kind: .threadMention, who: "Kenji Mori", channel: "backend",
              text: "@sam found the original ticket, it was 5s because of the Heroku limit. We're not on Heroku anymore."),
        .init(kind: .channelMention, who: "Adaeze Nwosu", channel: "design-review",
              text: "@sam thanks! One more: can the table keep its scroll position when filters change?"),
        .init(kind: .groupDM, who: "Hana Kobayashi", members: ["Oskar Weiss", "Hana Kobayashi", "Felix Arnaud"],
              text: "Booked a table for four at 12:30 on Friday."),
        .init(kind: .dm, who: "Lukas Brandt",
              text: "Rollback of ledger-worker is done, p95 is back under 300ms. Thanks for jumping on it."),
    ]

    /// Builds an `Item` through its `Codable` conformance: the contract has no public initializer.
    private static func item(_ t: Template, minutesAgo: Int, now: Date, seq: Int) -> Item {
        let date = now.addingTimeInterval(TimeInterval(-minutesAgo * 60 - seq % 7))
        let ts = String(format: "%.6f", date.timeIntervalSince1970)
        let channelId: String
        switch t.kind {
        case .dm: channelId = "D0FAKE\(abs(t.who.hashValue % 1000))"
        case .groupDM: channelId = "G0FAKE\(abs(t.members.joined().hashValue % 1000))"
        default: channelId = "C0FAKE\(abs((t.channel ?? "").hashValue % 1000))"
        }
        var dict: [String: Any] = [
            "channelId": channelId,
            "ts": ts,
            "kind": t.kind.rawValue,
            "authorId": "U0FAKE\(seq)",
            "authorName": t.who,
            "participants": t.members,
            "date": date.timeIntervalSince1970,
            "text": t.text,
            "permalink": "https://example.slack.com/archives/\(channelId)/p\(ts.replacingOccurrences(of: ".", with: ""))",
        ]
        if let c = t.channel { dict["channelName"] = "#" + c }
        if t.kind == .threadMention { dict["threadTs"] = ts }
        let data = try! JSONSerialization.data(withJSONObject: dict)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try! decoder.decode(Item.self, from: data)
    }
}

/// Stand-in until the real Slack source is wired in: always signed out.
@MainActor
final class PlaceholderSource: ItemSource {
    let items: [Item] = []
    let status: SourceStatus = .signedOut
    var onChange: (() -> Void)?
    func markAddressed(_ id: Item.ID) {}
    func undoLastAddressed() {}
    func signIn() async {}
}
