import Foundation

/// The language models Polish can run, and the exact files each one needs.
///
/// Compiled into both the app and the update helper. The app uses it to tell
/// whether a model is installed; the helper (`JotUpdater fetch-model`) uses it
/// to know what to download and what each file must hash to. It holds no URL
/// and no host name: where the files come from is in `PolishModelSources`,
/// which only the helper compiles, so the app binary names no model host
/// (`Tools/verify-privacy.sh` checks).
///
/// Files live in `~/Library/Application Support/<App>/Models/<model name>/`.
struct PolishModelFile: Equatable {
    let name: String
    let size: Int64
    /// Lowercase hexadecimal SHA-256 of the whole file.
    let sha256: String
}

struct PolishModel: Equatable {
    /// Also the folder under `Models/`.
    let name: String
    /// Who published the files (the repository owner they come from).
    let publisher: String
    let licence: String
    /// Physical memory the model needs to run well, or nil when any Mac that
    /// runs Jott has enough.
    let requiredMemoryGB: Int?
    let files: [PolishModelFile]

    var directoryName: String { name }
    var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    func directory(in modelsDirectory: URL) -> URL {
        modelsDirectory.appendingPathComponent(directoryName, isDirectory: true)
    }

    /// True when every file is in place with exactly its catalogued size.
    /// The helper renames a file into place only after its SHA-256 matched,
    /// so the size is enough at load time. A symbolic link or folder in a
    /// file's place does not count.
    func isInstalled(in modelsDirectory: URL) -> Bool {
        let folder = directory(in: modelsDirectory)
        return files.allSatisfy { file in
            let path = folder.appendingPathComponent(file.name).path
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  (attributes[.type] as? FileAttributeType) == .typeRegular,
                  let size = attributes[.size] as? NSNumber else { return false }
            return size.int64Value == file.size
        }
    }
}

enum PolishModelCatalog {
    /// What the app's "On" setting uses: Gemma 4 E4B, 4-bit, with its
    /// multi-token-prediction draft model.
    static let standard = PolishModel(
        name: "gemma-4-e4b",
        publisher: "ggml-org",
        licence: "Apache-2.0",
        requiredMemoryGB: nil,
        files: [
            PolishModelFile(name: "gemma-4-E4B-it-Q4_0.gguf", size: 4_590_807_392,
                            sha256: "a555b900214b477d8880e7832e0b8925e139b0159640036b09fe472b6f2097f2"),
            PolishModelFile(name: "mtp-gemma-4-E4B-it-Q4_0.gguf", size: 59_678_240,
                            sha256: "d19a11e4fd5019967d9296f77f4d3e139c8903909f70c3a9cf009c9af4b9b88d"),
        ])

    /// "Max": Gemma 4 12B, 4-bit, with its draft model. Needs 32 GB of memory.
    static let large = PolishModel(
        name: "gemma-4-12b",
        publisher: "ggml-org",
        licence: "Apache-2.0",
        requiredMemoryGB: 32,
        files: [
            PolishModelFile(name: "gemma-4-12B-it-Q4_0.gguf", size: 7_219_673_216,
                            sha256: "3712b9bd32cae83a22f67ee7a4466d8d7a4f21646ac8a07d19bf9418e8767a70"),
            PolishModelFile(name: "mtp-gemma-4-12B-it-Q4_0.gguf", size: 253_708_960,
                            sha256: "b894e614824dfc2746b26d3c3ba78c50000a464382682502392b4325257b7602"),
        ])

    static let models: [PolishModel] = [standard, large]

    static func model(named name: String) -> PolishModel? {
        models.first { $0.name == name }
    }
}
