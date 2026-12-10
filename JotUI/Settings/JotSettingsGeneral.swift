import SwiftUI

/// Settings > General: the three shortcuts, then sounds and login.
struct JotSettingsGeneral: View {
    @Environment(JotServices.self) private var services

    var body: some View {
        let settings = services.settings
        JotSettingsPage(section: .general) {
            JotSettingsGroup("Shortcuts") {
                JotShortcutRow()
                JotSettingsDivider()
                JotShortcutRow(role: .handsFree)
                JotSettingsDivider()
                JotShortcutRow(role: .pasteLast)
            }
            JotSettingsGroup {
                JotSettingsRow("Sounds", subtitle: "A soft click when dictation starts and stops.") {
                    JotSettingsSwitch(label: "Sounds", isOn: settings.binding(\.soundsEnabled))
                }
                JotSettingsDivider()
                JotSettingsRow("Open at login", subtitle: "Jott starts when you log in to this Mac.") {
                    JotSettingsSwitch(label: "Open at login", isOn: settings.binding(\.openAtLogin))
                }
            }
        }
    }
}
