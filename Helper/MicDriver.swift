import AppKit

/// Installs and removes the Farside Microphone driver carried inside the helper.
/// A sound driver lives in a system folder, so macOS asks for an administrator's password each time.
enum MicDriver {
    private static let destination = "/Library/Audio/Plug-Ins/HAL/FarsideMicrophone.driver"
    private static var source: String? { Bundle.main.url(forResource: "FarsideMicrophone", withExtension: "driver")?.path }

    static var isInstalled: Bool { FileManager.default.fileExists(atPath: destination) }

    /// Returns what went wrong, or nil.
    @MainActor static func install() -> String? {
        guard let source else { return "This copy of Farside Helper has no microphone driver in it." }
        // Checked first, so a damaged copy is never given to macOS to load.
        return run("/usr/bin/codesign --verify --strict \(quoted(source)) && /bin/mkdir -p /Library/Audio/Plug-Ins/HAL && /bin/rm -rf \(quoted(destination)) && /usr/bin/ditto \(quoted(source)) \(quoted(destination)) && /usr/sbin/chown -R root:wheel \(quoted(destination)) && /usr/bin/killall coreaudiod")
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
