import AppKit
import SwiftUI

@main
struct JotApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @AppStorage("show_menu_bar_icon") private var showMenuBarIcon = true
    private var islandEnabled: Bool { appDelegate.appState.overlayManager.islandEnabled }

    var body: some Scene {
        // With the island on, the app delegate's status item is the icon
        // (a click opens the island); this menu stays for the old pill.
        MenuBarExtra(isInserted: Binding(get: { showMenuBarIcon && !islandEnabled },
                                         set: { showMenuBarIcon = $0 })) {
            MenuBarView()
                .environmentObject(appDelegate.appState)
        } label: {
            MenuBarLabel()
                .environmentObject(appDelegate.appState)
        }
    }
}

@MainActor
struct MenuBarLabel: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var notificationManager = VocabularyNotificationManager.shared

    var body: some View {
        HStack(spacing: 4) {
            if notificationManager.showCheckmark {
                Image(systemName: "checkmark")
            }
            // The brand's template glyphs (Branding/out/menubar): the icon's
            // stroke and dot at rest, and their inverse (a filled tile with
            // the mark knocked out) while listening.
            Image(nsImage: appState.isRecording ? MenuBarIcon.recording : MenuBarIcon.idle)
                .renderingMode(.template)
                .accessibilityLabel(appState.isRecording ? "\(AppName.displayName), listening" : AppName.displayName)
        }
        .animation(.easeInOut(duration: 0.2), value: notificationManager.showCheckmark)
    }
}

/// Template images bundled in Contents/Resources (@1x, @2x, @3x PNGs),
/// 22 x 18 pt: the mark is wider than it is tall.
enum MenuBarIcon {
    static let idle = load("JotMenuTemplate", fallbackSymbol: "waveform")
    static let recording = load("JotMenuRecordingTemplate", fallbackSymbol: "record.circle")

    private static func load(_ name: String, fallbackSymbol: String) -> NSImage {
        let image = Bundle.main.image(forResource: name)
            ?? NSImage(systemSymbolName: fallbackSymbol, accessibilityDescription: nil)
            ?? NSImage()
        image.isTemplate = true
        if image.size.width > 0, image.size.height > 0 {
            image.size = NSSize(width: 18 * image.size.width / image.size.height, height: 18)
        }
        return image
    }
}
