#if canImport(Network)
import Foundation
import Network

/// A TLS connection to the mail server, checked against the device's trusted certificates.
public final class TLSTransport: MailTransport, @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "mail.transport")

    public init(host: String, port: Int) {
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: UInt16(clamping: port)) ?? 993, using: .tls)
    }

    public func open() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            var finished = false
            connection.stateUpdateHandler = { state in
                guard !finished else { return }
                switch state {
                case .ready: finished = true; c.resume()
                case .failed(let e), .waiting(let e):
                    finished = true; c.resume(throwing: MailError.connection(e.localizedDescription))
                case .cancelled: finished = true; c.resume(throwing: MailError.timeout)
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }

    public func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { e in
                if let e { c.resume(throwing: MailError.connection(e.localizedDescription)) } else { c.resume() }
            })
        }
    }

    public func receive() async throws -> Data? {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Data?, Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { data, _, _, e in
                if let data, !data.isEmpty { c.resume(returning: data) }
                else if let e { c.resume(throwing: MailError.connection(e.localizedDescription)) }
                else { c.resume(returning: nil) }
            }
        }
    }

    public func close() { connection.cancel() }
}
#endif
