import Foundation
import NIOCore
import NIOSSH

/// A shell on the Mac with a terminal of its own.
public struct Shell: Sendable {
    private let channel: any Channel
    private let stream: SSHStream
    private let exit: Exit

    init(_ channel: any Channel, _ stream: SSHStream, _ exit: Exit) { self.channel = channel; self.stream = stream; self.exit = exit }

    /// Throws once the shell has ended or the connection is lost.
    public func read() async throws -> Data { try await stream.read() }
    public func write(_ data: Data) { stream.write(data) {} }
    public func close() { stream.close() }
    /// True when the shell itself finished, as after `exit`, and not because the connection dropped.
    public var exited: Bool { exit.happened }

    public func resize(columns: Int, rows: Int) {
        let request = SSHChannelRequestEvent.WindowChangeRequest(terminalCharacterWidth: columns, terminalRowHeight: rows, terminalPixelWidth: 0, terminalPixelHeight: 0)
        channel.eventLoop.execute { [channel] in channel.triggerUserOutboundEvent(request, promise: nil) }
    }
}

extension SSHTunnel {
    /// Where Homebrew and MacPorts put tmux. A command run over SSH does not have them in its PATH.
    static let tmux = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/opt/local/bin/tmux"]

    /// `keeping` runs the shell inside tmux where the Mac has it, so that it is still there after the connection is gone.
    public func shell(columns: Int, rows: Int, keeping: Bool) async throws -> Shell {
        try await shell(columns: columns, rows: rows, command: keeping ? Self.keptShell(tmux: Self.tmux) : nil)
    }

    static func keptShell(tmux: [String]) -> String {
        let look = tmux.isEmpty ? "" : "for t in \(tmux.joined(separator: " ")); do [ -x \"$t\" ] && exec \"$t\" -u new -A -s clacks \\; set mouse on; done; "
        return "exec /bin/sh -c '\(look)exec \"${SHELL:-/bin/zsh}\" -l'"
    }

    func shell(columns: Int, rows: Int, command: String?) async throws -> Shell {
        let stream = SSHStream()
        let exit = Exit()
        let terminal = SSHChannelRequestEvent.PseudoTerminalRequest(wantReply: false, term: "xterm-256color", terminalCharacterWidth: columns, terminalRowHeight: rows, terminalPixelWidth: 0, terminalPixelHeight: 0, terminalModes: SSHTerminalModes([:]))
        do {
            let child = try await child(.session) { child in
                child.setOption(ChannelOptions.autoRead, value: false).flatMapThrowing {
                    try child.pipeline.syncOperations.addHandlers(TerminalHandler(terminal, command, exit), StreamHandler(stream))
                }
            }
            stream.start(child)
            return Shell(child, stream, exit)
        } catch { throw TunnelError.closed }
    }
}

final class Exit: @unchecked Sendable {
    private let lock = NSLock()
    private var seen = false
    var happened: Bool { lock.withLock { seen } }
    func note() { lock.withLock { seen = true } }
}

/// Asks for the terminal, then for what runs in it, and notes when that finishes.
private final class TerminalHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    private let terminal: SSHChannelRequestEvent.PseudoTerminalRequest, command: String?, exit: Exit
    init(_ terminal: SSHChannelRequestEvent.PseudoTerminalRequest, _ command: String?, _ exit: Exit) { self.terminal = terminal; self.command = command; self.exit = exit }

    func channelActive(context: ChannelHandlerContext) {
        context.triggerUserOutboundEvent(terminal, promise: nil)
        // Without a UTF-8 locale the shell mangles accented letters.
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.EnvironmentRequest(wantReply: false, name: "LC_CTYPE", value: "UTF-8"), promise: nil)
        if let command {
            context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: command, wantReply: false), promise: nil)
        } else {
            context.triggerUserOutboundEvent(SSHChannelRequestEvent.ShellRequest(wantReply: false), promise: nil)
        }
        context.fireChannelActive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is SSHChannelRequestEvent.ExitStatus || event is SSHChannelRequestEvent.ExitSignal { exit.note() }
        context.fireUserInboundEventTriggered(event)
    }
}
