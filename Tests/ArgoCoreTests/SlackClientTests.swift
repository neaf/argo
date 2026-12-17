import Foundation
import Testing
@testable import ArgoCore

@Suite struct SlackClientTests {
    @Test func paginatesWithCursor() async throws {
        let page1 = try fixture("dms_page1"), page2 = try fixture("dms_page2")
        let tools = StubTools { name, args in
            if name == "portal_list_servers" { return serverListEnabled }
            guard case .string(let js)? = args["code"] else { return "" }
            return js.contains("Q1VSUkVOVF9QQUdFOjI=") ? page2 : page1
        }
        let client = SlackClient(tools: tools)
        let result = try await client.fetch(.dms, selfId: fixtureSelfId, after: 100)
        #expect(result.pages == 2)
        #expect(result.hits == 15)
        #expect(result.complete)
        #expect(result.newest == result.items.map(\.date).max())
        #expect(result.items.count == (SlackRules.includeBotFlaggedDMs ? 15 : 14))
        #expect(tools.toolNames == ["portal_list_servers", "portal_codemode_execute", "portal_codemode_execute"])
        #expect(tools.scripts.allSatisfy { (try? CodeMode.validate($0)) != nil })
    }

    @Test func stopsAtTenPagesAndSaysSo() async throws {
        let page1 = try fixture("dms_page1")  // always offers a next page
        let tools = StubTools { name, _ in name == "portal_list_servers" ? serverListEnabled : page1 }
        let result = try await SlackClient(tools: tools).fetch(.dms, selfId: fixtureSelfId, after: 100)
        #expect(result.pages == SlackClient.maxPages)
        #expect(!result.complete)
        #expect(result.newest != nil)
    }

    @Test func halvesPageSizeWhenTruncated() async throws {
        let full = try fixture("mentions")
        let tools = StubTools { name, args in
            if name == "portal_list_servers" { return serverListEnabled }
            guard case .string(let js)? = args["code"] else { return "" }
            return js.contains(#""limit":20"#) ? "[...]\n\n--- TRUNCATED ---\nResponse was ~9,000 tokens." : full
        }
        let result = try await SlackClient(tools: tools).fetch(.mentions, selfId: fixtureSelfId, after: 1)
        #expect(result.items.count == (SlackRules.includeBotFlaggedDMs ? 11 : 9))
        #expect(tools.scripts.last?.contains(#""limit":10"#) == true)
    }

    @Test func enablesSlackServerWhenOff() async throws {
        let tools = StubTools { name, _ in
            switch name {
            case "portal_list_servers": return "- Slack MCP (slack-mcp): ✗ disabled\n"
            case "portal_toggle_single_server": return "Server slack-mcp enabled."
            default: return try fixture("profile")
            }
        }
        let me = try await SlackClient(tools: tools).whoami()
        #expect(me.id == fixtureSelfId)
        #expect(tools.toolNames == ["portal_list_servers", "portal_toggle_single_server", "portal_codemode_execute"])
        let toggle = try #require(tools.calls.first { $0.0 == "portal_toggle_single_server" })
        #expect(toggle.1 == ["server_id": "slack-mcp", "action": "toggle"])
    }

    @Test func toggleAskingForSlackConsentSurfacesTheLink() async throws {
        let tools = StubTools { name, _ in
            name == "portal_list_servers" ? "- Slack MCP (slack-mcp): ✗ disabled\n"
                : "Authorization required: https://gw.example/oauth/slack?state=1"
        }
        await #expect(throws: GatewayError.slackAuthorization(URL(string: "https://gw.example/oauth/slack?state=1")!)) {
            _ = try await SlackClient(tools: tools).whoami()
        }
    }

    @Test func serverListOnlyCheckedOnce() async throws {
        let tools = StubTools { name, _ in name == "portal_list_servers" ? serverListEnabled : try fixture("profile") }
        let client = SlackClient(tools: tools)
        _ = try await client.whoami()
        _ = try await client.whoami()
        #expect(tools.toolNames.filter { $0 == "portal_list_servers" }.count == 1)
    }
}
