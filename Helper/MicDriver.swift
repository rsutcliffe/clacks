import AppKit
import FastLink

/// Installs and removes the Clacks Microphone driver carried inside the helper.
/// A sound driver lives in a system folder, so macOS asks for an administrator's password each time.
enum MicDriver {
    private static let destination = "/Library/Audio/Plug-Ins/HAL/FarsideMicrophone.driver"
    private static var source: String? { Bundle.main.url(forResource: "FarsideMicrophone", withExtension: "driver")?.path }

    static var isInstalled: Bool { FileManager.default.fileExists(atPath: destination) }

    /// Returns what went wrong, or nil.
    @MainActor static func install() -> String? {
        guard let source else { return "This copy of Clacks Helper has no microphone driver in it." }
        guard let team = HelperRelease.ownTeam(), let ours = HelperRelease.requirement("com.richardsutcliffe.farside.microphone", team: team) else {
            return "This copy of Clacks Helper is not signed, so it cannot check the driver."
        }
        // The copy is checked, not the original: once it belongs to root nobody else can swap it.
        return run("/bin/mkdir -p /Library/Audio/Plug-Ins/HAL && /bin/rm -rf \(quoted(destination)) && /usr/bin/ditto \(quoted(source)) \(quoted(destination)) && /usr/sbin/chown -R root:wheel \(quoted(destination)) && { /usr/bin/codesign --verify --strict -R=\(quoted(ours)) \(quoted(destination)) || { /bin/rm -rf \(quoted(destination)); exit 1; }; } && /usr/bin/killall coreaudiod")
    }

    @MainActor static func remove() -> String? { run("/bin/rm -rf \(quoted(destination)) && /usr/bin/killall coreaudiod") }

    private static func quoted(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    @MainActor private static func run(_ command: String) -> String? {
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var error: NSDictionary?
        NSApp.activate()
        NSAppleScript(source: "do shell script \"\(escaped)\" with administrator privileges")?.executeAndReturnError(&error)
        guard let error else { return nil }
        if error[NSAppleScript.errorNumber] as? Int == -128 { return nil }          // cancelled at the password prompt
        return "The microphone could not be changed: \(error[NSAppleScript.errorMessage] as? String ?? "unknown error")"
    }
}
