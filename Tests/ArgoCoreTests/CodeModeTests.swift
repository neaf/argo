import Foundation
import Testing
@testable import ArgoCore

@Suite struct CodeModeTests {
    @Test func buildsSearchScript() throws {
        let args = SlackRules.searchArguments(.mentions, selfId: "U1", after: 100, limit: 20, cursor: nil)
        let js = try CodeMode.script(tool: "slack_search_public_and_private", arguments: args)
        #expect(js.hasPrefix("async () => { return await codemode.slack_mcp_slack_search_public_and_private({"))
        #expect(js.contains(#""keywords":["<@U1>"]"#))
        #expect(!js.contains("filters"))
    }

    @Test func allowsReadAndSearchTools() throws {
        try CodeMode.validate("async () => codemode.slack_mcp_slack_read_thread({})")
        try CodeMode.validate("async () => codemode.slack_mcp_slack_read_user_profile({})")
        try CodeMode.validate(#"async () => codemode.slack_mcp_slack_search_users({q: "send it"})"#)
    }

    @Test(arguments: [
        "async () => codemode.slack_mcp_slack_send_message({channel_id: 'C1', message: 'hi'})",
        "async () => codemode.slack_mcp_slack_schedule_message({})",
        "async () => codemode.slack_mcp_slack_send_message_draft({})",
        "async () => codemode['slack_mcp_slack_send_message']({})",
        "async () => { const c = codemode; return c.x({}) }",
        "async () => codemode.linear_create_issue({})",
        "async () => { await codemode.slack_mcp_slack_read_thread({}); return postIt() }",
        "async () => codemode.slack_mcp_slack_read_thread({x: `${codemode.slack_mcp_slack_send_message({})}`})",
        "async () => eval('codemode.slack_mcp_slack_send_message({})')",
    ])
    func refusesAnythingElse(_ js: String) {
        #expect(throws: GatewayError.self) { try CodeMode.validate(js) }
    }

    @Test func refusesBuildingWriteToolScript() {
        #expect(throws: GatewayError.self) { try CodeMode.script(tool: "slack_send_message", arguments: [:]) }
    }

    @Test func searchArgumentsFollowGatewayNotes() {
        let mentions = SlackRules.searchArguments(.mentions, selfId: "U9", after: 5, limit: 20, cursor: "abc")
        #expect(mentions["keywords"] == [.string("<@U9>")])
        #expect(mentions["filters"] == nil)
        #expect(mentions["natural_language_query"] == "")
        #expect(mentions["response_format"] == "detailed")
        #expect(mentions["sort"] == "timestamp")
        #expect(mentions["cursor"] == "abc")

        let dms = SlackRules.searchArguments(.dms, selfId: "U9", after: 5, limit: 8, cursor: nil)
        #expect(dms["channel_types"] == "im,mpim")
        #expect(dms["filters"] == "-from:<@U9>")
        #expect(dms["include_bots"] == false)
        #expect(dms["keywords"] == nil)
        #expect(dms["limit"] == 8)
        #expect(dms["after"] == 5)
    }
}
