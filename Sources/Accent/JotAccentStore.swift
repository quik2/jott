import Foundation
import Observation

/// The accent in use right now, shared by the window, the setup and the pill.
/// `JotColor` and `FlowPillPalette` read `palette` while views draw, so
/// SwiftUI redraws every accent use the moment `choice` changes.
///
/// Only the settings adapter (and the preview's mock) sets `choice`, from the
/// stored setting; nothing reads UserDefaults here.
@Observable
final class JotAccentStore {
    nonisolated(unsafe) static let shared = JotAccentStore()

    var choice: JotAccentChoice = .default {
        didSet { if choice != oldValue { palette = choice.palette } }
    }

    private(set) var palette: JotAccentPalette = .lagoon
}
