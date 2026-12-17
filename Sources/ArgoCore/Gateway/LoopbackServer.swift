import Foundation
import Network

/// One-shot HTTP listener on 127.0.0.1:<random port> that waits for the OAuth redirect
/// (docs/MCP gateway.md "Loopback redirect"). Only a request on `path` with the expected `state`
/// and a `code` or an `error` ends the wait; anything else gets 404 and the wait goes on, so a
/// stray local request cannot spoil the sign-in. All state lives on `queue`.
public final class LoopbackServer: @unchecked Sendable {
    /// What the browser brought back.
    public enum Callback: Equatable, Sendable {
        case code(String)
        case error(String, description: String?)
    }

    public let path: String
    private let state: String
    private let queue = DispatchQueue(label: "dev.argo.loopback")
    private var listener: NWListener?
    private var waiter: CheckedContinuation<Callback, Error>?
    private var received: Callback?
    private var stopped = false
    /// The wait was cancelled before its continuation was stored.
    private var waitCancelled = false

    public init(state: String, path: String = "/callback") {
        self.state = state
        self.path = path
    }

    /// Starts listening and returns the bound port. Ends on every listener outcome: ready,
    /// failed, cancelled (by `stop()`), or waiting (the port can't be bound now).
    public func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params)
        let alreadyStopped = queue.sync {
            if !stopped { self.listener = listener }
            return stopped
        }
        if alreadyStopped { throw CancellationError() }
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            // The handler runs on `queue` only, so the box needs no lock.
            let once = OnceBox(cont)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: once.resume(.success(listener.port?.rawValue ?? 0))
                case .failed(let error):
                    once.resume(.failure(error))
                    listener.cancel()
                case .waiting(let error):
                    once.resume(.failure(error))
                    listener.cancel()
                case .cancelled: once.resume(.failure(CancellationError()))
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    /// Waits for the redirect. Throws `GatewayError.signInTimedOut` after `timeout` seconds and
    /// `CancellationError` when the task is cancelled, at any moment of the wait.
    public func waitForCallback(timeout: TimeInterval = OAuthClient.signInTimeout) async throws -> Callback {
        try await withThrowingTaskGroup(of: Callback.self) { group in
            group.addTask {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { cont in
                        self.queue.async {
                            if let received = self.received {
                                cont.resume(returning: received)
                            } else if self.waitCancelled || self.stopped {
                                cont.resume(throwing: CancellationError())
                            } else {
                                self.waiter = cont
                            }
                        }
                    }
                } onCancel: {
                    // Runs before or after the block above; both run on `queue`, so either the
                    // waiter is resumed here or the block sees `waitCancelled`.
                    self.queue.async {
                        self.waitCancelled = true
                        self.waiter?.resume(throwing: CancellationError())
                        self.waiter = nil
                    }
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw GatewayError.signInTimedOut
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    public func stop() {
        queue.async {
            self.stopped = true
            self.listener?.cancel()
            self.listener = nil
            if let waiter = self.waiter {
                self.waiter = nil
                waiter.resume(throwing: CancellationError())
            }
        }
    }

    private final class OnceBox: @unchecked Sendable {
        private var cont: CheckedContinuation<UInt16, Error>?
        init(_ cont: CheckedContinuation<UInt16, Error>) { self.cont = cont }
        func resume(_ result: Result<UInt16, Error>) {
            cont?.resume(with: result)
            cont = nil
        }
    }

    /// The callback a request carries, or nil when it is not the redirect Argo waits for.
    static func callback(target: String, path: String, state: String) -> Callback? {
        guard let comps = URLComponents(string: "http://127.0.0.1" + target), comps.path == path else { return nil }
        var query: [String: String] = [:]
        for item in comps.queryItems ?? [] { query[item.name] = item.value ?? "" }
        guard query["state"] == state else { return nil }
        if let error = query["error"], !error.isEmpty { return .error(error, description: query["error_description"]) }
        if let code = query["code"], !code.isEmpty { return .code(code) }
        return nil
    }

    static func page(_ callback: Callback?) -> (status: String, body: String) {
        let style = "font-family:-apple-system;padding:3em"
        switch callback {
        case .code?:
            return ("200 OK", "<html><body style=\"\(style)\"><h2>Argo is signed in.</h2><p>You can close this tab.</p></body></html>")
        case .error?:
            return ("200 OK", "<html><body style=\"\(style)\"><h2>Argo is not signed in.</h2><p>The sign-in did not finish. You can close this tab and try again in Argo.</p></body></html>")
        case nil:
            return ("404 Not Found", "Not found")
        }
    }

    /// Longest request line Argo reads; the redirect is far shorter.
    static let maxRequestLine = 65536

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequestLine(connection, buffer: Data())
    }

    /// Reads until the request line ends: a client may send it in more than one packet.
    private func receiveRequestLine(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            let lineEnded = buffer.range(of: Data("\r\n".utf8)) != nil
            if !lineEnded, !isComplete, error == nil, buffer.count < Self.maxRequestLine {
                return self.receiveRequestLine(connection, buffer: buffer)
            }
            self.answer(connection, request: String(decoding: buffer, as: UTF8.self))
        }
    }

    /// Runs on `queue`.
    private func answer(_ connection: NWConnection, request: String) {
        let target = request.split(separator: "\r\n").first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        // Only the first matching redirect counts; a later one gets 404 like any stray request.
        let callback = received == nil ? Self.callback(target: target, path: path, state: state) : nil
        let (status, body) = Self.page(callback)
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
        guard let callback else { return }
        received = callback
        if let waiter {
            self.waiter = nil
            waiter.resume(returning: callback)
        }
    }
}
