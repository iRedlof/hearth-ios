import AppIntents

/// The actions Hearth offers to Siri and the Shortcuts app as soon as it is installed.
struct HearthShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CpCheckNowIntent(),
                    phrases: ["Check ChargePoint in \(.applicationName)",
                              "Check ChargePoint with \(.applicationName)"],
                    shortTitle: "Check ChargePoint",
                    systemImageName: "bolt.car")
    }
}
