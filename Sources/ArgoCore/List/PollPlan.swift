import Foundation

/// When to read Slack and from where, one watermark per query. Pure: time is a parameter.
///
/// A query that read all its hits advances to the poll's start time, so a quiet week costs one
/// short read per poll. A query that stopped at the page cap advances only to the newest hit it
/// read and continues from there next poll, so no message is skipped.
public enum PollPlan {
    public static let interval: TimeInterval = 60
    /// Each read starts this long before the watermark, for search index lag
    /// (docs/Slack through the gateway.md "Timestamps"); `ListState.merge` drops the repeats.
    public static let overlap: TimeInterval = 120
    public static let firstRunLookback: TimeInterval = 24 * 3600
    public static let maxBackoff: TimeInterval = 15 * 60

    /// The `after` argument (unix seconds, inclusive) for one query.
    public static func after(_ query: SlackQuery, watermarks: [SlackQuery: Date], now: Date) -> Int {
        let start = watermarks[query] ?? now.addingTimeInterval(-firstRunLookback)
        return Int(start.addingTimeInterval(-overlap).timeIntervalSince1970)
    }

    /// The query's watermark after a read that began at `pollStart`. Never moves back.
    public static func advance(_ old: Date?, read: QueryRead, pollStart: Date) -> Date {
        let floor = old ?? pollStart.addingTimeInterval(-firstRunLookback)
        if read.complete { return max(floor, pollStart) }
        return max(floor, read.newest ?? floor)
    }

    /// Delay before the next poll after `failures` consecutive errors (0 = healthy): 60 s, then
    /// 2, 4, 8 minutes, capped at 15.
    public static func delay(afterFailures failures: Int) -> TimeInterval {
        guard failures > 0 else { return interval }
        return min(maxBackoff, interval * pow(2, Double(min(failures, 10))))
    }
}
