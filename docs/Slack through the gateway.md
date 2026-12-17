# Slack through the gateway

Inside the gateway's code mode, Slack's MCP server is reachable as `codemode.slack_mcp_<tool>(args)`. Argo calls only Slack's read and search tools there. How code mode itself works (execute, the 4-call limit, truncation) is in [MCP gateway](MCP%20gateway.md) "Code mode execute".

Facts below come from read-only probes through a live gateway (the captures are not published: they name a real host and real people), the fixtures in `Tests/ArgoCoreTests/Fixtures/` (fictional data in the captured format) and the code named per section. Nothing was ever sent to Slack.

## Tools

| Tool | Arguments Argo sends | Argo's use |
|---|---|---|
| `slack_read_user_profile` | `response_format: "detailed"`, no `user_id` (means the caller) | who the user is |
| `slack_search_public_and_private` | see "Search arguments" | mentions and DMs since a time |
| `slack_search_users` | `keywords: ["<@U…>"]`, `natural_language_query: "<@U…>"`, `response_format: "detailed"` | profile photo URL |
| `slack_read_channel` | `channel_id` (a D… id, or a user id for that DM), `oldest`, `latest`, `limit` (100 at most), `cursor` | `argo-probe` only |
| `slack_read_thread`, `slack_list_user_channels` | | not used; `slack_list_user_channels(types: "im,mpim")` has no last-activity time, so it cannot find new DMs |

Every Slack call goes through `Sources/ArgoCore/Slack/SlackReader.swift` `SlackReader` (`whoami`, `read` for one query, `avatars`, and `run` for `argo-probe read`). Before its first call a reader makes sure the gateway's Slack server is on, through `Sources/ArgoCore/Slack/SlackAccess.swift` `SlackAccess` ([MCP gateway](MCP%20gateway.md) "Switching Slack on"); setup uses `SlackAccess` too. Its errors are `SlackError` (script refused, Slack approval needed, no Slack server) and `SlackFormatError` (the result's format).

Slack's server also has write tools (`send_message`, `schedule_message`, `send_message_draft` and more). Argo never calls them: every script passes a validator that allows only direct calls to `slack_mcp_slack_read_*` and `slack_mcp_slack_search_*` and refuses words that could write or evaluate code. Code: `Sources/ArgoCore/Slack/CodeMode.swift` `CodeMode.validate`.

## Who am I

The profile answer is a JSON object whose `result` is text with one `Field: value` per line. Source: fixture `profile.txt`; code `Sources/ArgoCore/Slack/SlackParser.swift` `SlackParser.parseProfile`.

| Line | Use |
|---|---|
| `User ID: U…` | the user's id, required |
| `Display Name:`, `Real Name:`, `Username:` | the name, first non-empty in this order, else the id |

The profile has no photo field.

## Search arguments

Code: `Sources/ArgoCore/Slack/SlackRules.swift` `SlackRules.searchArguments`.

| Argument | Mentions query | DM query | Meaning |
|---|---|---|---|
| `keywords` | `["<@U…>"]` (the user) | | words every hit must hold; several keywords are AND'd, `OR` does not work |
| `filters` | | `-from:<@U…>` (not from the user) | search modifiers |
| `channel_types` | | `im,mpim` | DMs and group DMs |
| `include_bots` | | `false` | see "Bot messages" |
| `natural_language_query` | `""` | `""` | empty for a filter-only search |
| `after` | unix seconds | unix seconds | inclusive lower bound |
| `before` | not sent | not sent | inclusive upper bound |
| `sort`, `sort_dir` | `timestamp`, `asc` | same | oldest first |
| `limit` | 20 | 20 | the maximum per page; smaller for the rest of one read after a cut result ([MCP gateway](MCP%20gateway.md) "Truncated execute results"). `SlackReader.read` pages until no cursor or 10 pages |
| `cursor` | from the last page | same | next page |
| `response_format` | `detailed` | same | the block format below |

### A user id in `filters` is dropped

- Symptom: a mentions search with `filters: "<@U…>"` returns every recent message.
- Cause: the search drops a user id in `filters` without an error. Cause inside Slack unknown.
- Workaround: put `<@U…>` in `keywords`.
- Code: `SlackRules.searchArguments`, case `mentions`.

The sender filter `-from:<@U…>` in `filters` does work per the probe, but no recorded capture shows it: `unverified` (check: `argo-probe fetch --since <ts> -v` on a DM the user sent, which must not come back).

### Bot messages

- Symptom: DM search with `include_bots: false` still returns hits marked `[BOT]`; one was a person's reminder sent through an assistant app. Bot-flagged DMs also come back in the mentions query.
- Cause: unknown; the flag does not filter as its description says.
- Workaround: none needed for Argo's rules: bot-flagged DMs are shown like any other DM. `include_bots: false` stays in the DM query.
- Code: `SlackRules.includeBotFlaggedDMs`, `SlackRules.item`; fixtures `dms_page2.txt` (last hit) and `mentions.txt`; test `botFlaggedDMs` in `Tests/ArgoCoreTests/SlackTests.swift`.

## Search result format

The search answer is a JSON object inside the tool's text, with string fields `results` and `pagination_info`. Values are markdown, not structured fields, so Argo parses text. Only `SlackParser` knows this format. Source: fixtures `mentions.txt`, `dms_page1.txt`, `dms_page2.txt`; code `Sources/ArgoCore/Slack/SlackParser.swift`.

`results` holds one block per hit, each starting with `### Result n of m`:

| Line | Example | Meaning |
|---|---|---|
| `Channel:` | `Channel: #team-orchid (ID: C…)` | a channel, or `Channel: DM (ID: D…)` for a DM |
| `Participants:` | `Name (ID: U…), Name (ID: U…)` | DMs only; marks the hit as a DM |
| `From:` | `Name <name@example.com> (ID: U…) [BOT]` | sender; the email part and `[BOT]` are optional |
| `Time:` | `2030-01-14 11:15:32 CET` | local time zone; Argo uses `Message_ts` instead |
| `Message_ts:` | `1797243332.356739` | the message ts |
| `Permalink:` | `[link](https://example-org.slack.com/archives/C…/p…?thread_ts=…&cid=…)` | the only place a thread ts appears |
| `Reply count:` | | on a thread parent |
| `Text:` | then lines quoted with `> ` | the message in Slack markup |
| `Context before:`, `Context after:`, `---` | | end of the text |

| Fact | Value |
|---|---|
| Thread | no thread field; a reply's `thread_ts` is only in the permalink query. A thread parent has `thread_ts == ts` and a `Reply count:` line |
| Next page | the cursor appears only inside the sentence "For the next page of results use cursor `…`" in `pagination_info` |
| Total count | none |
| Slack error | the tool answers plain text instead of JSON |

### Message markup

A hit's text is Slack's message markup, not rendered text. Source: fixtures; [Slack message formatting](https://docs.slack.dev/messaging/formatting-message-text). Code: `Sources/ArgoCore/Presentation/TextPreview.swift` `TextPreview.parse`; tests in `Tests/ArgoCoreTests/TextPreviewTests.swift`.

| Markup | Meaning | Argo's preview |
|---|---|---|
| `<@U…\|Name>` | user mention; the name part may be missing | bold `@Name`, `@someone` without a name |
| `<#C…\|name>` | channel link | `#name` |
| `<!here>`, `<!channel>`, `<!everyone>` | broadcast mentions | bold `@here` |
| `<!subteam^S…\|@handle>` | user group mention; the handle part is often missing | bold `@handle`, `@group` without one |
| `<!date^<unix>^<format>\|fallback>` | a date shown in the reader's time zone; the part after `\|` is the text for clients that cannot format it | the fallback, plain |
| `<https://…\|label>` | link with a label | the label, else the address |
| `&lt;`, `&gt;`, `&amp;` | escaped `<`, `>`, `&` | decoded, `&amp;` last |
| `&quot;`, `&#39;` | `"` and `'` | decoded; whether search results carry them is `unverified` (check: `argo-probe read` on a message with quotes) |
| `*bold*` | bold | stars removed |
| triple backticks | code block | the first one is the row's snippet; all are cut from the preview |
| single backticks | inline code | mono |

A bare `@handle` in the text is bold too, except right after a letter, digit or `.`, `_`, `%`, `+`, `-`: that is an email address (`ana@corp.example`). Previews are parsed once per message id when the message reaches the list (`PreviewCache`), not when a row is drawn.

### Group DMs

The group DM format is assumed, not captured: `unverified` (check: capture a real group DM hit with `argo-probe read`). Argo treats a hit as a group DM when it has a `Participants:` line with more than one other person, a channel named `#mpdm-…`, or a DM channel id that does not start with `D`. Code: `SlackParser.parseBlock`; `SlackRules.item`; test `groupDM` in `Tests/ArgoCoreTests/SlackTests.swift` ("format partly assumed").

## Timestamps

| Value | Format | Source |
|---|---|---|
| Message `ts` | decimal string, `seconds.microseconds` | Slack's search tool description (probe) |
| `after`, `before` | unix seconds, inclusive | Slack's search tool description (probe) |

How far the search index lags behind live Slack is `unverified` (check: post a test DM to yourself from another account and poll the DM query every 10 s until it appears). Argo reads each search from 120 s before its own watermark to cover a short lag. Code: `Sources/ArgoCore/List/PollPlan.swift` `PollPlan.overlap`.

## Profile photos

Code: `Sources/ArgoCore/Slack/AvatarLookup.swift` `AvatarLookup`; cache in [Data files](Data%20files.md) "Avatars".

| Fact | Value | Source |
|---|---|---|
| Lookup | `slack_search_users` with `<@U…>` in both `keywords` and `natural_language_query`; a plain id finds nothing; there is no `query` argument | probe |
| Answer | one result of about 550 characters with `Profile Pic: [Photo](https://avatars.slack-edge.com/<date>/<num>_<hash>_original.<ext>)` | probe |
| Several results | the photo comes only from the `### Result` block whose `User ID:` is exactly the asked id (`U1` is not `U12`); that block without a photo means no photo. An answer with no `User ID:` line is taken as the one user asked for | `AvatarLookup.photoURL`; test `photoComesFromTheAskedUsersBlock` |
| Unknown id | rejects only its own call with `user_not_found` | probe |
| Rejected call | `null` in its place of the batch result; Argo reads it as a failed lookup and asks again at the next refresh, never as "no photo" | `AvatarLookup.parse`; test `rejectedLookupIsRetriedAtTheNextRefresh` |
| Batch | 4 lookups per execute with `Promise.allSettled` | probe; `CodeMode.batchScript` |
| Photo URL | public: an unauthenticated GET answers 200 | probe |
| Sizes | replace `_original` with `_48`, `_72`, `_192` or `_512`; `_72` is about 12 KB, `_original` about 1.2 MB | probe; `AvatarLookup.sized` |
| No photo | a URL on another host (a Gravatar default) means the person set no Slack photo | tests `parsesPhotosAndSizesThem`, `gravatarURLCachesNone` in `Tests/ArgoCoreTests/SlackTests.swift` |
| Bots | no search result and no B… ids anywhere | probe |
| System sender | `U00`, never looked up | probe; `AvatarCache.isLookupable` |

## User groups

The gateway's Slack server has no user-group tool, so Argo cannot list the groups a user belongs to. Mentions of a user group are not included in Argo's list. Source: probe of `codemode.tools()`:
- `slack_read_user_profile` has no group fields, `slack_search_users` returns no groups, and `slack_list_channel_members` rejects a group id ("value is not a channel ID").
- A group mention in result text is `<!subteam^S…>` without a `|@handle` part.
- A search with the bare group id `S…` as keyword finds that group's mentions; `<!subteam^S…>` and `@handle` find nothing.
- `filters: "mentions:me"` gives direct mentions; whether it includes group mentions is `unverified` (check: a search with that filter in a week with a known group mention).

Listing a user's groups needs a Slack token with `usergroups:read`, which this gateway does not offer.

## Slack's own MCP server

Slack runs its own MCP server at `https://mcp.slack.com/mcp`. Argo cannot connect to it directly, so it needs a gateway. Source: [Slack MCP server docs](https://docs.slack.dev/ai/mcp-server), read without a Slack account; an anonymous POST to the server and its published metadata.

| Fact | Value | Source |
|---|---|---|
| Transport | JSON-RPC 2.0 over streamable HTTP; no SSE | MCP server docs |
| Dynamic client registration | not supported; no `registration_endpoint` in its metadata | MCP server docs; metadata |
| Client | must be a registered Slack app with a fixed app id, hardcoded in the client | MCP server docs |
| App types allowed | Marketplace apps and internal apps only; unlisted apps cannot use it | MCP server docs; [app types](https://docs.slack.dev/app-management/distribution.md#app-types) |
| Unauthenticated POST | 401, `www-authenticate: Bearer resource_metadata="https://mcp.slack.com/.well-known/oauth-protected-resource"` | anonymous probe |
| Authorize, token | `https://slack.com/oauth/v2_user/authorize`, `https://slack.com/api/oauth.v2.user.access` | MCP server docs |
| Token auth methods | `client_secret_post` only | metadata |
| PKCE | `S256`; must be switched on in the Slack app, one way | metadata; [PKCE docs](https://docs.slack.dev/authentication/using-pkce.md) |
| Redirect | must use https and match a configured URL, ports included; `localhost` counts as a desktop redirect only for apps with PKCE on | [OAuth docs](https://docs.slack.dev/authentication/installing-with-oauth.md); PKCE docs |
| Refresh tokens with PKCE | expire after 30 days | PKCE docs |
| User groups | no tool and no `usergroups:read` scope | MCP server docs; metadata `scopes_supported` |
| Rate limits | per tool, as the Web API: search users Tier 2, read channel or thread Tier 3, read profile Tier 4 | MCP server docs |

Argo's sign-in registers a client per login, as a public client, with a random loopback port. Slack's server allows none of the three. A shared Argo client id would be an unlisted app everywhere except its own workspace, so it would need a Slack Marketplace listing.

Not settled, each `unverified`, with the check:
- A public client (PKCE, no secret) against `oauth.v2.user.access` for MCP: the metadata lists only `client_secret_post`. Check: an internal test app with PKCE on, a code exchange without a secret, then `tools/list`.
- Loopback redirects: whether `http://127.0.0.1:<port>` is accepted or only `localhost`, and whether the port must be fixed. Check: add both to a test app's redirect URLs and run authorize.
- Plans: whether the server works on free workspaces. Check: a test app on a free workspace.
- Tool names and output format: the docs page names tools in words only. Check: `tools/list` and one `tools/call` per tool with a test token.
- Whether Slack Marketplace accepts an open-source desktop client with a public client id. Check: the Marketplace review guidelines.
