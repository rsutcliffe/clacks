import AppIntents

/// Offered in Shortcuts, Spotlight and Siri without any setting up.
struct FarsideShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ConnectMacIntent(), phrases: ["Connect to \(\.$mac) in \(.applicationName)", "Connect to a Mac in \(.applicationName)"],
                    shortTitle: "Connect to Mac", systemImageName: "desktopcomputer")
        AppShortcut(intent: WakeMacIntent(), phrases: ["Wake \(\.$mac) with \(.applicationName)", "Wake a Mac with \(.applicationName)"],
                    shortTitle: "Wake Mac", systemImageName: "power")
    }
}
