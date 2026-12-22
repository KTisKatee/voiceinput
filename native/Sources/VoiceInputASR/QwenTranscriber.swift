import Foundation
import MLX
import MLXAudioSTT

/// In-process Qwen3-ASR (MLX 8-bit) transcriber, replacing the Python
/// daemon's `voiceinput.transcriber`. Not thread-safe: the caller runs every
/// call on one serial queue (see Daemon.swift).
public final class QwenTranscriber {
    public struct ModelError: LocalizedError {
        public let errorDescription: String?
        public init(errorDescription: String?) { self.errorDescription = errorDescription }
    }

    public let modelDirectory: URL
    private var model: Qwen3ASRModel?
    /// Seconds the last `load()` took (config, tokenizer, weights, eval).
    public private(set) var loadSeconds: Double = 0

    public init(modelDirectory: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: modelDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw ModelError(errorDescription: "Qwen3 model dir not found: \(modelDirectory.path)")
        }
        self.modelDirectory = modelDirectory
    }

    public var isLoaded: Bool { model != nil }

    /// Loads the model (blocking). The model directory is never written to:
    /// mlx-audio-swift generates the `tokenizer.json` that Qwen3-ASR repos do
    /// not ship next to the weights, so it is pointed at a temporary folder of
    /// symlinks to the model's files instead, and the folder is removed after.
    public func load() throws {
        if model != nil { return }
        Self.useBundledMetallib()
        let start = Date()
        let temporary = FileManager.default.temporaryDirectory
        // A worker killed or crashed while loading leaves its folder behind.
        ShadowFolders.removeStale(in: temporary)
        let shadow = temporary.appendingPathComponent(ShadowFolders.name(), isDirectory: true)
        try FileManager.default.createDirectory(at: shadow, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: shadow) }
        let files = try FileManager.default.contentsOfDirectory(
            at: modelDirectory, includingPropertiesForKeys: [.isRegularFileKey])
        for file in files where !file.lastPathComponent.hasPrefix(".") {
            // Regular files, or symlinks to them (a model folder of links).
            guard (try? file.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            else { continue }
            try FileManager.default.createSymbolicLink(
                at: shadow.appendingPathComponent(file.lastPathComponent), withDestinationURL: file)
        }
        // The loader prints a progress line to stdout. Callers that use
        // stdout for their own output claim it first (OutputChannel), so
        // that line goes to stderr.
        Self.mlxUsed.set()
        // withError: an MLX error becomes a Swift error instead of MLX's
        // default handler, which ends the process (this is the app's process).
        let loaded = try Self.blocking { try await withError { try await Qwen3ASRModel.fromModelDirectory(shadow) } }
        model = loaded
        loadSeconds = Date().timeIntervalSince(start)
    }

    /// Transcribes 16 kHz mono samples. `language` is a code the app sends
    /// ("zh", "en", "sv") or a Qwen3-ASR language name; nil or empty lets the
    /// model detect it. `context` is the vocabulary hint (Python's
    /// `system_prompt`). Greedy decoding (temperature 0), as before.
    public func transcribe(samples: [Float], language: String?, context: String?) throws -> String {
        if samples.isEmpty { return "" }
        try load()
        guard let model else { return "" }
        let output = try withError {
            model.generate(
                audio: MLXArray(samples),
                temperature: 0.0,
                context: context ?? "",
                language: QwenLanguage.name(for: language, supported: model.supportedLanguageNames))
        }
        Memory.clearCache()
        return output.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static var peakMemoryBytes: Int { mlxUsed.isSet ? Memory.peakMemory : 0 }

    /// Set once this process has started using MLX (a model load). MLX
    /// creates its Metal device on first use and needs the metallib path by
    /// then; nothing here touches MLX before that.
    private static let mlxUsed = OnceFlag()

    /// In an app, MLX's kernels are Contents/Resources/mlx.metallib (a
    /// non-code file cannot sit next to the signed executable). MLX itself
    /// looks next to the executable first, where vi-transcribe has it, so
    /// this only sets the path when the app bundle has the file. Must run
    /// before MLX first uses the GPU: the transcription worker calls it
    /// first thing, and load() calls it again (a no-op once set).
    /// Only sets MLX's path string; it does not create the Metal device.
    public static func useBundledMetallib(bundle: Bundle = .main) {
        guard !metallibChosen.isSet else { return }
        metallibChosen.set()
        guard let url = bundle.resourceURL?.appendingPathComponent("mlx.metallib"),
              FileManager.default.fileExists(atPath: url.path) else { return }
        GPU.metallib = url
    }

    private static let metallibChosen = OnceFlag()

    /// Returns MLX's buffer cache to the system, e.g. after a model is
    /// dropped. Does nothing in a process that never used MLX: the first MLX
    /// call creates the Metal device, which must not happen just to clear
    /// an empty cache (and fails without the metallib path).
    public static func releaseCachedMemory() {
        guard mlxUsed.isSet else { return }
        Memory.clearCache()
    }

    /// Runs async work to completion on the calling (non-main, non-pool)
    /// thread. Only used for model loading, whose loader API is async.
    private static func blocking<T>(_ work: @escaping () async throws -> T) throws -> T {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<T, Error>!
        Task.detached {
            do { result = .success(try await work()) } catch { result = .failure(error) }
            semaphore.signal()
        }
        semaphore.wait()
        return try result.get()
    }
}

extension Qwen3ASRModel {
    var supportedLanguageNames: [String] { config.supportLanguages }
}

/// A flag set once on one thread and read on others.
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

/// Keeps a process's stdout for its own machine-readable output. claim()
/// duplicates the real stdout to a private descriptor and points file
/// descriptor 1 at stderr, once, before any other thread runs, so a library
/// that prints (the model loader does) can never interleave with that output.
/// Write the output with `write`.
public enum OutputChannel {
    private static var handle: FileHandle?

    /// Call first thing in main, single-threaded. Returns the channel.
    @discardableResult public static func claim() -> FileHandle {
        if let handle { return handle }
        fflush(stdout)
        let fd = dup(STDOUT_FILENO)
        precondition(fd >= 0, "dup(stdout) failed")
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        let claimed = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        handle = claimed
        return claimed
    }

    /// One line (a newline is added). False if the reader is gone.
    @discardableResult public static func write(_ line: String) -> Bool {
        let channel = claim()
        do {
            try channel.write(contentsOf: Data((line + "\n").utf8))
            return true
        } catch {
            return false
        }
    }
}
