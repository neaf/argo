import ArgoCore
import Foundation

// argo-probe: check the gateway path from the terminal. Never prints tokens.

let usage = """
    usage: argo-probe [--gateway <address>] login | whoami | fetch [--since <unix ts>] [-v] | logout
    The gateway is the one Argo's setup saved, unless --gateway names another.
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("argo-probe: \(message)\n".utf8))
    exit(1)
}

var args = Array(CommandLine.arguments.dropFirst())
var endpoint = ConnectionStore().load()?.endpoint
if let i = args.firstIndex(of: "--gateway") {
    guard i + 1 < args.count, let url = GatewayAddress.parse(args[i + 1]) else { fail("--gateway needs an address") }
    endpoint = url
    args.removeSubrange(i...(i + 1))
}
guard let command = args.first else { fail(usage) }
guard let endpoint else { fail("no gateway set up: open Argo once, or pass --gateway <address>") }
let verbose = args.contains("-v")
let gateway = Gateway(endpoint: endpoint)

do {
    switch command {
    case "login":
        print("Opening the gateway sign-in in your browser…")
        try await gateway.auth.login { url in
            print("If no browser opened, visit: \(url.absoluteString)")
            Gateway.openInBrowser(url)
        }
        print("signed in (credentials saved to Keychain service dev.argo.gateway)")

    case "logout":
        try await gateway.auth.signOut()
        print("signed out")

    case "whoami":
        let me = try await gateway.slack.whoami()
        print("\(me.name) (\(me.id))")

    case "fetch":
        var since = Int(Date().timeIntervalSince1970) - 24 * 3600
        if let i = args.firstIndex(of: "--since") {
            guard i + 1 < args.count, let value = Int(args[i + 1]) else { fail("--since needs a unix timestamp") }
            since = value
        }
        let me = try await gateway.slack.whoami()
        for query in SlackRules.Query.allCases {
            let result = try await gateway.slack.fetch(query, selfId: me.id, after: since)
            let newest = result.items.map(\.ts).max { (Double($0) ?? 0) < (Double($1) ?? 0) } ?? "-"
            print("\(query.rawValue): \(result.items.count) items (\(result.hits) hits, \(result.pages) pages), newest ts \(newest)")
            if verbose {
                for item in result.items {
                    let preview = item.text.replacingOccurrences(of: "\n", with: " ").prefix(80)
                    let place = item.channelName ?? (item.participants.isEmpty ? "DM" : item.participants.joined(separator: ", "))
                    print("  \(item.kind.rawValue)\t\(item.ts)\t\(item.authorName)\t\(place)\t\(preview)")
                }
            }
        }

    default:
        fail(usage)
    }
} catch GatewayError.signedOut {
    fail("signed out; run `argo-probe login`")
} catch {
    fail(String(describing: error))
}
