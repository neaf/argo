import Foundation

/// Builds the JavaScript sent to `portal_codemode_execute` and refuses any script that could
/// reach a Slack write tool. Argo is read-only: only `slack_read_*` and `slack_search_*` pass.
public enum CodeMode {
    public static let toolPrefix = "slack_mcp_"
    static let forbiddenWords = ["send", "schedule", "draft", "post", "react", "delete", "update", "mark", "write",
                                 "eval", "Function", "globalThis", "import", "require"]

    /// One upstream call whose content array is returned unchanged.
    public static func script(tool: String, arguments: [String: JSONValue]) throws -> String {
        let args = try JSONSerialization.data(withJSONObject: JSONValue.object(arguments).foundation,
                                              options: [.sortedKeys, .withoutEscapingSlashes])
        let js = "async () => { return await codemode.\(toolPrefix)\(tool)(\(String(decoding: args, as: UTF8.self))); }"
        try validate(js)
        return js
    }

    /// The gateway runs at most this many upstream calls in parallel per execute.
    public static let maxParallelCalls = 4

    /// Up to four calls of one tool in parallel. Returns an array in call order: each call's
    /// content array, or null where that call rejected (one failure does not fail the others).
    public static func batchScript(tool: String, argumentsList: [[String: JSONValue]]) throws -> String {
        guard !argumentsList.isEmpty, argumentsList.count <= maxParallelCalls else {
            throw GatewayError.forbiddenCode("batch of \(argumentsList.count) calls")
        }
        let calls = try argumentsList.map { arguments in
            let args = try JSONSerialization.data(withJSONObject: JSONValue.object(arguments).foundation,
                                                  options: [.sortedKeys, .withoutEscapingSlashes])
            return "codemode.\(toolPrefix)\(tool)(\(String(decoding: args, as: UTF8.self)))"
        }
        let js = "async () => { const rs = await Promise.allSettled([\(calls.joined(separator: ", "))]); "
            + "return rs.map(r => r.status === \"fulfilled\" ? r.value : null); }"
        try validate(js)
        return js
    }

    /// Every `codemode` reference must be a direct call to an allowed tool, and the script
    /// outside string literals must not name anything that writes.
    public static func validate(_ js: String) throws {
        // Template literals can run code inside `${}`; Argo's scripts never need them.
        guard !js.contains("`") else { throw GatewayError.forbiddenCode("template literal") }
        let code = stripStringLiterals(js)
        let refs = code.ranges(of: "codemode").count
        let calls = code.matches(of: #/codemode\.([A-Za-z0-9_]+)\s*\(/#)
        guard refs == calls.count else { throw GatewayError.forbiddenCode("indirect access to codemode") }
        for call in calls {
            let name = String(call.output.1)
            guard name.wholeMatch(of: #/slack_mcp_slack_(read|search)_[a-z_]+/#) != nil else {
                throw GatewayError.forbiddenCode("tool \(name) is not a Slack read/search tool")
            }
        }
        let lowered = code.lowercased()
        for word in forbiddenWords where lowered.contains(word.lowercased()) {
            throw GatewayError.forbiddenCode("script mentions \(word)")
        }
    }

    /// Replaces the contents of "…", '…' and `…` literals with nothing, keeping the quotes.
    static func stripStringLiterals(_ js: String) -> String {
        var out = ""
        var quote: Character?
        var escaped = false
        for ch in js {
            if let q = quote {
                if escaped { escaped = false; continue }
                if ch == "\\" { escaped = true; continue }
                if ch == q { quote = nil; out.append(ch) }
                continue
            }
            if ch == "\"" || ch == "'" || ch == "`" { quote = ch }
            out.append(ch)
        }
        return out
    }
}
