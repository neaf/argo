import Foundation

/// Setup over the real gateway. One candidate `Gateway` and `SlackReader` per endpoint, so the
/// MCP session carries across the steps and on into the new list (`gateway(_:)`). Logins go to
/// the shared vault under their own endpoint, so a candidate never replaces the active
/// connection's login (docs/Keychain and code signing.md "Stored logins").
///
/// Every outside reach is passed in (vault, home folder, transport, URL opener): the app passes
/// the real ones, tests a memory vault, a temp home and a stub transport.
public actor LiveSetupBackend: SetupBackend {
    private let vault: LoginVault
    private let home: URL
    private let transport: HTTPTransport
    private let openURL: @Sendable (URL) -> Void
    private var candidates: [URL: (gateway: Gateway, reader: SlackReader)] = [:]

    public init(vault: LoginVault, home: URL, transport: HTTPTransport, openURL: @escaping @Sendable (URL) -> Void) {
        self.vault = vault
        self.home = home
        self.transport = transport
        self.openURL = openURL
    }

    public func check(_ url: URL) async -> AddressCheckResult {
        await AddressCheck.check(url, transport: transport)
    }

    public func signIn(_ endpoint: URL, beforeSave: @escaping @Sendable () async -> Void) async throws {
        try await candidate(endpoint).gateway.auth.login(openBrowser: openURL, beforeSave: beforeSave)
    }

    public func slackAccess(_ endpoint: URL) async throws -> SlackAccessResult {
        try await SlackAccess.confirm(candidate(endpoint).gateway.mcp)
    }

    public func slackAnswers(_ endpoint: URL) async -> Bool {
        await SlackAccess.answers(candidate(endpoint).reader)
    }

    public func whoami(_ endpoint: URL) async throws -> (id: String, name: String) {
        try await candidate(endpoint).reader.whoami()
    }

    public nonisolated func open(_ url: URL) { openURL(url) }

    /// Read off the main thread: it reads Claude Code's config files.
    public func suggestions() async -> [URL] {
        let home = self.home
        return await Task.detached(priority: .utility) { ClaudeCodeConfig.suggestions(home: home) }.value
    }

    public func gateway(_ endpoint: URL) async -> Gateway? { candidates[endpoint]?.gateway }

    private func candidate(_ endpoint: URL) -> (gateway: Gateway, reader: SlackReader) {
        if let known = candidates[endpoint] { return known }
        let gateway = Gateway(endpoint: endpoint, vault: vault, transport: transport)
        let made = (gateway: gateway, reader: SlackReader(tools: gateway.mcp))
        candidates[endpoint] = made
        return made
    }
}
