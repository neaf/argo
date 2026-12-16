import Foundation
import Network

/// One-shot HTTP listener on 127.0.0.1:<random port> that waits for the OAuth redirect.
public final class LoopbackServer: @unchecked Sendable {
    public let path: String
    private let queue = DispatchQueue(label: "dev.argo.loopback")
    private var listener: NWListener?
    private var waiter: CheckedContinuation<[String: String], Error>?
    private var received: Result<[String: String], Error>?

    public init(path: String = "/callback") { self.path = path }

    /// Starts listening and returns the bound port.
    public func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            // The handler runs on `queue` only, so the box needs no lock.
            let once = OnceBox(cont)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: once.resume(.success(listener.port?.rawValue ?? 0))
                case .failed(let error): once.resume(.failure(error))
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    /// Waits for the first request on `path` and returns its query items.
    public func waitForCallback(timeout: TimeInterval = 300) async throws -> [String: String] {
        try await withThrowingTaskGroup(of: [String: String].self) { group in
            group.addTask {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { cont in
                        self.queue.async {
                            if let received = self.received { cont.resume(with: received) } else { self.waiter = cont }
                        }
                    }
                } onCancel: {
                    self.queue.async {
                        self.waiter?.resume(throwing: CancellationError())
                        self.waiter = nil
                    }
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw GatewayError.oauth("timed out waiting for the browser sign-in")
            }
            defer { group.cancelAll() }
            let result = try await group.next()!
            return result
        }
    }

    public func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            if let waiter = self.waiter {
                self.waiter = nil
                waiter.resume(throwing: GatewayError.oauth("sign-in cancelled"))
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

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self else { connection.cancel(); return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let target = request.split(separator: "\r\n").first?.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let comps = URLComponents(string: "http://127.0.0.1" + target)
            let isCallback = comps?.path == self.path
            let body = isCallback
                ? "<html><body style=\"font-family:-apple-system;padding:3em\"><h2>Argo is signed in.</h2><p>You can close this tab.</p></body></html>"
                : "Not found"
            let status = isCallback ? "200 OK" : "404 Not Found"
            let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            guard isCallback, self.received == nil else { return }
            var query: [String: String] = [:]
            for item in comps?.queryItems ?? [] { query[item.name] = item.value ?? "" }
            self.received = .success(query)
            if let waiter = self.waiter {
                self.waiter = nil
                waiter.resume(returning: query)
            }
        }
    }
}
