import CryptoKit
import FastLink
import Foundation

/// Puts Clacks Helper on a Mac over SSH, using only tools that come with macOS. It goes in the user's own
/// Applications folder, so no administrator password is involved.
public struct HelperInstaller: Sendable {
    public enum Failure: Int, Error, LocalizedError {
        case nobodyLoggedIn = 3, damaged, unsigned, notMoved, notOpened, newer

        public var errorDescription: String? {
            switch self {
            case .nobodyLoggedIn: "Log in on the Mac first. The helper cannot be installed while it shows the login window."
            case .damaged: "The copy arrived damaged, so nothing was changed. Try again."
            case .unsigned: "The Mac did not accept the helper's signature, so nothing was changed."
            case .notMoved: "The helper could not be put in the Applications folder in your home folder."
            case .notOpened: "The helper was installed but did not open. Open it from Applications in your home folder on the Mac."
            case .newer: "The Mac already has a newer helper, so nothing was changed. Update Clacks on this device."
            }
        }
    }

    static let app = "Clacks Helper.app", process = "Clacks Helper", identifier = "com.richardsutcliffe.farside.helper"
    /// What the helper was called before. An install or removal takes that copy away too.
    static let formerly = "Farside Helper"
    let tunnel: SSHTunnel
    /// Shell text for the two folders. Tests use temporary ones.
    var applications = "$HOME/Applications"
    var support = "$HOME/Library/Application Support/Farside Helper"
    /// Off in tests, which must not stop or open a real helper.
    var runs = true

    public init(_ tunnel: SSHTunnel) { self.tunnel = tunnel }

    /// Installs or replaces. With a key, the helper is also given this device to pair with, which the person at the
    /// Mac then allows.
    public func install(zip: Data, pairing: (key: PairedKey, device: String)?) async throws {
        let sum = SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()
        var script = """
        set -u
        umask 077
        \(runs ? "[ \"$(stat -f %u /dev/console)\" = \"$(id -u)\" ] || exit 3" : ":")
        t=$(mktemp -d) || exit 6
        trap 'rm -rf "$t"' EXIT
        cat > "$t/helper.zip" || exit 4
        [ "$(shasum -a 256 "$t/helper.zip" | cut -d' ' -f1)" = \(sum) ] || exit 4
        ditto -x -k "$t/helper.zip" "$t/new" || exit 4
        codesign --verify --strict --deep "$t/new/\(Self.app)" || exit 5
        codesign -dv "$t/new/\(Self.app)" 2>&1 | grep -qx "Identifier=\(Self.identifier)" || exit 5
        d="\(applications)"
        mkdir -p "$d" || exit 6
        # An app that is behind must not put its older helper over a newer one.
        have=$(plutil -extract CFBundleVersion raw "$d/\(Self.app)/Contents/Info.plist" 2>/dev/null) || have=0
        mine=$(plutil -extract CFBundleVersion raw "$t/new/\(Self.app)/Contents/Info.plist" 2>/dev/null) || mine=0
        [ "$have" -le "$mine" ] || exit 8
        """
        if runs { script += "\n" + Self.quit }
        script += "\n[ ! -e \"$d/\(Self.formerly).app\" ] || mv \"$d/\(Self.formerly).app\" \"$t/former\""
        script += """

        [ ! -e "$d/\(Self.app)" ] || mv "$d/\(Self.app)" "$t/old" || exit 6
        mv "$t/new/\(Self.app)" "$d/\(Self.app)" || { [ ! -e "$t/old" ] || mv "$t/old" "$d/\(Self.app)"; exit 6; }
        """
        try await run(script, input: zip)

        if let pairing {
            let file = try JSONEncoder().encode(PairingFile(name: pairing.device, key: pairing.key))
            try await run("""
            umask 077
            s="\(support)"
            mkdir -p "$s" && chmod 700 "$s" && rm -f "$s/\(PairingFile.name)" && cat > "$s/\(PairingFile.name)" || exit 6
            """, input: file)
        }
        if runs { try await run("open \"\(applications)/\(Self.app)\" || exit 7") }
    }

    /// Stops the helper and moves it to the Mac's Trash.
    public func remove() async throws {
        try await run("""
        d="\(applications)"
        \(runs ? Self.quit : ":")
        for n in "\(Self.process)" "\(Self.formerly)"; do
            [ ! -e "$d/$n.app" ] || mv "$d/$n.app" "$HOME/.Trash/$n $(date +%s).app" || exit 6
        done
        """)
    }

    /// Asks the running helper to stop and waits for it, so it is not replaced while it runs.
    private static let quit = """
    pkill -U "$(id -u)" -x "\(process)|\(formerly)"
    for i in 1 2 3 4 5 6 7 8 9 10; do pgrep -U "$(id -u)" -x "\(process)|\(formerly)" >/dev/null || break; sleep 0.3; done
    """

    private func run(_ script: String, input: Data = Data()) async throws {
        // The account's login shell may not be a Bourne shell, so bash is named. Base64 needs no quoting.
        let command = "/bin/bash -c \"$(echo \(Data(script.utf8).base64EncodedString()) | base64 -d)\""
        do { _ = try await tunnel.run("/bin/sh -c '\(command)'", input: input, seconds: 90) } catch TunnelError.commandFailed(let status) {
            throw Failure(rawValue: status) ?? TunnelError.commandFailed(status)
        }
    }
}
