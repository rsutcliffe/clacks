import CryptoKit
import Darwin
import Foundation
import Network

/// A reachable UDP/TCP host and port advertised by a peer.
public struct PeerEndpoint: Codable, Equatable, Hashable, Sendable {
    public var host: String
    public var port: UInt16

    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }
}

/// Minimal RFC 5389 STUN client for discovering the device's public reflexive endpoint.
public enum STUN {
    public static let magicCookie: UInt32 = 0x2112_A442
    private static let bindingRequestType: UInt16 = 0x0001
    private static let bindingSuccessType: UInt16 = 0x0101
    private static let mappedAddressAttr: UInt16 = 0x0001
    private static let xorMappedAddressAttr: UInt16 = 0x0020

    public static func makeTransactionID() -> Data {
        var rng = SystemRandomNumberGenerator()
        return Data((0..<12).map { _ in UInt8.random(in: 0...255, using: &rng) })
    }

    public static func bindingRequest(transactionID: Data = makeTransactionID()) -> Data {
        precondition(transactionID.count == 12, "STUN transaction ID must be 12 bytes")
        var w = ByteWriter()
        w.u16(bindingRequestType)
        w.u16(0)
        w.u32(magicCookie)
        w.bytes(transactionID)
        return w.data
    }

    /// Parses an RFC 5389 Binding Success Response, preferring `XOR-MAPPED-ADDRESS` over `MAPPED-ADDRESS`.
    public static func parseBindingResponse(_ data: Data, transactionID: Data) -> PeerEndpoint? {
        guard transactionID.count == 12, data.count >= 20 else { return nil }
        var r = ByteReader(data)
        guard let messageType = try? r.u16(), messageType == bindingSuccessType,
              let attrLength = try? r.u16(), attrLength % 4 == 0,
              let cookie = try? r.u32(), cookie == magicCookie,
              let tx = try? r.bytes(12), Data(tx) == transactionID,
              let attrBytes = try? r.bytes(Int(attrLength)) else {
            return nil
        }

        var attrs = ByteReader(Data(attrBytes))
        var mapped: PeerEndpoint?
        while !attrs.remaining.isEmpty {
            guard let attrType = try? attrs.u16(),
                  let valueLength = try? attrs.u16(),
                  let value = try? attrs.bytes(Int(valueLength)) else {
                return nil
            }
            let padding = (4 - (Int(valueLength) % 4)) % 4
            if padding > 0, (try? attrs.bytes(padding)) == nil { return nil }

            switch attrType {
            case xorMappedAddressAttr:
                if let endpoint = parseAddress(Data(value), xorTransactionID: transactionID) {
                    return endpoint
                }
            case mappedAddressAttr:
                if mapped == nil {
                    mapped = parseAddress(Data(value), xorTransactionID: nil)
                }
            default:
                break
            }
        }
        return mapped
    }

    /// Queries a STUN server over UDP for the caller's reflexive public endpoint.
    public static func discover(
        server: String = "stun.l.google.com",
        port: UInt16 = 19302,
        timeout: TimeInterval = 3
    ) async throws -> PeerEndpoint {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw LinkError.unreachable("Invalid STUN port.")
        }
        let txID = makeTransactionID()
        let request = bindingRequest(transactionID: txID)
        let queue = DispatchQueue(label: "farside.stun")
        let connection = NWConnection(host: NWEndpoint.Host(server), port: nwPort, using: .udp)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                nonisolated(unsafe) var done = false
                let finish: @Sendable (Result<PeerEndpoint, any Error>) -> Void = { outcome in
                    guard !done else { return }
                    done = true
                    connection.cancel()
                    continuation.resume(with: outcome)
                }
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        connection.send(content: request, completion: .contentProcessed { error in
                            if let error {
                                finish(.failure(LinkError.unreachable(error.localizedDescription)))
                                return
                            }
                            connection.receiveMessage { data, _, _, receiveError in
                                if let receiveError {
                                    finish(.failure(LinkError.unreachable(receiveError.localizedDescription)))
                                    return
                                }
                                guard let data, let endpoint = parseBindingResponse(data, transactionID: txID) else {
                                    finish(.failure(LinkError.unexpected))
                                    return
                                }
                                finish(.success(endpoint))
                            }
                        })
                    case .failed(let error):
                        finish(.failure(LinkError.unreachable(error.localizedDescription)))
                    case .cancelled:
                        finish(.failure(CancellationError()))
                    default:
                        break
                    }
                }
                queue.asyncAfter(deadline: .now() + timeout) {
                    finish(.failure(LinkError.unreachable("STUN request timed out.")))
                }
                connection.start(queue: queue)
            }
        } onCancel: {
            queue.async { connection.cancel() }
        }
    }

    private static func parseAddress(_ value: Data, xorTransactionID: Data?) -> PeerEndpoint? {
        guard value.count >= 4 else { return nil }
        let family = value[value.startIndex + 1]
        let rawPort = UInt16(value[value.startIndex + 2]) << 8 | UInt16(value[value.startIndex + 3])
        let port = xorTransactionID != nil ? rawPort ^ UInt16(magicCookie >> 16) : rawPort
        let cookieBytes: [UInt8] = [
            UInt8((magicCookie >> 24) & 0xFF),
            UInt8((magicCookie >> 16) & 0xFF),
            UInt8((magicCookie >> 8) & 0xFF),
            UInt8(magicCookie & 0xFF),
        ]

        switch family {
        case 0x01:
            guard value.count == 8 else { return nil }
            var addr = [UInt8](value.suffix(4))
            if xorTransactionID != nil {
                for i in 0..<4 { addr[i] ^= cookieBytes[i] }
            }
            guard let host = formatIPv4(addr) else { return nil }
            return PeerEndpoint(host: host, port: port)
        case 0x02:
            guard value.count == 20 else { return nil }
            var addr = [UInt8](value.suffix(16))
            if let txID = xorTransactionID {
                let mask = cookieBytes + Array(txID)
                guard mask.count == 16 else { return nil }
                for i in 0..<16 { addr[i] ^= mask[i] }
            }
            guard let host = formatIPv6(addr) else { return nil }
            return PeerEndpoint(host: host, port: port)
        default:
            return nil
        }
    }

    private static func formatIPv4(_ bytes: [UInt8]) -> String? {
        guard bytes.count == 4 else { return nil }
        var inAddr = in_addr()
        _ = withUnsafeMutableBytes(of: &inAddr) { dst in
            bytes.withUnsafeBytes { src in memcpy(dst.baseAddress!, src.baseAddress!, 4) }
        }
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &inAddr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
        return buffer.withUnsafeBufferPointer { ptr in
            String(decoding: ptr.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
    }

    private static func formatIPv6(_ bytes: [UInt8]) -> String? {
        guard bytes.count == 16 else { return nil }
        var in6Addr = in6_addr()
        _ = withUnsafeMutableBytes(of: &in6Addr) { dst in
            bytes.withUnsafeBytes { src in memcpy(dst.baseAddress!, src.baseAddress!, 16) }
        }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &in6Addr, &buffer, socklen_t(INET6_ADDRSTRLEN)) != nil else { return nil }
        return buffer.withUnsafeBufferPointer { ptr in
            String(decoding: ptr.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
    }
}

public enum RendezvousError: Error, Equatable, Sendable {
    case invalidEnvelope
    case expired
    case replayed
    case authenticationFailed
}

/// Zero-knowledge encrypted endpoint envelope sealed with a `PairedKey`.
public enum Rendezvous {
    public static let defaultMaxAge: TimeInterval = 300
    private static let info = Data("clacks-rendezvous-v1".utf8)

    public struct Payload: Codable, Equatable, Sendable {
        public var endpoints: [PeerEndpoint]
        public var timestamp: Date
        public var nonce: Data

        public init(endpoints: [PeerEndpoint], timestamp: Date = Date(), nonce: Data = makeNonce()) {
            self.endpoints = endpoints
            self.timestamp = timestamp
            self.nonce = nonce
        }

        public static func makeNonce() -> Data {
            var rng = SystemRandomNumberGenerator()
            return Data((0..<16).map { _ in UInt8.random(in: 0...255, using: &rng) })
        }
    }

    /// Bounded replay tracker for rendezvous envelope nonces.
    public final class ReplayGuard: @unchecked Sendable {
        private let limit: Int
        private let lock = NSLock()
        private var order: [Data] = []
        private var seen: Set<Data> = []

        public init(limit: Int = 256) { self.limit = limit }

        func checkAndInsert(_ nonce: Data) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if seen.contains(nonce) { return false }
            if order.count >= limit {
                let evicted = order.removeFirst()
                seen.remove(evicted)
            }
            order.append(nonce)
            seen.insert(nonce)
            return true
        }
    }

    private static func deriveKey(for key: PairedKey) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: key.secret),
            salt: key.id,
            info: info,
            outputByteCount: 32
        )
    }

    public static func seal(_ endpoints: [PeerEndpoint], key: PairedKey, now: Date = Date()) throws -> Data {
        let payload = Payload(endpoints: endpoints, timestamp: now)
        let encoded = try JSONEncoder().encode(payload)
        let subkey = deriveKey(for: key)
        return try ChaChaPoly.seal(encoded, using: subkey, authenticating: key.id).combined
    }

    public static func open(
        _ sealed: Data,
        key: PairedKey,
        now: Date = Date(),
        maxAge: TimeInterval = defaultMaxAge,
        replayGuard: ReplayGuard? = nil
    ) throws -> [PeerEndpoint] {
        let subkey = deriveKey(for: key)
        let box: ChaChaPoly.SealedBox
        do {
            box = try ChaChaPoly.SealedBox(combined: sealed)
        } catch {
            throw RendezvousError.invalidEnvelope
        }
        let plain: Data
        do {
            plain = try ChaChaPoly.open(box, using: subkey, authenticating: key.id)
        } catch {
            throw RendezvousError.authenticationFailed
        }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: plain),
              payload.nonce.count == 16 else {
            throw RendezvousError.invalidEnvelope
        }
        let age = now.timeIntervalSince(payload.timestamp)
        guard age <= maxAge, -age <= maxAge else {
            throw RendezvousError.expired
        }
        if let replayGuard, !replayGuard.checkAndInsert(payload.nonce) {
            throw RendezvousError.replayed
        }
        return payload.endpoints
    }
}
