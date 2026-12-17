import Foundation

/// When the nine ticks run a clock. Only while Jott is doing something for
/// you (listening, polishing): every other state is drawn once and then
/// costs nothing, so a resting Jott schedules no frames at all. Pure, so
/// the tests hold this line.
enum IslandTickClock {
    enum Mode: Equatable {
        case rest, hover, listening, sweep, filling, blocked
    }

    static func runs(_ mode: Mode) -> Bool {
        switch mode {
        case .listening, .sweep: return true
        case .rest, .hover, .filling, .blocked: return false
        }
    }

    /// Frames per second while it runs: the voice at 60, the sweep at 30.
    static func rate(_ mode: Mode) -> Double {
        mode == .listening ? 60 : 30
    }
}
