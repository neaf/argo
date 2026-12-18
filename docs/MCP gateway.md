# MCP gateway

Argo reads Slack through an MCP gateway that runs in "code mode": the gateway hides its upstream servers behind a few portal tools and runs a short JavaScript function against them. The gateway is also its own OAuth authorization server. This doc covers the gateway's tool surface, its sign-in and its transport. The Slack tools inside code mode are in [Slack through the gateway](Slack%20through%20the%20gateway.md).

Examples use the fictional host `gateway.example`.

## What Argo needs from a gateway

- It speaks MCP over streamable HTTP at an `https` address. Plain `http` is accepted only on `localhost`.
- It signs you in with OAuth itself: dynamic client registration for a public client, PKCE, and a redirect to `http://127.0.0.1`.
- It runs in code mode and offers the portal tools `portal_list_servers`, `portal_toggle_single_server` and `portal_codemode_execute`.
- Its Slack server has the id `slack-mcp` and offers the tools `slack_read_user_profile`, `slack_search_public_and_private` and `slack_search_users`.

No gateway product is named here as tested. Argo cannot use Slack's own MCP server directly: [Slack through the gateway](Slack%20through%20the%20gateway.md) "Slack's own MCP server" says why.

## Portal tools

`tools/list` on the gateway returns only portal tools. Source: a live `tools/list` capture against a working gateway (not published, as it names the host). Code: the names, the server list parse and the toggle are all in `Sources/ArgoCore/Gateway/PortalTools.swift` `PortalTools`.

| Tool | Arguments | Answer | Argo's use |
|---|---|---|---|
| `portal_list_servers` | none | text, one line per server | find the Slack server and whether it is on |
| `portal_toggle_single_server` | `server_id`, `action: "toggle"` | text; may hold an https link | switch the Slack server on |
| `portal_toggle_servers` | not used | | |
| `portal_codemode_search` | `code` | JSON | list upstream tools (`await codemode.tools()` gives `[{name, description, inputSchema}]`); used by hand only |
| `portal_codemode_execute` | `code`: `async () => { … }` | the function's return value as JSON text | every Slack read |

The Slack server's id is `slack-mcp`. Its line in `portal_list_servers` reads `- Slack MCP (slack-mcp): ✓ enabled`. Argo treats a line with `✓` or ending in ` enabled` as on, any other line with `(slack-mcp):` as off, and no such line as "this gateway has no Slack". The wording of the off line is `unverified`: the tests use `✗ disabled` as a guess (check: `portal_list_servers` on a login with Slack switched off). Code: `PortalTools.serverState`.

Argo checks after sign-in that `tools/list` holds `portal_codemode_execute` and `portal_list_servers`, reading every page of it ("MCP transport" below). Code: `PortalTools.offersCodeMode`; `Sources/ArgoCore/Slack/SlackAccess.swift` `SlackAccess.confirm`.

Whether a fresh OAuth client starts with `slack-mcp` on or off is `unverified` (check: a first `argo-probe login` with a new client, then `portal_list_servers`).

### Switching Slack on

- Symptom: after switching `slack-mcp` on, Slack reads still fail, or the server is off again.
- Cause: the toggle may answer with an https link to Slack's own consent page; Slack answers only after the person approves there. The tool toggles rather than sets, so a second call can switch the server off again.
- Workaround: toggle only a server the list just showed as off, and at most once per check. Take the first `https://…` in the toggle's answer as the consent link and open it. An answer without a link says nothing reliable, so read `portal_list_servers` again: the server must now be on, else the check ends as "this gateway has no Slack". While the consent page is open, only re-read `portal_list_servers` and call the profile tool; never toggle again. A Slack reader runs this check once before its first Slack call; calls that arrive meanwhile wait for the same check, and a failed check runs again on the next call.
- Code: `PortalTools.toggle`, `PortalTools.consentLink`; callers `Sources/ArgoCore/Slack/SlackAccess.swift` `SlackAccess.confirm`, `SlackAccess.switchOn`, `SlackAccess.answers` and `Sources/ArgoCore/Slack/SlackReader.swift` `SlackReader.ensureSlackServer`. Tests `SlackAccessTests`, `SlackReaderTests` in `Tests/ArgoCoreTests/SlackTests.swift`, `PortalTests` in `Tests/ArgoCoreTests/GatewayTests.swift`.

## Code mode execute

| Fact | Value | Source |
|---|---|---|
| Call | `tools/call portal_codemode_execute {code}` | live capture; `Sources/ArgoCore/Slack/CodeMode.swift` `CodeMode.script` |
| Upstream call inside | `await codemode.slack_mcp_<tool>(args)` returns the tool's MCP content array `[{type: "text", text}]` | live capture; fixtures in `Tests/ArgoCoreTests/Fixtures/` |
| Parallel upstream calls | at most 4 per execute | live capture; `CodeMode.maxParallelCalls` |
| Upstream error | rejects that call's promise only; `Promise.allSettled` keeps the others | live capture; `CodeMode.batchScript` |
| Result size | cut at about 8k tokens, followed by `--- TRUNCATED ---` and a sentence such as `Response was ~8,337 tokens.` | live capture; `Tests/ArgoCoreTests/SlackTests.swift` |

Whether the portal can expose Slack tools directly, outside code mode, is `unverified` (check: the gateway's documentation or its admin settings).

### Truncated execute results

- Symptom: an execute result does not parse as JSON.
- Cause: the gateway cuts any execute result at about 8k tokens and appends `--- TRUNCATED ---`.
- Workaround: one Slack query per execute. On the marker, halve the search page size (down to 2) and send the page again. The smaller size holds for the rest of that query's read in that poll only; the next read starts at 20 again. A page cut at size 2 is an error for that poll.
- Code: `Sources/ArgoCore/Slack/SlackParser.swift` `SlackParser.unwrapExecuteResult`; `Sources/ArgoCore/Slack/SlackReader.swift` `SlackReader.read`, `SlackReader.searchPage`; tests `halvesPageSizeWhenTruncated`, `smallerPageSizeLastsOneRead` in `Tests/ArgoCoreTests/SlackTests.swift`.

## Address check before sign-in

Setup checks a typed address before it opens a browser. Code: `Sources/ArgoCore/Gateway/AddressCheck.swift` `AddressCheck.check`, `AddressCheck.probe`; tested with stubs in `Tests/ArgoCoreTests/GatewayTests.swift`.

### Address rules

Before the check, the typed text must be an address Argo will keep. Code: `Sources/ArgoCore/Gateway/GatewayAddress.swift` `GatewayAddress.parse`.

| Typed | Result |
|---|---|
| a bare host such as `gateway.example/mcp` | `https://` is added |
| spaces or newlines around it | trimmed |
| upper-case host | lowercased |
| a `#fragment` | dropped |
| inner spaces, another scheme (`ftp://`), a host without a dot other than `localhost` | refused |
| `http://` to any host but `localhost`, e.g. `http://gateway.example` | refused: the bearer token would travel in clear text |
| `http://localhost:8080/mcp` | kept, for a gateway on the same Mac |
| a user or password part, e.g. `https://user:pw@gateway.example` | refused: it is a secret, and the address is saved in `connection.json` and shown in setup |

| Step | Request | A gateway answers |
|---|---|---|
| 1 | `POST <address>` with an MCP `initialize`, no token | `401`, `WWW-Authenticate: Bearer realm="OAuth", error="invalid_token", resource_metadata="<origin>/.well-known/oauth-protected-resource/mcp"` |
| 2 | `GET <origin>/.well-known/oauth-protected-resource<MCP path>` | JSON with `authorization_servers: [<issuer>]` |
| 3 | `GET <issuer origin>/.well-known/oauth-authorization-server<issuer path>` (RFC 8414) | JSON with `authorization_endpoint`, `token_endpoint`, `registration_endpoint` |

Source: live capture of step 1; steps 2 and 3 from `Sources/ArgoCore/Gateway/OAuthClient.swift` `OAuthClient.issuer`, `OAuthClient.metadata` and stub tests in `Tests/ArgoCoreTests/GatewayTests.swift`.

Argo checks only that the challenge starts with `Bearer`, in any letter case; it builds the protected-resource URL itself and does not read `resource_metadata`. There is no OpenID Connect discovery fallback. A bare host (no path) is also tried at `<origin>/mcp`, the usual MCP path. A host that answers but fails a step is "not an MCP gateway"; no answer at all is "unreachable", also when the network drops after step 1's `401`. The unauthenticated `initialize` times out after 10 s, the metadata requests after 30 s. The metadata is read with a throwaway OAuth client that keeps its login in memory, so the check never writes a login.

## OAuth sign-in

The gateway is its own authorization server. Source: its published metadata (live capture); code `Sources/ArgoCore/Gateway/OAuthClient.swift` `OAuthClient`.

| Item | Value |
|---|---|
| Endpoints | `/authorize`, `/token`, `/register`, revocation, on the gateway's origin |
| Client registration | dynamic (RFC 7591), a new client per sign-in |
| Client type | public: `token_endpoint_auth_method: none` |
| Grants | `authorization_code`, `refresh_token` |
| PKCE | `S256`, 32 random bytes as verifier |
| Scopes | none advertised; Argo sends none |
| `state` | 16 random bytes, checked on the redirect |
| Redirect | `http://127.0.0.1:<random port>/callback` |
| `resource` | the MCP endpoint, sent on authorize, token and refresh (RFC 8707) |
| Fallback endpoints | `<origin>/authorize`, `/token`, `/register` when no metadata is published |

Registration request body: `client_name: "Argo"`, `redirect_uris: [<redirect>]`, `grant_types: ["authorization_code", "refresh_token"]`, `response_types: ["code"]`, `token_endpoint_auth_method: "none"`. The answer's `client_id` is all Argo keeps.

Not settled by a recorded capture, each `unverified`:
- That the gateway accepts and honours `resource`, and the access and refresh token lifetimes (check: `argo-probe login`, then read the token response's `expires_in` and the next refresh).
- That every loopback port is accepted (check: two logins and the registered `redirect_uris`); logins through random ports work in daily use.

Requests for discovery, registration and tokens time out after 30 s (`RequestTimeout.oauth`). The browser wait times out after 300 s (`OAuthClient.signInTimeout`). A cancel at any step ends the sign-in at once and writes no login, also when it lands while setup shows its Keychain line, after the tokens arrived. Tested with stubs in `Tests/ArgoCoreTests/GatewayTests.swift`.

### Signed out or not

| Token endpoint answers | Argo does |
|---|---|
| `200` with `access_token` | stores the new tokens; a missing `refresh_token` keeps the old one |
| an OAuth error body with `invalid_grant` or `invalid_client` | the login is gone: deletes this endpoint's login and shows signed out |
| any other failure, a bare HTTP 401 included | transient: the login stays, the window says "Can't check Slack right now." and the poll backs off (2, 4, 8, then 15 minutes) |

`invalid_grant` (the grant or refresh token is invalid, expired or revoked) and `invalid_client` are the token endpoint's error codes in [RFC 6749 section 5.2](https://www.rfc-editor.org/rfc/rfc6749#section-5.2). A bare 401 can come from a proxy or an outage in front of the gateway, so it says nothing about the refresh token. Code: `OAuthClient.tokenRequest`, `OAuthClient.performRefresh`, `UserMessage(pollError:host:)`; test `aBare401FromTheTokenEndpointBacksOff` in `Tests/ArgoCoreTests/SessionTests.swift`.

Concurrent refreshes share one request. A sign-out while a refresh runs wins: the refresh finds its endpoint deleted and stores nothing ([Keychain and code signing](Keychain%20and%20code%20signing.md) "Stored logins").

### Loopback redirect

Argo listens on `127.0.0.1`, port chosen by the system, with Network.framework's `NWListener`. The browser opens through `/usr/bin/open <url>`, so the core library needs no AppKit. Code: `Sources/ArgoCore/Gateway/LoopbackServer.swift` `LoopbackServer`; `Sources/ArgoCore/Gateway/Gateway.swift` `Gateway.openInBrowser`; tested with a real listener in `Tests/ArgoCoreTests/GatewayTests.swift`.

| Request | Answer | The wait |
|---|---|---|
| `/callback` with the sign-in's `state` and a non-empty `code` | 200, "Argo is signed in." | ends: Argo exchanges the code |
| `/callback` with the sign-in's `state` and an `error` | 200, "Argo is not signed in." and a line to try again in Argo | ends: the sign-in fails |
| anything else: another path, no or another `state`, neither `code` nor `error`, or any request after the one that ended the wait | 404 | goes on |

A stray local request or a browser prefetch therefore cannot end the sign-in. Argo reads each request until its first line ends (at most 64 KB), so a request line split over several packets still counts. The listener start ends on every listener state (ready, failed, waiting, cancelled), and a cancel that lands before the wait begins still ends it.

## MCP transport

Streamable HTTP, JSON-RPC 2.0. Code: `Sources/ArgoCore/Gateway/MCPClient.swift` `MCPClient`.

| Message or header | Fields | Meaning |
|---|---|---|
| `initialize` | `protocolVersion: "2025-06-18"`, `capabilities: {}`, `clientInfo: {name: "argo", version}` | opens a session; the address check sends the same params (`MCPClient.initializeParams`) |
| `notifications/initialized` | none | sent once after `initialize` |
| `tools/call` | `name`, `arguments` | answer `result.content[]` of `{type: "text", text}`; `isError: true` marks a tool error |
| `tools/list` | `cursor` for later pages | `result.tools[]` with `name`; `result.nextCursor` while more pages follow |
| `Accept` | `application/json, text/event-stream` | the server may answer either |
| `Authorization` | `Bearer <access token>` | every request |
| `Mcp-Session-Id` | from the server's answer | echoed on every later request |
| `MCP-Protocol-Version` | the `protocolVersion` the server answered | echoed on every later request |

| Answer | Argo does |
|---|---|
| `Content-Type: text/event-stream` | reads the whole body (complete when the stream closes), joins `data:` lines per event, takes the message whose `id` matches the request; notifications in the stream are skipped |
| JSON object or array | takes the message whose `id` matches |
| 401 | refreshes the token once and retries; a second 401 means signed out |
| 404 on a request that carried a session id | the session expired: initialize again once and retry; a second 404 ends the call with an HTTP 404 error and forgets that session too, so the next call opens a fresh one |
| 404 on `notifications/initialized` | the new session dropped at once: one more `initialize` and notification; a second 404 ends the call with an HTTP 404 error, and the next call opens a fresh session |

An error's text (`GatewayError.description`) holds the HTTP status or JSON-RPC code, never the body or message the server sent: a server may echo the request, bearer token included. `GatewayError.detail` adds that text, cut to 200 or 300 characters; only `argo-probe -v` prints it.

One session per client: callers that arrive while `initialize` is still running wait for it and share its session, so two first calls at once send one `initialize` (`MCPClient.ensureSession`). `tools/list` is read page by page while `nextCursor` is set, up to 20 pages (`MCPClient.maxToolPages`), so portal tools on a later page are found. Tested with stubs in `Tests/ArgoCoreTests/MCPTests.swift`.

MCP requests time out after 90 s. Every request in `Sources/ArgoCore/Gateway/` is built with `URLRequest.gateway` and one of the timeouts in `RequestTimeout` (`Sources/ArgoCore/Gateway/HTTP.swift`): 10 s for the address check, 30 s for OAuth, 90 s for MCP. Profile photo downloads use the same helper with 20 s ([Data files](Data%20files.md) "Avatars"). None falls back to URLSession's 60 s default. The meaning of 404 with a session id follows the MCP specification's streamable HTTP transport, version `2025-06-18`; this reading is `unverified` (check: the "Session Management" part of the MCP specification, streamable HTTP transport).
