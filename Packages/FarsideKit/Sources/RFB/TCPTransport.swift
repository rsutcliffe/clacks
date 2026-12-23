import Foundation
import Network

/// A plain TCP connection. The picture and the keys are not encrypted on this route.
public final class TCPTransport: ByteTransport, @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "farside.tcp", qos: .userInteractive)

    public init(_ connection: NWConnection) { self.connection = connection }

    public static func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 4
        tcp.connectionTimeout = 10
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.serviceClass = .interactiveVideo
        return parameters
    }

    public static func connect(to endpoint: NWEndpoint) async throws -> TCPTransport {
        let connection = NWConnection(to: endpoint, using: parameters())
        let transport = TCPTransport(connection)
        try await connection.waitUntilReady(on: transport.queue)
        return transport
    }

    public func read() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 18) { data, _, _, _ in
                if let data, !data.isEmpty { continuation.resume(returning: data) } else { continuation.resume(throwing: RFBError.closed) }
            }
        }
    }

    public func write(_ data: Data, completion: @escaping @Sendable () -> Void) {
        connection.send(content: data, completion: .contentProcessed { _ in completion() })
    }

    /// Cancelling at once would drop what was just written, such as letting go of a mouse button.
    public func close() {
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [connection] _ in connection.cancel() })
        queue.asyncAfter(deadline: .now() + 1) { [connection] in connection.cancel() }      // a dead link never finishes sending
    }
}

extension NWConnection {
    /// Starts the connection and returns once it is usable. A route that is refused fails at once instead of waiting.
    public func waitUntilReady(on queue: DispatchQueue) async throws {
        let done = Flag()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                @Sendable func finish(_ result: Result<Void, any Error>) {      // on `queue`
                    guard !done.isSet else { return }
                    done.set()
                    continuation.resume(with: result)
                }
                stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .ready: finish(.success(()))
                    case .failed(let error): finish(.failure(RFBError.unreachable(error.plainReason)))
                    case .waiting(let error):
                        let denied = self?.currentPath?.unsatisfiedReason == .localNetworkDenied
                        finish(.failure(RFBError.unreachable(denied ? "Allow Local Network for this app in the Settings app." : error.plainReason)))
                        self?.cancel()
                    case .cancelled: finish(.failure(RFBError.closed))
                    default: break
                    }
                }
                start(queue: queue)
            }
        } onCancel: {
            cancel()
        }
    }
}

extension NWError {
    public var plainReason: String {
        switch self {
        case .posix(.ECONNREFUSED): "It is switched on, but nothing is listening. Check that Screen Sharing is on."
        case .posix(.ETIMEDOUT), .posix(.EHOSTUNREACH), .posix(.EHOSTDOWN), .posix(.ENETUNREACH):
            "Check that it is awake and on the same network."
        case .posix(.ENETDOWN): "This device has no network connection."
        case .dns: "That address was not found."
        default: localizedDescription
        }
    }
}
