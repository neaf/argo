import Foundation

/// Where "Open in Slack" goes. The Slack desktop app opens on the message only with a team id:
/// `slack://channel?team=T…&id=<channel>&message=<ts>` (+ `thread_ts` for a thread reply).
/// Without a team id or the app, the https permalink opens instead.
public enum SlackLinks {
    /// The Slack desktop app's local state; only `workspaces[].id` and `.domain` are read.
    public static var rootStateURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Slack/storage/root-state.json")
    }

    /// The link for one message.
    public static func url(for item: Item, teamId: String?, slackAppInstalled: Bool) -> URL? {
        if slackAppInstalled, let teamId, !teamId.isEmpty, var c = URLComponents(string: "slack://channel") {
            c.queryItems = [
                URLQueryItem(name: "team", value: teamId),
                URLQueryItem(name: "id", value: item.channelId),
                URLQueryItem(name: "message", value: item.ts),
            ]
            if let thread = item.threadTs, thread != item.ts {
                c.queryItems?.append(URLQueryItem(name: "thread_ts", value: thread))
            }
            if let u = c.url { return u }
        }
        return item.permalink
    }

    /// The team id from the Slack app's `root-state.json`: the workspace whose domain matches the
    /// permalink host (`<domain>.slack.com`), or the only workspace. nil when unsure.
    public static func teamId(fromRootState data: Data, permalinkHost: String?) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let entries: [[String: Any]]
        switch root["workspaces"] {
        case let d as [String: Any]: entries = d.keys.sorted().compactMap { d[$0] as? [String: Any] }
        case let a as [[String: Any]]: entries = a
        default: return nil
        }
        let workspaces: [(id: String, domain: String?)] = entries.compactMap { e in
            guard let id = e["id"] as? String, id.hasPrefix("T") || id.hasPrefix("E") else { return nil }
            return (id, e["domain"] as? String)
        }
        if let host = permalinkHost?.lowercased(),
           let match = workspaces.first(where: { $0.domain.map { host == "\($0.lowercased()).slack.com" } ?? false }) {
            return match.id
        }
        return workspaces.count == 1 ? workspaces[0].id : nil
    }

    /// Reads the team id from the Slack app's file, if present.
    public static func readTeamId(permalinkHost: String?, from url: URL = rootStateURL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return teamId(fromRootState: data, permalinkHost: permalinkHost)
    }
}
