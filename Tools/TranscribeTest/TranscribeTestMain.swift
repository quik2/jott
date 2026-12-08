import Foundation

/// Runs the app's own LocalWhisperEngine and RuleCleanup on audio files from
/// the command line (`make transcribe-test FILE=...`). Prints timings and
/// text to stdout only; writes nothing. `--json` prints one JSON object per
/// file instead (keys: file, raw, clean, unfiltered, droppedStockPhrase,
/// tokenP, audioSeconds, whisperMs, error). `--no-vad` turns the VAD off, to
/// see what Whisper makes of raw non-speech.
@main
struct TranscribeTestMain {
    static func main() async {
        var arguments = Array(CommandLine.arguments.dropFirst())
        var modelPath: String?
        var vadPath: String?
        var vocabulary = ""
        var json = false
        var vad = true
        var files: [String] = []
        while !arguments.isEmpty {
            let argument = arguments.removeFirst()
            switch argument {
            case "--model": modelPath = arguments.isEmpty ? nil : arguments.removeFirst()
            case "--vad": vadPath = arguments.isEmpty ? nil : arguments.removeFirst()
            case "--vocabulary": vocabulary = arguments.isEmpty ? "" : arguments.removeFirst()
            case "--json": json = true
            case "--no-vad": vad = false
            default: files.append(argument)
            }
        }
        guard let modelPath, let vadPath, !files.isEmpty else {
            FileHandle.standardError.write(Data("usage: TranscribeTest --model <ggml model> --vad <silero model> [--vocabulary <words>] [--json] [--no-vad] <audio file>...\n".utf8))
            exit(64)
        }

        let engine = LocalWhisperEngine(paths: WhisperModelPaths(
            model: URL(fileURLWithPath: modelPath),
            vad: URL(fileURLWithPath: vadPath)
        ))
        do {
            let loadStart = DispatchTime.now()
            try engine.loadSynchronously()
            let totalMs = milliseconds(since: loadStart)
            let loadMs = engine.modelLoadMilliseconds ?? 0
            if !json {
                print(String(format: "model: %@", (modelPath as NSString).lastPathComponent))
                print(String(format: "model load: %.0f ms (plus %.0f ms warm-up)", loadMs, totalMs - loadMs))
            }
        } catch {
            print("model load failed: \(error.localizedDescription)")
            finish(engine, status: 1)
        }

        for file in files {
            let name = (file as NSString).lastPathComponent
            do {
                let result = try await engine.transcribe(fileURL: URL(fileURLWithPath: file), vocabulary: vocabulary, vad: vad)
                let rulesStart = DispatchTime.now()
                let cleaned = RuleCleanup.clean(result.text)
                let rulesMs = milliseconds(since: rulesStart)
                if json {
                    printJSON([
                        "file": name, "raw": result.text, "clean": cleaned,
                        "unfiltered": result.unfilteredText,
                        "droppedStockPhrase": result.droppedStockPhrase,
                        "tokenP": result.textTokenProbabilities.map(Double.init),
                        "audioSeconds": result.audioSeconds, "whisperMs": result.whisperMs,
                    ])
                    continue
                }
                print("---")
                print("file: \(name)")
                print(String(
                    format: "audio: %.2f s | decode: %.1f ms | whisper: %.0f ms | rules: %.2f ms",
                    result.audioSeconds, result.audioDecodeMs, result.whisperMs, rulesMs
                ))
                // Segments are separated by new lines, as whisper-server returned them.
                print("raw: \(result.text.replacingOccurrences(of: "\n", with: "\\n"))")
                print("clean: \(cleaned)")
                if result.droppedStockPhrase {
                    print("stock-phrase filter fired on: \(result.unfilteredText)")
                }
            } catch {
                if json {
                    printJSON(["file": name, "error": error.localizedDescription])
                    continue
                }
                print("---")
                print("file: \(name)")
                print("error: \(error.localizedDescription)")
            }
        }
        finish(engine, status: 0)
    }

    /// Frees the model before exit; after a failed load whisper.cpp leaves
    /// Metal buffers that would trip ggml's teardown assertion, so skip it.
    private static func finish(_ engine: LocalWhisperEngine, status: Int32) -> Never {
        let safe = engine.shutDown()
        fflush(stdout)
        if safe { exit(status) }
        _exit(status)
    }

    private static func printJSON(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8) else { return }
        print(line)
    }

    private static func milliseconds(since start: DispatchTime) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
    }
}
