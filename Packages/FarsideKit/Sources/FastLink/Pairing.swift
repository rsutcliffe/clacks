// Pairing without copying a key by hand. Both screens show the same six digits and the person checks they match.
// The iPad commits to its key before it sees the Mac's, so someone in the middle gets one guess in a million.
// Taken from TBDisplay's pairing (MIT, same author), with the key made fresh for each iPad.

import CryptoKit
import Foundation
import Network

public enum PairingOutcome: Equatable, Sendable {
    case paired(PairedKey)
    case rejected, expired, tooManyFailures, cancelled
    case failed(String)
}

private let label = Data("farside-pair-v1".utf8)
private func digest(_ parts: Data...) -> Data { Data(SHA256.hash(data: parts.reduce(Data(), +))) }
private func nonce() -> Data { Data((0..<16).map { _ in UInt8.random(in: 0...255) }) }

private func agree(_ mine: Curve25519.KeyAgreement.PrivateKey, _ theirs: Data, transcript: Data) throws -> SymmetricKey {
    guard let peer = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: theirs),
          let shared = try? mine.sharedSecretFromKeyAgreement(with: peer) else { throw LinkError.unexpected }
    return shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript, sharedInfo: Data("farside-pair-key".utf8), outputByteCount: 32)
}

private func sixDigits(_ transcript: Data) -> String {
    String(format: "%06d", transcript.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } % 1_000_000)
}

/// The Mac's half of the exchange.
struct PairingResponder {
    private enum Stage { case fresh, committed, revealed, failed }
    let key: PairedKey
    private let mine = Curve25519.KeyAgreement.PrivateKey()
    private let myNonce = nonce()
    private var stage = Stage.fresh
    private var commit = Data()
    private var sealing: SymmetricKey?

    init(key: PairedKey) { self.key = key }

    mutating func receiveCommit(_ commit: Data) throws -> Data {
        guard stage == .fresh, commit.count == 32 else { throw LinkError.unexpected }
        self.commit = Data(commit)
        stage = .committed
        return mine.publicKey.rawRepresentation + myNonce
    }

    mutating func receiveReveal(_ reveal: Data) throws -> String {
        guard stage == .committed, reveal.count == 48 else { throw LinkError.unexpected }
        stage = .failed
        let theirs = Data(reveal.prefix(32)), theirNonce = Data(reveal.suffix(16))
        guard digest(label, theirs, theirNonce) == commit else { throw LinkError.unexpected }
        let transcript = digest(label, theirs, theirNonce, mine.publicKey.rawRepresentation, myNonce)
        sealing = try agree(mine, theirs, transcript: transcript)
        stage = .revealed
        return sixDigits(transcript)
    }

    /// Only after the person has said the codes match.
    func sealedKey() throws -> Data {
        guard stage == .revealed, let sealing else { throw LinkError.unexpected }
        return try ChaChaPoly.seal(key.packed, using: sealing).combined
    }
}

/// The iPad's half.
struct PairingInitiator {
    private let mine = Curve25519.KeyAgreement.PrivateKey()
    private let myNonce = nonce()
    private var opening: SymmetricKey?

    func commitMessage() -> Data { digest(label, mine.publicKey.rawRepresentation, myNonce) }

    mutating func receiveResponse(_ response: Data) throws -> (reveal: Data, code: String) {
        guard opening == nil, response.count == 48 else { throw LinkError.unexpected }     // one answer per commit
        let theirs = Data(response.prefix(32)), theirNonce = Data(response.suffix(16))
        let transcript = digest(label, mine.publicKey.rawRepresentation, myNonce, theirs, theirNonce)
        opening = try agree(mine, theirs, transcript: transcript)
        return (mine.publicKey.rawRepresentation + myNonce, sixDigits(transcript))
    }

    func openKey(_ sealed: Data) throws -> PairedKey {
        guard let opening, let box = try? ChaChaPoly.SealedBox(combined: sealed), let plain = try? ChaChaPoly.open(box, using: opening)
        else { throw LinkError.unexpected }
        return try PairedKey(packed: plain)
    }
}

/// Runs on the Mac while the pairing window is open. One iPad at a time, three failures, two minutes.
public final class PairingHost: @unchecked Sendable {
    public var onCode: (@MainActor (String?) -> Void)?
    public var onFinished: (@MainActor (PairingOutcome) -> Void)?
    /// What the iPad calls itself. Set before `onCode` runs. It is a label only and proves nothing.
    public private(set) var guestName = ""

    private let port: UInt16, window: TimeInterval, sessionTimeout: TimeInterval
    private let queue = DispatchQueue(label: "farside.pairing.host")
    private var listener: NWListener?
    private var active: NWConnection?
    private var responder: PairingResponder?
    private var code: String?
    private var failures = 0
    private var decided = false, finished = false, heard = false

    public init(port: UInt16 = FastLinkInfo.pairingPort, window: TimeInterval = 120, sessionTimeout: TimeInterval = 15) {
        self.port = port; self.window = window; self.sessionTimeout = sessionTimeout
    }

    public func start() throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state { self?.finish(.failed("Pairing could not start: \(error.localizedDescription)")) }
        }
        listener.start(queue: queue)
        queue.async { self.listener = listener }
        queue.asyncAfter(deadline: .now() + window) { [weak self] in self?.finish(.expired) }
    }

    /// The person's answer belongs to the code they were looking at. An answer for any other code is ignored.
    public func confirm(_ yes: Bool, code shown: String) {
        queue.async { [self] in
            guard !finished, !decided, let code, code == shown, let active, let responder else { return }
            decided = true
            let sealed = yes ? try? responder.sealedKey() : nil
            let message = sealed.map { frame(.pairSealed, $0) } ?? frame(.pairReject)
            active.send(content: message, contentContext: .finalMessage, completion: .contentProcessed { [self] _ in
                queue.asyncAfter(deadline: .now() + 0.3) { self.finish(sealed == nil ? .rejected : .paired(responder.key)) }
            })
        }
    }

    public func stop() { queue.async { self.finish(.cancelled) } }

    private func accept(_ connection: NWConnection) {
        guard !finished, active == nil else { connection.cancel(); return }
        active = connection
        responder = PairingResponder(key: .make())
        heard = false
        queue.asyncAfter(deadline: .now() + sessionTimeout) { [weak self] in      // a silent guest must not hold the only place
            guard let self, active === connection, code == nil else { return }
            endSession()
        }
        connection.start(queue: queue)
        connection.receiveFrames(limit: 256, onMessage: { [weak self] type, payload in self?.handle(type, payload, connection) },
                                 onEnd: { [weak self] in
                                     guard let self, active === connection, !decided else { return }
                                     endSession()
                                 })
    }

    private func handle(_ type: UInt8, _ payload: Data, _ connection: NWConnection) {
        guard active === connection, !finished, !decided else { return }
        heard = true
        do {
            switch MessageType(rawValue: type) {
            case .pairCommit:
                guestName = try cleanName(payload.dropFirst(32))
                connection.send(content: frame(.pairResponse, try responder!.receiveCommit(payload.prefix(32))), completion: .idempotent)
            case .pairReveal:
                let next = try responder!.receiveReveal(payload)
                code = next
                show(next)
            default: throw LinkError.unexpected
            }
        } catch { endSession() }
    }

    /// Walking away counts as a failure too. Otherwise someone could retry until six digits happened to match.
    private func endSession() {
        active?.cancel()
        active = nil
        responder = nil
        code = nil
        show(nil)
        if heard { failures += 1 }                       // a connection that said nothing tried nothing
        if failures >= 3 { finish(.tooManyFailures) }
    }

    private func show(_ code: String?) { Task { @MainActor in self.onCode?(code) } }

    private func finish(_ outcome: PairingOutcome) {
        guard !finished else { return }
        finished = true
        listener?.cancel()
        active?.cancel()
        Task { @MainActor in self.onFinished?(outcome) }
    }
}

/// Runs on the iPad. The key is handed over only after the person here has also said the codes match.
public final class PairingGuest: @unchecked Sendable {
    public var onCode: (@MainActor (String) -> Void)?
    public var onFinished: (@MainActor (PairingOutcome) -> Void)?

    private let connection: NWConnection
    private let deviceName: String
    private let queue = DispatchQueue(label: "farside.pairing.guest")
    private var initiator = PairingInitiator()
    private var received: PairedKey?
    private var agreed = false, finished = false

    public init(host: String, port: UInt16 = FastLinkInfo.pairingPort, deviceName: String) {
        self.deviceName = deviceName
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    }

    public func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready: connection.send(content: frame(.pairCommit, initiator.commitMessage() + Data(deviceName.utf8.prefix(128))), completion: .idempotent)
            case .failed, .waiting: finish(.failed("The Mac helper is not ready to pair. On the Mac, open its menu and choose Pair a Device."))
            default: break
            }
        }
        connection.start(queue: queue)
        connection.receiveFrames(limit: 256, onMessage: { [weak self] in self?.handle($0, $1) }, onEnd: { [weak self] in
            guard let self, received == nil else { return }       // once the key is here, the Mac closing is normal
            finish(.failed("The Mac stopped pairing."))
        })
        queue.asyncAfter(deadline: .now() + 130) { [weak self] in self?.finish(.expired) }
    }

    public func confirm(_ yes: Bool) {
        queue.async { [self] in
            if yes { agreed = true; completeIfReady() } else { finish(.rejected) }
        }
    }

    public func cancel() { queue.async { self.finish(.cancelled) } }

    private func handle(_ type: UInt8, _ payload: Data) {
        guard !finished else { return }
        do {
            switch MessageType(rawValue: type) {
            case .pairResponse:
                let step = try initiator.receiveResponse(payload)
                connection.send(content: frame(.pairReveal, step.reveal), completion: .idempotent)
                Task { @MainActor in self.onCode?(step.code) }
            case .pairSealed:
                received = try initiator.openKey(payload)
                completeIfReady()
            case .pairReject: finish(.rejected)
            default: throw LinkError.unexpected
            }
        } catch { finish(.failed("Pairing did not complete. Try again.")) }
    }

    private func completeIfReady() { if agreed, let received { finish(.paired(received)) } }

    private func finish(_ outcome: PairingOutcome) {
        guard !finished else { return }
        finished = true
        connection.cancel()
        Task { @MainActor in self.onFinished?(outcome) }
    }
}
