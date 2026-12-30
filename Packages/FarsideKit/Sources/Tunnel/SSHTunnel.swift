import CryptoKit
import Foundation
import Network
import NIOCore
import NIOSSH
import NIOTransportServices
import RFB

/// This device's own SSH key. The Mac gets the public line.
/// Where the device has a security chip the private half is made inside it and never leaves it.
public struct SSHKey: Sendable {
    let key: NIOSSHPrivateKey
    /// What to keep in the Keychain. For a key in the chip this is only a handle that no other device can use.
    public let rawRepresentation: Data
    public let isInHardware: Bool

    private init(_ key: NIOSSHPrivateKey, _ raw: Data, hardware: Bool) { self.key = key; rawRepresentation = raw; isInHardware = hardware }

    /// An ed25519 key held as ordinary data.
    public init() { let made = Curve25519.Signing.PrivateKey(); self.init(NIOSSHPrivateKey(ed25519Key: made), made.rawRepresentation, hardware: false) }
    public init(rawRepresentation: Data) throws {
        self.init(NIOSSHPrivateKey(ed25519Key: try Curve25519.Signing.PrivateKey(rawRepresentation: rawRepresentation)), rawRepresentation, hardware: false)
    }

    public static var hardwareIsAvailable: Bool { SecureEnclave.isAvailable }
    /// A new key in the security chip.
    public static func inHardware() throws -> SSHKey { held(try SecureEnclave.P256.Signing.PrivateKey()) }
    public static func inHardware(rawRepresentation: Data) throws -> SSHKey { held(try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: rawRepresentation)) }
    private static func held(_ key: SecureEnclave.P256.Signing.PrivateKey) -> SSHKey {
        SSHKey(NIOSSHPrivateKey(secureEnclaveP256Key: key), key.dataRepresentation, hardware: true)
    }
    /// The same kind of key held as data, so that tests can use it without a chip.
    static func ecdsa() -> SSHKey { let made = P256.Signing.PrivateKey(); return SSHKey(NIOSSHPrivateKey(p256Key: made), made.rawRepresentation, hardware: false) }

    /// The line for ~/.ssh/authorized_keys on the Mac.
    public var publicLine: String { String(openSSHPublicKey: key.publicKey) + " farside" }
}

/// A machine to sign in to first, on the way to the Mac.
public struct JumpHost: Sendable {
    public var host: String, port: Int, username: String
    public var signIn: SSHTunnel.SignIn
    public var known: HostIdentity?
    public init(host: String, port: Int, username: String, signIn: SSHTunnel.SignIn, known: HostIdentity?) {
        self.host = host; self.port = port; self.username = username; self.signIn = signIn; self.known = known
    }
}

/// The Mac's SSH identity, kept after the first visit so that a different machine cannot take its place.
public struct HostIdentity: Codable, Equatable, Sendable {
    public let publicKey: String
    /// The same text that `ssh-keygen -lf` shows on the Mac.
    public var fingerprint: String {
        let parts = publicKey.split(separator: " ")
        let blob = parts.count > 1 ? Data(base64Encoded: String(parts[1])) ?? Data() : Data()
        return "SHA256:" + Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
}

public enum TunnelError: Error, Equatable, LocalizedError {
    case newHost(HostIdentity)
    case changedHost(HostIdentity)
    case newJumpHost(HostIdentity)
    case changedJumpHost(HostIdentity)
    case jumpRefused
    case signInRefused(keyTried: Bool)
    case unreachable(String)
    case forwardRefused
    case timedOut, closed
    case commandFailed(Int)
    case sizesRefused

    public var errorDescription: String? {
        switch self {
        case .newHost: "This is the first secure connection to this Mac."
        case .changedHost: "This Mac's identity has changed since the last visit. It may have been reinstalled, or something may be pretending to be it."
        case .newJumpHost: "This is the first connection through this jump host."
        case .changedJumpHost: "The jump host's identity has changed since the last visit. It may have been reinstalled, or something may be pretending to be it."
        case .jumpRefused: "The jump host did not let this device in. Add this device's key to it."
        case .signInRefused(true): "The Mac refused this device's SSH key. Add the key to the Mac, or sign in with a password."
        case .signInRefused(false): "The Mac refused the user name or password for the secure tunnel."
        case .unreachable(let why): "The secure tunnel could not reach the Mac. \(why)"
        case .forwardRefused: "The secure tunnel opened, but Screen Sharing did not answer on the Mac. Check that Screen Sharing is on."
        case .timedOut: "The Mac did not answer the secure tunnel in time. Check that Remote Login is on."
        case .closed: "The secure tunnel closed."
        case .commandFailed: "The Mac could not read or change its clipboard."
        case .sizesRefused: "This Mac did not let its screen size be changed this way. The Clacks Helper can do it."
        }
    }
}

/// An SSH connection that carries Screen Sharing and the clipboard.
public final class SSHTunnel: @unchecked Sendable {
    public enum SignIn: Sendable {
        case password(String)
        /// Tried in turn until one is accepted.
        case keys([SSHKey])
        public static func key(_ key: SSHKey) -> SignIn { .keys([key]) }
    }

    private static let group = NIOTSEventLoopGroup(loopCount: 1, defaultQoS: .userInteractive)
    private let channel: any Channel
    /// The connection to the jump host that this one runs inside.
    private let outer: SSHTunnel?
    private let sftpBox = SFTPBox()
    private init(_ channel: any Channel, outer: SSHTunnel? = nil) { self.channel = channel; self.outer = outer }

    /// Stops before sending any password when the Mac is new or has changed: `newHost` and `changedHost` carry its
    /// identity, so the app can ask and then connect again with `known` set.
    public static func connect(host: String, port: Int = 22, username: String, signIn: SignIn, known: HostIdentity?, via jump: JumpHost? = nil) async throws -> SSHTunnel {
        if let jump { return try await through(jump, host: host, port: port, username: username, signIn: signIn, known: known) }
        let outcome = Outcome()
        let ready = group.next().makePromise(of: Void.self)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 4
        let bootstrap = NIOTSConnectionBootstrap(group: group)
            .tcpOptions(tcp)
            .connectTimeout(.seconds(10))
            .channelOption(NIOTSChannelOptions.waitForActivity, value: false)       // a refused port fails at once
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let configuration = SSHClientConfiguration(userAuthDelegate: Offer(username: username, signIn: signIn, outcome: outcome),
                                                               serverAuthDelegate: IdentityCheck(known: known, outcome: outcome))
                    let ssh = NIOSSHHandler(role: .client(configuration), allocator: channel.allocator, inboundChildChannelInitializer: nil)
                    try channel.pipeline.syncOperations.addHandlers([ssh, Watcher(ready: ready, outcome: outcome)])
                }
            }
        let channel: any Channel
        do { channel = try await bootstrap.connect(host: host, port: port).get() } catch {
            ready.fail(error)
            let reason = (error as? NWError)?.plainReason.replacingOccurrences(of: "Screen Sharing", with: "Remote Login")
            throw TunnelError.unreachable(reason ?? "Check that it is awake and that Remote Login is on.")
        }
        try await signedIn(channel, ready, outcome)
        return SSHTunnel(channel)
    }

    /// A second SSH connection carried inside one to the jump host, so the jump host sees only ciphertext.
    private static func through(_ jump: JumpHost, host: String, port: Int, username: String, signIn: SignIn, known: HostIdentity?) async throws -> SSHTunnel {
        let outer: SSHTunnel
        do {
            outer = try await connect(host: jump.host, port: jump.port, username: jump.username, signIn: jump.signIn, known: jump.known)
        } catch TunnelError.newHost(let found) { throw TunnelError.newJumpHost(found) }
        catch TunnelError.changedHost(let found) { throw TunnelError.changedJumpHost(found) }
        catch TunnelError.signInRefused { throw TunnelError.jumpRefused }
        let outcome = Outcome()
        let ready = outer.channel.eventLoop.makePromise(of: Void.self)
        do {
            let channel = try await outer.child(.directTCPIP(.init(targetHost: host, targetPort: port, originatorAddress: try SocketAddress(ipAddress: "127.0.0.1", port: 0)))) { child in
                child.eventLoop.makeCompletedFuture {
                    let configuration = SSHClientConfiguration(userAuthDelegate: Offer(username: username, signIn: signIn, outcome: outcome),
                                                               serverAuthDelegate: IdentityCheck(known: known, outcome: outcome))
                    let ssh = NIOSSHHandler(role: .client(configuration), allocator: child.allocator, inboundChildChannelInitializer: nil)
                    try child.pipeline.syncOperations.addHandlers([Unwrapper(), ssh, Watcher(ready: ready, outcome: outcome)])
                }
            }
            try await signedIn(channel, ready, outcome)
            return SSHTunnel(channel, outer: outer)
        } catch {
            ready.fail(error)
            outer.close()
            throw error as? TunnelError ?? .unreachable("The jump host could not reach it.")
        }
    }

    private static func signedIn(_ channel: any Channel, _ ready: EventLoopPromise<Void>, _ outcome: Outcome) async throws {
        channel.closeFuture.whenComplete { _ in ready.fail(TunnelError.closed) }
        let timeout = channel.eventLoop.scheduleTask(in: .seconds(20)) {
            outcome.fail(.timedOut)
            channel.close(promise: nil)
        }
        defer { timeout.cancel() }
        do {
            try await withTaskCancellationHandler { try await ready.futureResult.get() } onCancel: { channel.close(promise: nil) }
        } catch {
            channel.close(promise: nil)
            throw outcome.failure ?? TunnelError.closed
        }
    }

    /// A stream to a port on the Mac itself.
    public func open(port: Int) async throws -> any ByteTransport {
        let stream = SSHStream()
        do {
            let child = try await child(.directTCPIP(.init(targetHost: "127.0.0.1", targetPort: port,
                                                           originatorAddress: try SocketAddress(ipAddress: "127.0.0.1", port: 0)))) { child in
                child.setOption(ChannelOptions.autoRead, value: false).flatMapThrowing {
                    try child.pipeline.syncOperations.addHandler(StreamHandler(stream))
                }
            }
            stream.start(child)
            return stream
        } catch { throw channel.isActive ? TunnelError.forwardRefused : TunnelError.closed }
    }

    /// Whether the connection is still there, as far as this end has heard.
    public var isOpen: Bool { channel.isActive }

    /// Runs one command and returns what it printed.
    public func run(_ command: String, input: Data = Data(), seconds: Int = 10, limit: Int = 1024 * 1024) async throws -> Data {
        let done = channel.eventLoop.makePromise(of: Data.self)
        do {
            let child = try await child(.session) { child in
                child.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).flatMapThrowing {
                    try child.pipeline.syncOperations.addHandler(CommandHandler(command, input, limit, done))
                }
            }
            let timeout = channel.eventLoop.scheduleTask(in: .seconds(Int64(seconds))) { child.close(promise: nil) }
            defer { timeout.cancel(); child.close(promise: nil) }
            return try await done.futureResult.get()
        } catch {
            done.fail(error)
            throw error is TunnelError ? error : TunnelError.closed
        }
    }

    /// Starts a command that keeps talking until either side closes it.
    func converse(_ command: String) async throws -> any ByteTransport {
        let stream = SSHStream()
        do {
            let child = try await child(.session) { child in
                child.setOption(ChannelOptions.autoRead, value: false).flatMapThrowing {
                    try child.pipeline.syncOperations.addHandlers(ExecHandler(command), StreamHandler(stream))
                }
            }
            stream.start(child)
            return stream
        } catch { throw TunnelError.closed }
    }

    /// Opens an SSH subsystem such as `"sftp"` until either side closes it.
    func openSubsystem(_ name: String) async throws -> any ByteTransport {
        let stream = SSHStream()
        do {
            let child = try await child(.session) { child in
                child.setOption(ChannelOptions.autoRead, value: false).flatMapThrowing {
                    try child.pipeline.syncOperations.addHandlers(SubsystemHandler(name), StreamHandler(stream))
                }
            }
            stream.start(child)
            return stream
        } catch { throw TunnelError.closed }
    }

    func sftp() async throws -> SFTPClient { try await sftpBox.client(using: self) }
    func invalidateSFTP(_ client: SFTPClient) async { await sftpBox.invalidate(client) }

    // Without a UTF-8 locale both tools turn accented letters into question marks.
    public func readClipboard() async throws -> String {
        String(decoding: try await run("LC_CTYPE=UTF-8 /usr/bin/pbpaste -Prefer txt"), as: UTF8.self)
    }

    /// Whether the Mac is at its lock screen, nil when it cannot say.
    public func isScreenLocked() async -> Bool? {
        (try? await run("/usr/sbin/ioreg -n Root -d1 -a")).flatMap(Self.screenLocked)
    }

    /// The person at the Mac's screen is listed with a mark only while it is locked.
    static func screenLocked(_ plist: Data) -> Bool? {
        guard let root = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
              let users = root["IOConsoleUsers"] as? [[String: Any]],
              let here = users.first(where: { $0["kCGSSessionOnConsoleKey"] as? Bool == true }) else { return nil }
        return here["CGSSessionScreenIsLocked"] as? Bool == true
    }

    public func writeClipboard(_ text: String) async throws {
        _ = try await run("LC_CTYPE=UTF-8 /usr/bin/pbcopy", input: Data(text.utf8))
    }

    public func close() {
        Task { await sftpBox.invalidate() }
        channel.close(promise: nil)
        outer?.close()
    }

    func child(_ type: SSHChannelType, _ setUp: @escaping @Sendable (any Channel) -> EventLoopFuture<Void>) async throws -> any Channel {
        let channel = channel
        let promise = channel.eventLoop.makePromise(of: (any Channel).self)
        channel.eventLoop.execute {
            do {
                try channel.pipeline.syncOperations.handler(type: NIOSSHHandler.self).createChannel(promise, channelType: type) { child, _ in setUp(child) }
            } catch { promise.fail(error) }
        }
        return try await promise.futureResult.get()
    }
}

// MARK: Signing in

/// The reason that matters, noted before the connection closes with a vaguer one.
private final class Outcome: @unchecked Sendable {
    private let lock = NSLock()
    private var first: TunnelError?
    var failure: TunnelError? { lock.withLock { first } }
    func fail(_ error: TunnelError) { lock.withLock { if first == nil { first = error } } }
}

private final class IdentityCheck: NIOSSHClientServerAuthenticationDelegate {
    private let known: HostIdentity?, outcome: Outcome
    init(known: HostIdentity?, outcome: Outcome) { self.known = known; self.outcome = outcome }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let found = HostIdentity(publicKey: String(openSSHPublicKey: hostKey))
        if found == known { validationCompletePromise.succeed(()); return }
        let error = known == nil ? TunnelError.newHost(found) : .changedHost(found)
        outcome.fail(error)
        validationCompletePromise.fail(error)
    }
}

private final class Offer: NIOSSHClientUserAuthenticationDelegate {
    private let username: String, signIn: SSHTunnel.SignIn, outcome: Outcome
    private var offered = 0                     // used on the connection's event loop only

    init(username: String, signIn: SSHTunnel.SignIn, outcome: Outcome) { self.username = username; self.signIn = signIn; self.outcome = outcome }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods, nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        var offer: NIOSSHUserAuthenticationOffer.Offer?
        var isKey = false
        switch signIn {
        case .password(let password):
            if offered == 0, availableMethods.contains(.password) { offer = .password(.init(password: password)) }
        case .keys(let keys):
            isKey = true
            if offered < keys.count, availableMethods.contains(.publicKey) { offer = .privateKey(.init(privateKey: keys[offered].key)) }
        }
        guard let offer else {
            outcome.fail(.signInRefused(keyTried: isKey))
            nextChallengePromise.fail(TunnelError.signInRefused(keyTried: isKey))
            return
        }
        offered += 1
        nextChallengePromise.succeed(NIOSSHUserAuthenticationOffer(username: username, serviceName: "", offer: offer))
    }
}

/// A channel inside SSH speaks in labelled pieces. The SSH connection carried inside it wants plain bytes.
private final class Unwrapper: ChannelDuplexHandler {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = SSHChannelData

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let piece = unwrapInboundIn(data)
        if piece.type == .channel, case .byteBuffer(let bytes) = piece.data { context.fireChannelRead(wrapInboundOut(bytes)) }
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        context.write(wrapOutboundOut(SSHChannelData(type: .channel, data: .byteBuffer(unwrapOutboundIn(data)))), promise: promise)
    }
}

private final class Watcher: ChannelInboundHandler {
    typealias InboundIn = Any
    private let ready: EventLoopPromise<Void>, outcome: Outcome
    init(ready: EventLoopPromise<Void>, outcome: Outcome) { self.ready = ready; self.outcome = outcome }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is UserAuthSuccessEvent { ready.succeed(()) }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: any Error) {
        ready.fail(error)
        context.close(promise: nil)
    }
}

// MARK: Channels

/// Screen Sharing's bytes inside SSH. It reads only when the decoder asks, so a busy screen cannot pile up in memory.
final class SSHStream: ByteTransport, @unchecked Sendable {
    private var channel: (any Channel)?         // set once, before anyone else sees this object
    // Below: used on the event loop only.
    private var buffered = Data()
    private var waiter: CheckedContinuation<Data, any Error>?
    private var ended = false

    func start(_ channel: any Channel) { self.channel = channel }

    func read() async throws -> Data {
        guard let channel else { throw RFBError.closed }
        return try await withCheckedThrowingContinuation { continuation in
            channel.eventLoop.execute { [self] in
                if !buffered.isEmpty { continuation.resume(returning: buffered); buffered = Data(); return }
                if ended { continuation.resume(throwing: RFBError.closed); return }
                waiter = continuation
                channel.read()
            }
        }
    }

    func write(_ data: Data, completion: @escaping @Sendable () -> Void) {
        guard let channel else { completion(); return }
        channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(bytes: data)))).whenComplete { _ in completion() }
    }

    func close() { channel?.close(promise: nil) }

    func arrived(_ bytes: ByteBuffer) { buffered.append(contentsOf: bytes.readableBytesView) }

    /// Everything that came with one read goes to the decoder together.
    func delivered() {
        guard let waiter, !buffered.isEmpty else { return }
        self.waiter = nil
        waiter.resume(returning: buffered)
        buffered = Data()
    }

    func end() {
        delivered()
        ended = true
        waiter?.resume(throwing: RFBError.closed)
        waiter = nil
    }

    var isWaiting: Bool { waiter != nil }
}

final class StreamHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    private let stream: SSHStream
    init(_ stream: SSHStream) { self.stream = stream }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let data = unwrapInboundIn(data)
        if case .channel = data.type, case .byteBuffer(let bytes) = data.data { stream.arrived(bytes) }
    }
    func channelReadComplete(context: ChannelHandlerContext) {
        stream.delivered()
        if stream.isWaiting { context.read() }
    }
    func channelInactive(context: ChannelHandlerContext) { stream.end() }
    func errorCaught(context: ChannelHandlerContext, error: any Error) { context.close(promise: nil) }
}

private final class ExecHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    private let command: String
    init(_ command: String) { self.command = command }
    func channelActive(context: ChannelHandlerContext) {
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: command, wantReply: false), promise: nil)
        context.fireChannelActive()
    }
}

private final class SubsystemHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    private let subsystem: String
    init(_ subsystem: String) { self.subsystem = subsystem }
    func channelActive(context: ChannelHandlerContext) {
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.SubsystemRequest(subsystem: subsystem, wantReply: false), promise: nil)
        context.fireChannelActive()
    }
}

private final class CommandHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    typealias OutboundOut = SSHChannelData
    private let limit: Int
    private let command: String, input: Data, done: EventLoopPromise<Data>
    private var output = Data(), status: Int?

    init(_ command: String, _ input: Data, _ limit: Int, _ done: EventLoopPromise<Data>) {
        self.command = command; self.input = input; self.limit = limit; self.done = done
    }

    func channelActive(context: ChannelHandlerContext) {
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: command, wantReply: false), promise: nil)
        if !input.isEmpty { context.write(wrapOutboundOut(SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(bytes: input)))), promise: nil) }
        context.flush()
        context.close(mode: .output, promise: nil)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let data = unwrapInboundIn(data)
        guard case .channel = data.type, case .byteBuffer(let bytes) = data.data else { return }
        output.append(contentsOf: bytes.readableBytesView)
        if output.count > limit { context.close(promise: nil) }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let exit = event as? SSHChannelRequestEvent.ExitStatus { status = exit.exitStatus }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        if status == 0, output.count <= limit { done.succeed(output) } else { done.fail(status.map(TunnelError.commandFailed) ?? .closed) }
    }
    func errorCaught(context: ChannelHandlerContext, error: any Error) { context.close(promise: nil) }
}

private actor SFTPBox {
    private var client: SFTPClient?
    private var opening: Task<SFTPClient, any Error>?
    private var unavailable = false

    func client(using tunnel: SSHTunnel) async throws -> SFTPClient {
        if unavailable { throw TunnelError.closed }
        if let client, await client.isOpen { return client }
        if let opening { return try await opening.value }
        let task = Task { try await SFTPClient.open(over: tunnel) }
        opening = task
        do {
            let opened = try await task.value
            client = opened
            opening = nil
            return opened
        } catch {
            opening = nil
            if !(error is CancellationError), tunnel.isOpen { unavailable = true }
            throw error
        }
    }

    func invalidate(_ bad: SFTPClient? = nil) async {
        if let bad, client !== bad { return }
        let old = client
        client = nil
        await old?.close()
    }
}
