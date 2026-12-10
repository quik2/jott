import SwiftUI

/// Settings > Privacy & data: what stays on this Mac, in four plain lines;
/// then what is stored (history, the texting style), and updates.
struct JotSettingsPrivacy: View {
    @Environment(JotServices.self) private var services
    @State private var confirmDeleteAll = false

    var body: some View {
        JotSettingsPage(section: .privacy) {
            JotPrivacySummary()
            JotSettingsGroup("Stored on this Mac") {
                JotSettingsRow("Keep history", subtitle: "Older dictations are deleted automatically.") {
                    Picker("", selection: services.settings.binding(\.retention)) {
                        ForEach(HistoryKeep.allCases) { Text($0.title).tag($0) }
                    }
                    .jotMenuPicker("Keep history")
                }
                JotSettingsDivider()
                JotSettingsRow("Delete all history", subtitle: historySubtitle) {
                    Button { confirmDeleteAll = true } label: {
                        Text("Delete All\u{2026}").foregroundStyle(JotColor.destructive)
                    }
                    .jotSecondaryButton()
                    .disabled(services.history.entries.isEmpty)
                }
                if let service = JotPersonalStyleHooks.service {
                    JotSettingsDivider()
                    JotForgetTextingStyleRow(service: service)
                }
            }
            if let updates = services.updates, updates.isAvailable {
                JotUpdatesGroup(updates: updates)
            }
        }
        .alert("Delete all history?", isPresented: $confirmDeleteAll) {
            Button("Delete All", role: .destructive) {
                withJotAnimation(JotMotion.gentle) { services.history.deleteAll() }
                JotHaptics.tap()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all \(JotInsights.formatNumber(services.history.entries.count)) dictations stored on this Mac. You can\u{2019}t undo this.")
        }
    }

    private var historySubtitle: String {
        let n = services.history.entries.count
        if n == 0 { return "Nothing stored right now." }
        return n == 1 ? "1 dictation on this Mac." : "\(JotInsights.formatNumber(n)) dictations on this Mac."
    }
}

/// The one summary: what Jott keeps, and the one thing that goes online.
private struct JotPrivacySummary: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(JotColor.ink)
                Text("Your words stay on this Mac.")
                    .font(JotFont.make(.large, .semibold))
                    .foregroundStyle(JotColor.primary)
            }
            VStack(alignment: .leading, spacing: 9) {
                line("waveform", "What you say is turned into text on this Mac.")
                line("internaldrive", "History, your Dictionary and your texting style are stored only here.")
                line("eye.slash", "What\u{2019}s on screen is used for one dictation, then forgotten.")
                line("arrow.down.circle", "Only Jott\u{2019}s helper goes online: for updates and the Polish model.")
            }
        }
        .padding(.horizontal, JotMetric.cardPaddingH)
        .padding(.vertical, JotMetric.cardPaddingV)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jotSurface()
        .accessibilityElement(children: .combine)
    }

    private func line(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(JotColor.secondary)
                .frame(width: 18)
            Text(text)
                .font(JotFont.meta)
                .foregroundStyle(JotColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// "Forget my texting style": deletes the summary and the kept examples.
private struct JotForgetTextingStyleRow: View {
    let service: any JotPersonalStyleServicing
    @State private var confirming = false

    var body: some View {
        JotSettingsRow("Forget my texting style",
                       subtitle: service.hasSavedStyle ? "Deletes what Jott learned. Your messages aren\u{2019}t touched."
                                                       : "Nothing learned yet.") {
            Button { confirming = true } label: {
                Text("Forget\u{2026}").foregroundStyle(service.hasSavedStyle ? JotColor.destructive : JotColor.tertiary)
            }
            .jotSecondaryButton()
            .disabled(!service.hasSavedStyle)
        }
        .alert("Forget your texting style?", isPresented: $confirming) {
            Button("Forget", role: .destructive) {
                withJotAnimation(JotMotion.gentle) { service.forget() }
                JotHaptics.tap()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Jott deletes the summary and the examples it kept. Your messages are not touched.")
        }
    }
}

/// What the update helper says, with its one button (Check Now, Restart or
/// the releases page). The switch is under Advanced: turning updates off is
/// rare, and it opens by itself while they are off.
private struct JotUpdatesGroup: View {
    let updates: any UpdatesProviding

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            JotSettingsGroup {
                JotSettingsRow("Updates", subtitle: message) { action }
            }
            JotSettingsAdvanced(expanded: !updates.automaticUpdates) {
                JotSettingsRow("Keep Jott up to date", subtitle: "Checks GitHub once a day and installs new versions.") {
                    JotSettingsSwitch(label: "Keep Jott up to date",
                                      isOn: Binding(get: { updates.automaticUpdates },
                                                    set: { updates.automaticUpdates = $0 }))
                }
            }
        }
    }

    private var message: String {
        if updates.isChecking { return "Checking for updates\u{2026}" }
        if let status = updates.status { return status.message }
        return updates.automaticUpdates ? "Jott checks for new versions once a day." : "Automatic updates are off."
    }

    @ViewBuilder private var action: some View {
        switch updates.status?.action {
        case .restart:
            Button("Restart to Update") { updates.restartToUpdate() }
                .jotSecondaryButton()
        case .openReleasePage:
            Button("Releases Page") { updates.openReleasePage() }
                .jotSecondaryButton()
                .accessibilityLabel("Open the releases page")
        case nil:
            if updates.automaticUpdates {
                if updates.isChecking {
                    ProgressView().controlSize(.small).accessibilityLabel("Checking")
                } else {
                    Button("Check Now") { updates.checkNow() }
                        .jotSecondaryButton()
                }
            }
        }
    }
}
