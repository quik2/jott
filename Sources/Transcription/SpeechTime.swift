import Foundation

/// How long someone was actually speaking in a recording: the time in voiced
/// stretches, with the pauses between words inside a stretch counted and the
/// silence before, after and between thoughts left out. Speaking speed on
/// Home divides words by this, so a hands-free dictation that sat open in
/// silence for a minute does not read as "4 wpm".
///
/// Energy-based and deliberately simple: 30 ms frames, a frame is voiced
/// when it is well above the recording's own quiet level, and voiced frames
/// closer than `bridge` are joined. Pure, so it is unit-tested.
enum SpeechTime {
    static let frameSeconds = 0.03
    /// A frame is voiced this far above the quiet level (10th percentile).
    static let marginDB: Float = 15
    /// ...and never below this absolute level, so a silent recording is 0 s,
    static let minimumDB: Float = -50
    /// ...and never above this one, so a recording that is speech from end
    /// to end (no quiet frames to measure) still counts.
    static let ceilingDB: Float = -35
    /// Gaps shorter than this between voiced frames count as speaking.
    static let bridge = 0.35

    static func voicedSeconds(samples: [Float], sampleRate: Double) -> Double {
        let frameLength = max(1, Int(frameSeconds * sampleRate))
        let frameCount = samples.count / frameLength
        guard frameCount > 0 else { return 0 }
        var levels = [Float](repeating: -120, count: frameCount)
        samples.withUnsafeBufferPointer { buffer in
            for f in 0..<frameCount {
                var sum: Float = 0
                let start = f * frameLength
                for i in start..<(start + frameLength) { sum += buffer[i] * buffer[i] }
                let rms = (sum / Float(frameLength)).squareRoot()
                levels[f] = rms > 0 ? max(-120, 20 * log10(rms)) : -120
            }
        }
        let quiet = levels.sorted()[frameCount / 10]
        let threshold = max(min(quiet + marginDB, ceilingDB), minimumDB)
        let bridgeFrames = Int((bridge / frameSeconds).rounded())
        var voiced = 0
        var lastVoiced: Int?
        for (f, level) in levels.enumerated() where level >= threshold {
            if let last = lastVoiced, f - last <= bridgeFrames {
                voiced += f - last
            } else {
                voiced += 1
            }
            lastVoiced = f
        }
        return Double(voiced) * Double(frameLength) / sampleRate
    }
}
