import AVFoundation
import Foundation

/// `WhisperAudio.loadSamples` on synthetic WAV files of other rates and
/// channel counts. Before the fix, anything but 16 kHz mono failed because
/// `AVAudioFile.read` throws at the end of the file.
enum WhisperAudioTests {
    static func run() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("JotWhisperAudioTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        // 1.5 s of a 440 Hz tone at each rate, plus odd lengths that do not
        // fill the last read chunk.
        let cases: [(rate: Double, channels: AVAudioChannelCount, seconds: Double)] = [
            (8_000, 1, 1.5),
            (16_000, 1, 1.5),
            (24_000, 1, 1.5),
            (44_100, 1, 0.73),
            (48_000, 1, 1.5),
            (48_000, 2, 1.5),
            (48_000, 2, 3.0001),
        ]
        for testCase in cases {
            let url = directory.appendingPathComponent("tone-\(Int(testCase.rate))-\(testCase.channels)-\(testCase.seconds).wav")
            let frames = writeTone(to: url, rate: testCase.rate, channels: testCase.channels, seconds: testCase.seconds)
            let samples: [Float]
            do {
                samples = try WhisperAudio.loadSamples(from: url)
            } catch {
                TestSupport.expect(false, "Reading \(url.lastPathComponent) threw: \(error)")
                return
            }
            let expected = Double(frames) * WhisperSettings.sampleRate / testCase.rate
            TestSupport.expect(
                abs(Double(samples.count) - expected) <= 2,
                "\(url.lastPathComponent): expected about \(Int(expected)) samples, got \(samples.count)"
            )
            // The tone survives resampling and the stereo mix-down.
            let rms = (samples.reduce(0) { $0 + Double($1 * $1) } / Double(max(1, samples.count))).squareRoot()
            TestSupport.expect(rms > 0.2 && rms < 0.4, "\(url.lastPathComponent): tone RMS \(rms)")
        }

        // An empty file gives no samples; a file that is not audio throws.
        let empty = directory.appendingPathComponent("empty.wav")
        _ = writeTone(to: empty, rate: 48_000, channels: 1, seconds: 0)
        TestSupport.expectEqual((try? WhisperAudio.loadSamples(from: empty))?.count, 0)

        let junk = directory.appendingPathComponent("junk.wav")
        try? Data(repeating: 0x5A, count: 1000).write(to: junk)
        do {
            _ = try WhisperAudio.loadSamples(from: junk)
            TestSupport.expect(false, "A file that is not audio must throw")
        } catch let error as LocalWhisperError {
            if case .audioUnreadable = error {} else {
                TestSupport.expect(false, "Unexpected error \(error)")
            }
        } catch {
            TestSupport.expect(false, "Unexpected error \(error)")
        }
    }

    /// Writes a 16-bit PCM WAV with a 440 Hz tone at amplitude 0.42 (RMS 0.3)
    /// on every channel and returns the number of frames written.
    @discardableResult
    private static func writeTone(to url: URL, rate: Double, channels: AVAudioChannelCount, seconds: Double) -> Int {
        let frames = Int((rate * seconds).rounded())
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: Int(channels),
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        guard
            let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false),
            let file = try? AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        else {
            TestSupport.expect(false, "Could not create \(url.lastPathComponent)")
            return 0
        }
        guard frames > 0 else { return 0 }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let data = buffer.floatChannelData else {
            TestSupport.expect(false, "Could not allocate a buffer")
            return 0
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        for frame in 0..<frames {
            let value = Float(0.42 * sin(2 * Double.pi * 440 * Double(frame) / rate))
            for channel in 0..<Int(channels) {
                data[channel][frame] = value
            }
        }
        do {
            try file.write(from: buffer)
        } catch {
            TestSupport.expect(false, "Could not write \(url.lastPathComponent): \(error)")
        }
        return frames
    }
}
