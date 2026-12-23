import CryptoKit
import Foundation
import Network
import NIOCore
import NIOSSH
import NIOTransportServices
import RFB

/// This device's own SSH key. The private half stays in the Keychain. The Mac gets the public line.
public struct SSHKey: Sendable {
    let key: Curve25519.Signing.PrivateKey
    public init() { key = Curve25519.Signing.PrivateKey() }
    public init(rawRepresentation: Data) throws { key = try Curve25519.Signing.PrivateKey(rawRepresentation: rawRepresentation) }
    public var rawRepresentation: Data { key.rawRepresentation }
    /// The line for ~/.ssh/authorized_keys on the Mac.
    public var publicLine: String { String(openSSHPublicKey: NIOSSHPrivateKey(ed25519Key: key).publicKey) + " farside" }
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
        case .signInRefused(true): "The Mac refused this device's SSH key. Add the key to the Mac, or sign in with a password."
        case .signInRefused(false): "The Mac refused the user name or password for the secure tunnel."
        case .unreachable(let why): "The secure tunnel could not reach the Mac. \(why)"
        case .forwardRefused: "The secure tunnel opened, but Screen Sharing did not answer on the Mac. Check that Screen Sharing is on."
        case .timedOut: "The Mac did not answer the secure tunnel in time. Check that Remote Login is on."
        case .closed: "The secure tunnel closed."
        case .commandFailed: "The Mac could not read or change its clipboard."
        case .sizesRefused: "This Mac did not let its screen size be changed this way. The Farside Helper can do it."
        }
    }
}

/// An SSH connection that carries Screen Sharing and the clipboard.
public final class SSHTunnel: @unchecked Sendable {
    public enum SignIn: Sendable { case password(String), key(SSHKey) }

    private static let group = NIOTSEventLoopGroup(loopCount: 1, defaultQoS: .userInteractive)
    private let channel: any Channel
    private init(_ channel: any Channel) { self.channel = channel }

    /// Stops before sending any password when the Mac is new or has changed: `newHost` and `changedHost` carry its
    /// identity, so the app can ask and then connect again with `known` set.
    public static func connect(host: String, port: Int = 22, username: String, signIn: SignIn, known: HostIdentity?) async throws -> SSHTunnel {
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
        return SSHTunnel(channel)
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

    /// Runs one command and returns what it printed.
    public func run(_ command: String, input: Data = Data(), seconds: Int = 10) async throws -> Data {
        let done = channel.eventLoop.makePromise(of: Data.self)
        do {
            let child = try await child(.session) { child in
                child.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).flatMapThrowing {
                    try child.pipeline.syncOperations.addHandler(CommandHandler(command, input, done))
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

    // Without a UTF-8 locale both tools turn accented letters into question marks.
    public func readClipboard() async throws -> String {
        String(decoding: try await run("LC_CTYPE=UTF-8 /usr/bin/pbpaste -Prefer txt"), as: UTF8.self)
    }

    public func writeClipboard(_ text: String) async throws {
        _ = try await run("LC_CTYPE=UTF-8 /usr/bin/pbcopy", input: Data(text.utf8))
    }

    public func close() { channel.close(promise: nil) }

    private func child(_ type: SSHChannelType, _ setUp: @escaping @Sendable (any Channel) -> EventLoopFuture<Void>) async throws -> any Channel {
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
    private var offered = false                 // used on the connection's event loop only

    init(username: String, signIn: SSHTunnel.SignIn, outcome: Outcome) { self.username = username; self.signIn = signIn; self.outcome = outcome }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods, nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        let isKey = if case .key = signIn { true } else { false }
        guard !offered, availableMethods.contains(isKey ? .publicKey : .password) else {
            outcome.fail(.signInRefused(keyTried: isKey))
            nextChallengePromise.fail(TunnelError.signInRefused(keyTried: isKey))
            return
        }
        offered = true
        let offer: NIOSSHUserAuthenticationOffer.Offer = switch signIn {
        case .password(let password): .password(.init(password: password))
        case .key(let key): .privateKey(.init(privateKey: NIOSSHPrivateKey(ed25519Key: key.key)))
        }
        nextChallengePromise.succeed(NIOSSHUserAuthenticationOffer(username: username, serviceName: "", offer: offer))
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
private final class SSHStream: ByteTransport, @unchecked Sendable {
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

private final class StreamHandler: ChannelInboundHandler {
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

private final class CommandHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    typealias OutboundOut = SSHChannelData
    private static let limit = 1024 * 1024
    private let command: String, input: Data, done: EventLoopPromise<Data>
    private var output = Data(), status: Int?

    init(_ command: String, _ input: Data, _ done: EventLoopPromise<Data>) { self.command = command; self.input = input; self.done = done }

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
        if output.count > Self.limit { context.close(promise: nil) }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let exit = event as? SSHChannelRequestEvent.ExitStatus { status = exit.exitStatus }
        context.fireUserInboundEventTriggered(event)
    }

    func channelInactive(context: ChannelHandlerContext) {
        if status == 0, output.count <= Self.limit { done.succeed(output) } else { done.fail(status.map(TunnelError.commandFailed) ?? .closed) }
    }
    func errorCaught(context: ChannelHandlerContext, error: any Error) { context.close(promise: nil) }
}
