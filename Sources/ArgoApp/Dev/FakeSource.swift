import ArgoCore
import Foundation

/// Sample data for UI work (`--fake [busy|few|empty|signedout]`).
/// All names and text are fictional. Never touches the network, the Keychain or Application
/// Support: state lives in memory, photos are drawn (`Photo.sample`).
@MainActor
final class FakeSource: ManagedSession {
    enum Scenario: String { case busy, few, empty, signedout }

    private(set) var status: SourceStatus
    var onChange: (() -> Void)?
    let owner: ConnectionOwner
    /// A problem with the saved list, shown in the banner (offscreen renders).
    private let problem: UserMessage?

    private var state = ListState()
    private var last: AddressedAction?
    private var arrivalIndex = 0
    private var arrivals: Task<Void, Never>?
    private var signingIn: Task<Void, Never>?

    var snapshot: SourceSnapshot {
        let rows = state.rows
        var lastCheck: Date?
        if case .ok(let date) = status { lastCheck = date }
        return SourceSnapshot(rows: rows, status: status, canSignIn: status == .signedOut, lastCheck: lastCheck,
                              photos: Self.photos(rows), problem: problem)
    }

    /// Everyone has a drawn portrait except one person, to show the initials fallback.
    private static func photos(_ rows: [DisplayRow]) -> [String: Photo] {
        let ids = rows.flatMap { [$0.last.authorId] + $0.last.participantIds }
        return Dictionary(ids.filter { $0 != userId("Elena Duarte") }.map { ($0, Photo.sample) }) { a, _ in a }
    }

    /// Reads `--fake` and its optional scenario from the launch arguments.
    static func scenario(fromArguments args: [String]) -> Scenario? {
        guard let i = args.firstIndex(of: "--fake") else { return nil }
        let next = args.indices.contains(i + 1) ? args[i + 1] : ""
        return Scenario(rawValue: next) ?? .busy
    }

    init(scenario: Scenario, arrivalsEvery seconds: Double = 30, endpoint: URL = FakeSetup.listEndpoint,
         problem: UserMessage? = nil) {
        owner = ConnectionOwner(endpoint: endpoint)
        self.problem = problem
        let now = Date()
        switch scenario {
        case .busy: state.merge(Self.few(now) + Self.more(now))
        case .few, .signedout: state.merge(Self.few(now))
        case .empty: break
        }
        status = scenario == .signedout ? .signedOut : .ok(lastCheck: now)
        if scenario != .signedout { startArrivals(every: scenario == .empty ? 8 : seconds) }
    }

    func markAddressed(_ rowId: DisplayRow.ID) {
        guard let action = state.markAddressed(rowId) else { return }
        last = action
        onChange?()
    }

    func undoLastAddressed() {
        guard let action = last else { return }
        last = nil
        state.restore(action)
        onChange?()
    }

    func signIn() {
        signingIn?.cancel()
        signingIn = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled else { return }
            self.status = .ok(lastCheck: Date())
            self.onChange?()
            self.startArrivals(every: 30)
        }
    }

    func signOut() {}

    /// Arrivals start in `init`, so renders show the same rows without a start.
    func start() {}

    func close() async {
        onChange = nil
        arrivals?.cancel()
        signingIn?.cancel()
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
        state.merge([Self.item(t, minutesAgo: 0, now: Date(), seq: 900 + arrivalIndex)])
        status = .ok(lastCheck: Date())
        onChange?()
    }

    // MARK: Sample data

    struct Template {
        let kind: ItemKind
        let who: String
        var channel: String? = nil
        var members: [String] = []
        let text: String
    }

    private static let ti = ["Tomás Ferreira", "Ines Bauer"]
    private static let ohf = ["Oskar Weiss", "Hana Kobayashi", "Felix Arnaud"]

    private static func few(_ now: Date) -> [Item] {
        let list: [(Template, Int)] = [
            (.init(kind: .dm, who: "Maya Okafor",
                   text: "Got a sec after standup? Want to sanity-check the retry logic before I merge."), 6),
            (.init(kind: .threadMention, who: "Jonas Lindqvist", channel: "backend",
                   text: "<@U0SAM|sam> does this timeout look right to you, or should we bump it?\n```await queue.drain({ timeoutMs: 5_000 });\nprocess.exit(0);```"), 14),
            (.init(kind: .channelMention, who: "Priya Raman", channel: "incidents",
                   text: "<@U0SAM|Sam Carter> payments-api p95 is climbing again. <!subteam^S0ONCALL|@ledger-oncall> you touched the ledger worker this week, can you check in?"), 31),
            (.init(kind: .groupDM, who: "Tomás Ferreira", members: ti,
                   text: "Okay so here is where we landed after the call: we keep the old webhook endpoint alive until the end of January, mobile switches to the new one in their next release, and @sam owns the migration script plus the backfill for the 40k accounts that never got a region set. Ines will write the comms. Shout if any of that is wrong, otherwise I'll put it in the doc tonight."), 72),
            (.init(kind: .groupDM, who: "Ines Bauer", members: ti,
                   text: "Draft comms are up. @sam can you confirm the cutoff date is the 31st?"), 64),
        ]
        return list.enumerated().map { i, e in item(e.0, minutesAgo: e.1, now: now, seq: 1 + i) }
    }

    private static func more(_ now: Date) -> [Item] {
        let list: [(Template, Int)] = [
            (.init(kind: .channelMention, who: "Adaeze Nwosu", channel: "design-review",
                   text: "@sam can you check if the empty state for the export page is technically doable? Figma link in the thread above."), 9),
            (.init(kind: .threadMention, who: "Kenji Mori", channel: "backend",
                   text: "+1 to Jonas, 5s felt short in staging. @sam you wrote the original, what was the reasoning?"), 11),
            (.init(kind: .threadMention, who: "Lukas Brandt", channel: "inc-2291",
                   text: "@sam can you be on standby for the ledger-worker rollback? I'll ping you before I start."), 24),
            (.init(kind: .dm, who: "Maya Okafor",
                   text: "Also, did you see my comment on the backoff cap? 2s might be too low for the bulk path."), 38),
            (.init(kind: .dm, who: "Maya Okafor",
                   text: "The bulk path retries up to 8 times, so with a 2s cap we hammer the db for a while."), 35),
            (.init(kind: .channelMention, who: "Ravi Shah", channel: "backend",
                   text: "@sam heads up, the nightly reconciliation job failed twice this week on the same shard."), 47),
            (.init(kind: .dm, who: "Elena Duarte",
                   text: "Thanks for the review yesterday! Pushed the changes, would love a second look when you can."), 55),
            (.init(kind: .threadMention, who: "Sofia Marchetti", channel: "design-review",
                   text: "@sam are the new spacing tokens safe to ship in the web build, or does anything still read the old ones?"), 88),
            (.init(kind: .channelMention, who: "Noor Haddad", channel: "eng-oncall",
                   text: "@sam you're on the rota for the 22nd, can you swap with Felix? He's out that week."), 120),
            (.init(kind: .groupDM, who: "Tomás Ferreira", members: ti,
                   text: "Also need the backfill estimate for the comms, roughly how long will 40k accounts take?"), 58),
            (.init(kind: .groupDM, who: "Oskar Weiss", members: ohf,
                   text: "Lunch Friday for Hana's last week? Sam, you in?"), 140),
            (.init(kind: .groupDM, who: "Felix Arnaud", members: ohf,
                   text: "I'm in. Somewhere near the office so Hana can pop back for her handover?"), 133),
            (.init(kind: .dm, who: "Felix Arnaud",
                   text: "Can I borrow you for 15 min tomorrow about the flaky integration tests?"), 190),
            (.init(kind: .channelMention, who: "Hana Kobayashi", channel: "backend",
                   text: "@sam I think your migration from last week dropped the index on `ledger_entries.account_id`, query plans look off."), 260),
            (.init(kind: .threadMention, who: "Priya Raman", channel: "incidents",
                   text: "@sam you're listed as the last deploy to `ledger-worker`, can you add what changed to the timeline?"), 19),
            (.init(kind: .dm, who: "Jonas Lindqvist",
                   text: "No rush, but the RFC on idempotency keys is ready for comments."), 1460),
        ]
        return list.enumerated().map { i, e in item(e.0, minutesAgo: e.1, now: now, seq: 100 + i) }
    }

    /// Alternates new rows with messages that land in a DM conversation already in the list.
    private static let arrivalTemplates: [Template] = [
        .init(kind: .threadMention, who: "Kenji Mori", channel: "backend",
              text: "@sam found the original ticket, it was 5s because of the Heroku limit. We're not on Heroku anymore."),
        .init(kind: .dm, who: "Maya Okafor",
              text: "Never mind the call, I left the question in the PR instead. Whenever you have a minute."),
        .init(kind: .channelMention, who: "Adaeze Nwosu", channel: "design-review",
              text: "@sam thanks! One more: can the table keep its scroll position when filters change?"),
        .init(kind: .groupDM, who: "Hana Kobayashi", members: ohf,
              text: "Booked a table for four at 12:30 on Friday."),
        .init(kind: .dm, who: "Lukas Brandt",
              text: "Rollback of ledger-worker is done, p95 is back under 300ms. Thanks for jumping on it."),
    ]

    /// Stable fictional ids, so one person keeps one photo and one DM channel.
    static func userId(_ name: String) -> String { "U0FAKE\(Portrait.hash(name) % 100_000)" }

    private static func item(_ t: Template, minutesAgo: Int, now: Date, seq: Int) -> Item {
        let date = now.addingTimeInterval(TimeInterval(-minutesAgo * 60 - seq % 7))
        let ts = String(format: "%.6f", date.timeIntervalSince1970)
        let channelId: String
        switch t.kind {
        case .dm: channelId = "D0FAKE\(Portrait.hash(t.who) % 10_000)"
        case .groupDM: channelId = "G0FAKE\(Portrait.hash(t.members.joined()) % 10_000)"
        default: channelId = "C0FAKE\(Portrait.hash(t.channel ?? "") % 10_000)"
        }
        let permalink = URL(string: "https://example.slack.com/archives/\(channelId)/p\(ts.replacingOccurrences(of: ".", with: ""))")
        return Item(channelId: channelId, channelName: t.channel.map { "#" + $0 }, ts: ts,
                    threadTs: t.kind == .threadMention ? ts : nil, kind: t.kind,
                    authorId: userId(t.who), authorName: t.who, participants: t.members,
                    participantIds: t.members.map(userId), date: date, text: t.text, permalink: permalink)
    }
}
