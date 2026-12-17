# Claude Code config

Setup offers up to three gateway addresses the person already uses in Claude Code. Argo reads Claude Code's config files for that and nothing else. It never runs `claude`, which would start MCP servers.

Code: `Sources/ArgoCore/ClaudeCode/ClaudeCodeConfig.swift` `ClaudeCodeConfig.suggestions`; tests with a fictional config in a temporary home folder in `Tests/ArgoCoreTests/ClaudeCodeConfigTests.swift`. The home folder is passed in by setup's live backend (`Sources/ArgoCore/Session/LiveSetupBackend.swift` `LiveSetupBackend`), which reads the files off the main thread; tests never read the real one (`scripts/check.sh` refuses tests that name it).

## Files read

| File | Keys Argo reads |
|---|---|
| `~/.claude.json` | `mcpServers` (user servers); `projects.<absolute folder path>.mcpServers` (each project's servers) |
| `<project folder>/.mcp.json`, for each absolute folder path under `projects` | `mcpServers` |

Not read: managed settings, plugin servers and `.claude/settings*.json` files.

The shape comes from the code and a fictional fixture; it is `unverified` against Claude Code's documentation (check: the MCP page of the Claude Code docs, sections on scopes and `.mcp.json`).

## Server entries

`mcpServers` maps a server name to an entry:

| Field | Type | Values |
|---|---|---|
| `type` | string | `http`, `streamable-http` (an alias of `http`), `sse`, `stdio` |
| `url` | string | remote servers only |
| `headers` | object | remote servers; may hold keys |
| `env` | object | local servers; may hold keys |
| `command`, `args` | string, array | `stdio` servers |

What Argo keeps:
- entries of type `http` or `streamable-http` (any letter case) whose `url` is `https://`;
- only when the address has no query and no user or password part (either may hold a key), and passes the address rules ([MCP gateway](MCP%20gateway.md) "Address rules");
- in a fixed order, not the file's: the user servers by name, then each project's servers (projects by path, servers by name), then each project's `.mcp.json` servers in the same order; duplicates removed (host letter case and one trailing slash do not count), at most three.

Argo never reads `headers` or `env`. A missing or malformed file gives no suggestions, never an error.

`sse` entries are left out. They are servers on the older SSE transport, and Argo's address check speaks only streamable HTTP: it posts an MCP `initialize` ([MCP gateway](MCP%20gateway.md) "Address check before sign-in"), which such a server most likely answers as "not an MCP gateway". That answer is `unverified` (check: post `initialize` to a server that speaks only the SSE transport); offering the entry would at best lead to that error.

## Folder access prompts

Project folders under Desktop, Documents or Downloads are protected by macOS. Reading their `.mcp.json` may make macOS ask the person to allow Argo access to that folder: `unverified` (check: list a project under `~/Documents` in a test `~/.claude.json` and open setup in a built app on a fresh user account).
