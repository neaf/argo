import ArgoCore
import Foundation

// argo-probe: check the gateway path from the terminal. Never prints tokens.

let usage = """
    usage: argo-probe [--gateway <address>] login | whoami | fetch [--since <unix ts>] | logout  [-v]
           argo-probe [--gateway <address>] tools <search script> | read <slack tool> '<json args>'  [-v]
           argo-probe --login-storage    prints where this build keeps the login: file or keychain
    The gateway is the one Argo's setup saved, unless --gateway names another.
    -v lists fetched items and prints the server's text on an error (it may echo your token).
    """

func jsonValue(_ any: Any) -> JSONValue {
    switch any {
    case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID(): return .bool(n.boolValue)
    case let n as NSNumber: return .number(n.doubleValue)
    case let s as String: return .string(s)
    case let a as [Any]: return .array(a.map(jsonValue))
    case let o as [String: Any]: return .object(o.mapValues(jsonValue))
    default: return .null
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("argo-probe: \(message)\n".utf8))
    exit(1)
}

var args = Array(CommandLine.arguments.dropFirst())
// Read by `scripts/bundle.sh` before anything else, so it reads no saved file.
if args.contains("--login-storage") {
    print(LoginStorage.kind.rawValue)
    exit(0)
}
let paths = ArgoPaths.live()
var endpoint: URL?
do { endpoint = try ConnectionFile(url: paths.connection).load()?.endpoint } catch {
    if !args.contains("--gateway") { fail("\(error); pass --gateway <address>") }
}
if let i = args.firstIndex(of: "--gateway") {
    guard i + 1 < args.count, let url = GatewayAddress.parse(args[i + 1]) else { fail("--gateway needs an address") }
    endpoint = url
    args.removeSubrange(i...(i + 1))
}
guard let command = args.first else { fail(usage) }
guard let endpoint else { fail("no gateway set up: open Argo once, or pass --gateway <address>") }
let verbose = args.contains("-v")
// The same vault as the app: a login here is stored under its own endpoint, so it never replaces
// the app's login for another gateway.
let gateway = Gateway(endpoint: endpoint, vault: LoginStorage.vault(paths: paths))
let slack = SlackReader(tools: gateway.mcp)

do {
    switch command {
    case "login":
        print("Opening the gateway sign-in in your browser…")
        try await gateway.auth.login { url in
            print("If no browser opened, visit: \(url.absoluteString)")
            Gateway.openInBrowser(url)
        }
        let place = LoginStorage.kind == .file ? "the dev login file" : "Keychain service dev.argo.gateway"
        print("signed in to \(endpoint.host ?? endpoint.absoluteString) (login saved to \(place))")

    case "logout":
        try await gateway.auth.signOut()
        print("signed out of \(endpoint.host ?? endpoint.absoluteString); other gateways' logins stay")

    case "whoami":
        let me = try await slack.whoami()
        print("\(me.name) (\(me.id))")

    case "fetch":
        var since = Int(Date().timeIntervalSince1970) - 24 * 3600
        if let i = args.firstIndex(of: "--since") {
            guard i + 1 < args.count, let value = Int(args[i + 1]) else { fail("--since needs a unix timestamp") }
            since = value
        }
        let me = try await slack.whoami()
        for query in SlackQuery.allCases {
            let result = try await slack.read(query, selfId: me.id, after: since)
            let newest = result.newest.map { String(Int($0.timeIntervalSince1970)) } ?? "-"
            let read = result.complete ? "all read" : "stopped at the page cap"
            print("\(query.rawValue): \(result.items.count) items (\(result.hits) hits, \(result.pages) pages, \(read)), newest hit \(newest)")
            if verbose {
                for item in result.items {
                    let preview = item.text.replacingOccurrences(of: "\n", with: " ").prefix(80)
                    let place = item.channelName ?? (item.participants.isEmpty ? "DM" : item.participants.joined(separator: ", "))
                    print("  \(item.kind.rawValue)\t\(item.ts)\t\(item.authorName)\t\(place)\t\(preview)")
                }
            }
        }

    case "tools":
        // Runs a search script over the gateway's code-mode tool catalogue (reads tool descriptions only).
        guard args.count >= 2 else { fail("tools needs a search script") }
        print(try await gateway.mcp.callTool(PortalTools.search, arguments: ["code": .string(args[1])]))

    case "read":
        // One Slack read/search tool call, checked by the read-only whitelist. Prints the raw result.
        guard args.count >= 3, let object = try? JSONSerialization.jsonObject(with: Data(args[2].utf8)) as? [String: Any]
        else { fail("read needs a tool name (e.g. slack_read_user_profile) and a JSON object of arguments") }
        print(try await slack.run(args[1], object.mapValues(jsonValue)))

    default:
        fail(usage)
    }
} catch GatewayError.signedOut {
    fail("signed out; run `argo-probe login`")
} catch let error as GatewayError {
    // A server's error text can echo the request, token included: only `-v` prints it.
    fail(verbose ? error.detail : "\(error) (add -v for the server's text)")
} catch {
    fail(String(describing: error))
}
