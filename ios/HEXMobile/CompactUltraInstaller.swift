import CoreML
import Foundation

/// The app alone installs the optional encoder. The keyboard reads only a completed generation.
nonisolated struct CompactUltraInstaller: Sendable {
    enum Failure: Error { case integrity, space, compilation }

    static let source = URL(
        string: "https://github.com/shelajev/ZvuKey/releases/download/compact-ultra-v1/CompactUltra-Encoder.zip"
    )!
    static let archive = ModelFilePin(
        bytes: 605_290_144, sha256: CompactUltraModel.digest
    )
    static let files = [
        "Manifest.json": ModelFilePin(
            bytes: 544, sha256: "c73bb26716cc17125c48665798b6c7604b6556932983fb9185c6b3ed364d30c5"
        ),
        "Data/com.apple.CoreML/model.mlmodel": ModelFilePin(
            bytes: 575_451, sha256: "68d4be2ee1f394a0315adb652d8e6e3c0aaa0a595804ba4cc7c86511bac1bbcc"
        ),
        "Data/com.apple.CoreML/weights/weight.bin": ModelFilePin(
            bytes: 604_712_064, sha256: "a5691cfefda648bf2ee881046d63ed9b1d0fa2d73c60729c83f02fe85bef7c06"
        )
    ]
    static let requiredSpace: Int64 = 2_000_000_000
    let root: URL

    init(root: URL = SpeechModelStore.root) {
        self.root = root
    }

    var staging: URL { root.appendingPathComponent(".compact-ultra-v1.partial", isDirectory: true) }
    var target: URL { CompactUltraModel.directory(in: root) }

    func remove() throws {
        try removeIfPresent(staging)
        try removeIfPresent(target)
    }

    private func removeIfPresent(_ url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
            return
        }
    }

    func download(cellular: Bool, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await install { destination in
            try await ModelDownload.fetch(
                source: Self.source, size: Self.archive.bytes, cellular: cellular, progress: progress
            ) { file in
                try FileManager.default.moveItem(at: file, to: destination)
            }
        }
    }

    func install(fetch: @Sendable (URL) async throws -> Void) async throws {
        try Task.checkCancellation()
        let files = FileManager.default
        try removeIfPresent(staging)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let capacity = try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let space = capacity.volumeAvailableCapacityForImportantUsage, space < Self.requiredSpace {
            throw Failure.space
        }
        var folder = staging
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? removeIfPresent(staging) }
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)

        let zip = staging.appendingPathComponent("encoder.zip")
        try await fetch(zip)
        guard try Self.archive.matches(zip) else { throw Failure.integrity }
        let source = staging.appendingPathComponent("CompactUltra-Encoder", isDirectory: true)
        try CleanupV3Archive.unpack(
            archive: zip, destination: staging, root: source.lastPathComponent,
            limits: .init(entries: 5, bytes: UInt64(Self.archive.bytes))
        )
        try files.removeItem(at: zip)
        let package = source.appendingPathComponent("Folded.mlpackage", isDirectory: true)
        for (name, pin) in Self.files {
            guard try pin.matches(package.appendingPathComponent(name)) else { throw Failure.integrity }
        }

        try Task.checkCancellation()
        let compiled = try await MLModel.compileModel(at: package)
        defer { try? removeIfPresent(compiled) }
        try Task.checkCancellation()
        try files.removeItem(at: source)
        let encoder = staging.appendingPathComponent(CompactUltraModel.encoderName, isDirectory: true)
        try files.moveItem(at: compiled, to: encoder)
        guard files.fileExists(atPath: encoder.appendingPathComponent("coremldata.bin").path) else {
            throw Failure.compilation
        }
        try Data(Self.archive.sha256.utf8).write(
            to: staging.appendingPathComponent(CompactUltraModel.complete),
            options: [.atomic, .completeFileProtectionUnlessOpen]
        )
        try Task.checkCancellation()
        if files.fileExists(atPath: target.path) {
            _ = try files.replaceItemAt(target, withItemAt: staging, options: .usingNewMetadataOnly)
        } else {
            try files.moveItem(at: staging, to: target)
        }
    }
}


/// Only the model components consumed alongside Folded.mlmodelc. This directory
/// has its own completion marker and never impersonates a full Ultra installation.
extension CompactUltraInstaller {
    static let supportRevision = "95eaa59a39d4394f047a4dc5cce480388a60d1b6"
    static let supportFiles: [(String, ModelFilePin)] = [
        ("Decoder.mlmodelc/analytics/coremldata.bin", ModelFilePin(bytes: 243, sha256: "fe92b6cfaa012abd5248c0bc877832f19807015abffc60d87b8ccc8ccb48b3b5")),
        ("Decoder.mlmodelc/coremldata.bin", ModelFilePin(bytes: 560, sha256: "3b06e66768f0df7e21795f50e2b29300e33eeb1a2579dc42c695279c2d308497")),
        ("Decoder.mlmodelc/model.mil", ModelFilePin(bytes: 13110, sha256: "956f600207f88396017ca5c96cfa3acd5bfee60835a5b44b762e033a8fb28955")),
        ("Decoder.mlmodelc/weights/weight.bin", ModelFilePin(bytes: 23604992, sha256: "02a0d219f281b9665bc10c8768649403b2eebbbf4b44c627041d948e0de11bb4")),
        ("JointDecisionv3.mlmodelc/analytics/coremldata.bin", ModelFilePin(bytes: 243, sha256: "68d38ca646aebafa7a9329e2efda50f5767c49e89fdb5f77f212072bb66f97c4")),
        ("JointDecisionv3.mlmodelc/coremldata.bin", ModelFilePin(bytes: 592, sha256: "5e3af5a4ce686f6c237cadbd9284e10d333bc0e1546633cd0e430e6194044bc4")),
        ("JointDecisionv3.mlmodelc/model.mil", ModelFilePin(bytes: 11777, sha256: "791b3c3cf3eb2079c84623fc880f6bba008d1366e5f8b03e9a8ed8bd4d7194a0")),
        ("JointDecisionv3.mlmodelc/weights/weight.bin", ModelFilePin(bytes: 12642764, sha256: "3f310b85b82341c53ec383025ab094a4e462ee1c592e1ad7c6bfe39cff66ca25")),
        ("Preprocessor.mlmodelc/analytics/coremldata.bin", ModelFilePin(bytes: 243, sha256: "c9beeb989c8d66f8be11df59bc6df277ec76cee404f6865b46243835ef562f6d")),
        ("Preprocessor.mlmodelc/coremldata.bin", ModelFilePin(bytes: 486, sha256: "dbde3f2300842c1fd51ef3ff948a0bcffe65ffd2dca10707f2509f32c1d65b1d")),
        ("Preprocessor.mlmodelc/metadata.json", ModelFilePin(bytes: 2841, sha256: "2a98699e22d279dd37fa1d238aeb1c6db1df0d6fad687775324157689d8f3acf")),
        ("Preprocessor.mlmodelc/model.mil", ModelFilePin(bytes: 28181, sha256: "4b8518a956450fec57f06c2a21bdffc26973f7f1fa6842fb38fe917f896b6b93")),
        ("Preprocessor.mlmodelc/weights/weight.bin", ModelFilePin(bytes: 491072, sha256: "129b76e3aeafa8afa3ea76d995b964b145fe83700d579f6ff42c4c38fa0968ea")),
        ("parakeet_vocab.json", ModelFilePin(bytes: 151122, sha256: "7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735")),
    ]

    var support: URL { SpeechModelStore.keyboardSupport(in: root) }

    var hasSupport: Bool {
        SpeechModelStore.isComplete(support) && Self.supportFiles.allSatisfy { name, pin in
            pin.hasExpectedSize(support.appendingPathComponent(name))
        }
    }

    func installSupport(cellular: Bool, progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let old = SpeechModelStore.availableParakeetUltra(in: root)
        let total = Self.supportFiles.reduce(Int64(0)) { $0 + $1.1.bytes }
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        var completed: Int64 = 0
        for (name, pin) in Self.supportFiles {
            try Task.checkCancellation()
            let file = support.appendingPathComponent(name)
            if try !pin.matches(file) {
                SpeechModelStore.clearComplete(support)
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                let previous = old.appendingPathComponent(name)
                let tmp = support.appendingPathComponent(".part")
                try removeIfPresent(tmp)
                defer { try? removeIfPresent(tmp) }
                if try pin.matches(previous) {
                    try fm.copyItem(at: previous, to: tmp)
                } else {
                    let source = URL(string: "https://huggingface.co/FluidInference/parakeet-ultra-coreml/resolve/\(Self.supportRevision)/\(name)")!
                    let prior = completed
                    try await ModelDownload.fetch(source: source, size: pin.bytes, cellular: cellular, progress: { part in
                        progress((Double(prior) + part * Double(pin.bytes)) / Double(total))
                    }) { url in
                        try FileManager.default.moveItem(at: url, to: tmp)
                    }
                }
                guard try pin.matches(tmp) else { throw Failure.integrity }
                try removeIfPresent(file)
                try fm.moveItem(at: tmp, to: file)
            }
            completed += pin.bytes
            progress(Double(completed) / Double(total))
        }
        try Task.checkCancellation()
        SpeechModelStore.markComplete(support)
        guard hasSupport else { throw Failure.integrity }
    }
}
