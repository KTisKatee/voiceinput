import CryptoKit
import Foundation

struct ModelManifest: Codable {
    struct FileEntry: Codable {
        let name: String
        let size: Int64
        let sha256: String
    }
    let model: String
    let files: [FileEntry]
    let sources: [String]

    func isValid(for name: String) -> Bool {
        model == name && !files.isEmpty && !sources.isEmpty &&
        Set(files.map(\.name)).count == files.count &&
        files.allSatisfy { file in
            !file.name.isEmpty && !file.name.hasPrefix(".") &&
            !file.name.contains("/") && !file.name.contains("\\") &&
            !file.name.lowercased().hasSuffix(".md") &&
            file.size > 0 && file.sha256.count == 64 &&
            file.sha256.allSatisfy { $0.isHexDigit }
        } && sources.allSatisfy { URL(string: $0)?.scheme == "https" }
    }

    func hasSameFiles(as other: ModelManifest) -> Bool {
        guard model == other.model, files.count == other.files.count else { return false }
        let byName = Dictionary(uniqueKeysWithValues: other.files.map { ($0.name, $0) })
        return files.allSatisfy { file in
            guard let expected = byName[file.name] else { return false }
            return file.size == expected.size &&
                file.sha256.lowercased() == expected.sha256.lowercased()
        }
    }
}

/// The two speech models the app can switch between. Each has its own
/// manifest in Contents/Resources/model-manifests/<name>.json.
enum ModelChoice {
    static let all = ["Qwen3-ASR-0.6B-MLX-8bit", "Qwen3-ASR-1.7B-MLX-8bit"]
    static let fallback = "Qwen3-ASR-1.7B-MLX-8bit"
    /// The model in use; one still downloading is under pendingKey.
    static let defaultsKey = "VISelectedModel"
    static let pendingKey = "VIPendingModel"
}

enum ModelLocator {
    static func manifestURL(resources: URL, name: String) -> URL {
        resources.appendingPathComponent("model-manifests/\(name).json")
    }

    static func bundledManifest(resources: URL, name: String) throws -> ModelManifest {
        let data = try Data(contentsOf: manifestURL(resources: resources, name: name))
        let manifest = try JSONDecoder().decode(ModelManifest.self, from: data)
        guard manifest.isValid(for: name) else { throw DownloadError.invalidManifest }
        return manifest
    }

    static func supportModels() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/VoiceInput/models", isDirectory: true)
    }

    static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func isComplete(_ directory: URL, manifest: ModelManifest) -> Bool {
        let fm = FileManager.default
        guard (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return false }
        for file in manifest.files {
            let url = directory.appendingPathComponent(file.name)
            guard let size = (try? fm.attributesOfItem(atPath: url.path)[.size]) as? NSNumber,
                  size.int64Value == file.size else { return false }
        }
        return true
    }

    /// Files of `directory` whose size or sha256 differs from the manifest
    /// (missing ones included). Reads every byte: only after a model failed
    /// to load, where isComplete's size check said it was fine.
    static func damagedFiles(_ directory: URL, manifest: ModelManifest) -> [String] {
        manifest.files.filter { file in
            let url = directory.appendingPathComponent(file.name)
            guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber,
                  size.int64Value == file.size else { return true }
            return (try? sha256(url))?.lowercased() != file.sha256.lowercased()
        }.map(\.name)
    }

    /// `existing`, unless it is a downloaded model known to be damaged
    /// (DamagedModels): its sizes are right, so it looks complete.
    static func loadable(resources: URL, manifest: ModelManifest, damaged: Bool,
                         support: URL = supportModels()) -> URL? {
        guard let found = existing(resources: resources, manifest: manifest, support: support) else { return nil }
        return damaged && !found.path.hasPrefix(resources.path + "/") ? nil : found
    }

    static func existing(resources: URL, manifest: ModelManifest, support: URL = supportModels()) -> URL? {
        let bundled = resources.appendingPathComponent("models/\(manifest.model)", isDirectory: true)
        if isComplete(bundled, manifest: manifest) { return bundled }
        let support = support.appendingPathComponent(manifest.model, isDirectory: true)
        let storedURL = support.appendingPathComponent(".voiceinput-manifest.json")
        let stored = (try? Data(contentsOf: storedURL)).flatMap {
            try? JSONDecoder().decode(ModelManifest.self, from: $0)
        }
        guard let stored, stored.isValid(for: manifest.model),
              stored.hasSameFiles(as: manifest) else { return nil }
        return isComplete(support, manifest: manifest) ? support : nil
    }
}

/// Downloaded models that did not load and whose files do not match the
/// manifest. Kept in UserDefaults: a quit before the repair is done must not
/// make the next launch load them again. The next download of such a model
/// is a repair (ModelDownloader.download(repair:)).
struct DamagedModels {
    static let key = "VIDamagedModels"
    var defaults = UserDefaults.standard

    func contains(_ name: String) -> Bool { (defaults.stringArray(forKey: Self.key) ?? []).contains(name) }

    func insert(_ name: String) {
        guard !contains(name) else { return }
        defaults.set((defaults.stringArray(forKey: Self.key) ?? []) + [name], forKey: Self.key)
    }

    /// A download of `name` ended: only a complete, verified one clears it.
    func downloadEnded(_ name: String, _ ended: ModelHandover.Ended) {
        guard ended == .downloaded, contains(name) else { return }
        let rest = (defaults.stringArray(forKey: Self.key) ?? []).filter { $0 != name }
        if rest.isEmpty { defaults.removeObject(forKey: Self.key) } else { defaults.set(rest, forKey: Self.key) }
    }
}

extension ModelHandover.Ended {
    /// What a download's result means. The result was queued by the download
    /// thread; a cancel the main thread handled before it wins over it,
    /// success or failure.
    init(_ result: Result<URL, Error>, cancelled: Bool) {
        if cancelled { self = .cancelled; return }
        switch result {
        case .success: self = .downloaded
        case .failure(DownloadError.cancelled): self = .cancelled
        case .failure(let error): self = isDiskSpaceFailure(error) ? .diskFull : .failed
        }
    }
}

enum DownloadError: LocalizedError {
    case invalidManifest
    case cancelled
    case insufficientSpace(Int64)
    case allSourcesFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidManifest: return L10n.text(.invalidManifest)
        case .cancelled: return "cancelled"
        case .insufficientSpace(let bytes):
            return bytes > 0 ? L10n.format(.diskSpace, Double(bytes) / 1_000_000_000) : L10n.text(.diskFull)
        case .allSourcesFailed(let file): return L10n.format(.allSourcesFailed, file)
        }
    }
}

func isDiskSpaceFailure(_ error: Error) -> Bool {
    if case DownloadError.insufficientSpace = error { return true }
    let value = error as NSError
    if value.domain == NSCocoaErrorDomain && value.code == CocoaError.fileWriteOutOfSpace.rawValue {
        return true
    }
    if value.domain == NSPOSIXErrorDomain && value.code == 28 { return true }
    if let underlying = value.userInfo[NSUnderlyingErrorKey] as? Error {
        return isDiskSpaceFailure(underlying)
    }
    return false
}

/// A single URLSession transfer writes response bytes directly to the .part file.
private enum TransferFailure: Error { case contentMismatch, rangeUnsupported, cancelled }

private final class FileTransfer: NSObject, URLSessionDataDelegate {
    let target: URL
    let offset: Int64
    let expectedSize: Int64
    let progress: (Int64) -> Void
    let isCancelled: () -> Bool
    let done = DispatchSemaphore(value: 0)
    var error: Error?
    private var handle: FileHandle?
    private var received: Int64 = 0
    private var lastProgress = Date.distantPast

    init(target: URL, offset: Int64, expectedSize: Int64,
         isCancelled: @escaping () -> Bool, progress: @escaping (Int64) -> Void) {
        self.target = target
        self.offset = offset
        self.expectedSize = expectedSize
        self.isCancelled = isCancelled
        self.progress = progress
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            error = URLError(.badServerResponse)
            completionHandler(.cancel)
            return
        }
        let range = http.value(forHTTPHeaderField: "Content-Range") ?? ""
        let validRange = offset > 0 && http.statusCode == 206 && range.hasPrefix("bytes \(offset)-")
        if offset > 0 && http.statusCode == 200 {
            error = TransferFailure.rangeUnsupported
            completionHandler(.cancel)
            return
        }
        guard (offset == 0 && http.statusCode == 200) || validRange else {
            error = URLError(.badServerResponse)
            completionHandler(.cancel)
            return
        }
        if http.statusCode == 200,
           let length = http.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init),
           length != expectedSize {
            error = TransferFailure.contentMismatch
            completionHandler(.cancel)
            return
        }
        if http.statusCode == 206,
           let total = range.split(separator: "/").last.flatMap({ Int64($0) }),
           total != expectedSize {
            error = TransferFailure.contentMismatch
            completionHandler(.cancel)
            return
        }
        do {
            if !FileManager.default.fileExists(atPath: target.path) {
                FileManager.default.createFile(atPath: target.path, contents: nil)
            }
            handle = try FileHandle(forWritingTo: target)
            try handle?.seekToEnd()
            completionHandler(.allow)
        } catch {
            self.error = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if isCancelled() {
            // Keep the .part file: the next download of this model resumes it.
            error = TransferFailure.cancelled
            dataTask.cancel()
            return
        }
        do {
            try handle?.write(contentsOf: data)
            received += Int64(data.count)
            if Date().timeIntervalSince(lastProgress) >= 0.25 {
                lastProgress = Date()
                progress(offset + received)
            }
        } catch {
            self.error = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close()
        if self.error == nil { self.error = error }
        done.signal()
    }
}

final class ModelDownloader {
    private let resources: URL
    private let modelName: String
    private var badSources = Set<String>()
    private let cancelLock = NSLock()
    private var cancelRequested = false
    private var currentTask: URLSessionTask?

    init(resources: URL, modelName: String) {
        self.resources = resources
        self.modelName = modelName
    }

    /// Ask a running download to stop at the next chunk. Partial files stay
    /// on disk and are resumed by the next download of the same model.
    func cancel() {
        cancelLock.lock()
        cancelRequested = true
        let task = currentTask
        cancelLock.unlock()
        task?.cancel()  // do not wait for a stalled request to time out
    }

    private func setCurrentTask(_ task: URLSessionTask?) {
        cancelLock.lock(); currentTask = task; cancelLock.unlock()
    }

    /// Call on the main queue before starting a new download.
    func resetCancel() {
        cancelLock.lock(); cancelRequested = false; cancelLock.unlock()
    }

    var isCancelled: Bool {
        cancelLock.lock(); defer { cancelLock.unlock() }
        return cancelRequested
    }

    private func checkCancelled() throws {
        if isCancelled { throw DownloadError.cancelled }
    }

    private func manifest() throws -> ModelManifest {
        if let text = Bundle.main.object(forInfoDictionaryKey: "VIManifestURL") as? String,
           let url = URL(string: text), url.scheme == "https" {
            let gate = DispatchSemaphore(value: 0)
            var remote: Data?
            let task = URLSession.shared.dataTask(with: url) { data, _, _ in
                remote = data
                gate.signal()
            }
            task.resume()
            if gate.wait(timeout: .now() + 20) == .timedOut { task.cancel() }
            if let remote, let decoded = try? JSONDecoder().decode(ModelManifest.self, from: remote),
               decoded.isValid(for: modelName) { return decoded }
        }
        return try ModelLocator.bundledManifest(resources: resources, name: modelName)
    }

    /// repair: the model on disk failed to load although every file has its
    /// size; check the hashes and fetch the files that differ instead of
    /// taking it as it is. Files with the right hash are kept (hard links).
    func download(repair: Bool = false, progress: @escaping (Int64, Int64) -> Void) throws -> URL {
        try checkCancelled()
        let manifest = try manifest()
        try checkCancelled()
        if !repair, let current = ModelLocator.existing(resources: resources, manifest: manifest) { return current }
        let parent = ModelLocator.supportModels()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let partial = parent.appendingPathComponent("\(modelName).partial", isDirectory: true)
        let final = parent.appendingPathComponent(modelName, isDirectory: true)
        ModelInstall.recoverAside(final)
        let total = manifest.files.reduce(Int64(0)) { $0 + $1.size }
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
        var reused = Set<String>()
        // Both directories share a filesystem. Hard links keep the old final
        // usable until the replacement is complete, without duplicating GBs.
        for file in manifest.files {
            let old = final.appendingPathComponent(file.name)
            let completed = partial.appendingPathComponent(file.name)
            guard (try? FileManager.default.attributesOfItem(atPath: old.path)[.size] as? NSNumber)?.int64Value == file.size,
                  (try? ModelLocator.sha256(old))?.lowercased() == file.sha256.lowercased() else { continue }
            if FileManager.default.fileExists(atPath: completed.path) {
                try FileManager.default.removeItem(at: completed)
            }
            try FileManager.default.linkItem(at: old, to: completed)
            let part = partial.appendingPathComponent(file.name + ".part")
            if FileManager.default.fileExists(atPath: part.path) { try FileManager.default.removeItem(at: part) }
            reused.insert(file.name)
        }
        let existing = manifest.files.reduce(Int64(0)) { sum, file in
            let part = partial.appendingPathComponent(file.name + ".part")
            let completed = partial.appendingPathComponent(file.name)
            if (try? FileManager.default.attributesOfItem(atPath: completed.path)[.size] as? NSNumber)?.int64Value == file.size {
                return sum + file.size
            }
            let partSize = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.int64Value ?? 0
            return sum + min(partSize, file.size)
        }
        let needed = max(Int64(0), total - existing) + 100_000_000
        let free = (try FileManager.default.attributesOfFileSystem(forPath: parent.path)[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        guard free >= needed else { throw DownloadError.insufficientSpace(needed - free) }
        var completedBytes: Int64 = 0
        for file in manifest.files {
            try checkCancelled()
            let completed = partial.appendingPathComponent(file.name)
            let part = partial.appendingPathComponent(file.name + ".part")
            if (try? FileManager.default.attributesOfItem(atPath: completed.path)[.size] as? NSNumber)?.int64Value == file.size,
               (reused.contains(file.name) || (try? ModelLocator.sha256(completed))?.lowercased() == file.sha256.lowercased()) {
                completedBytes += file.size
                progress(completedBytes, total)
                continue
            }
            if FileManager.default.fileExists(atPath: completed.path) {
                try FileManager.default.removeItem(at: completed)
            }
            if FileManager.default.fileExists(atPath: part.path),
               (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.int64Value == file.size {
                if (try? ModelLocator.sha256(part))?.lowercased() == file.sha256.lowercased() {
                    try FileManager.default.moveItem(at: part, to: completed)
                    completedBytes += file.size
                    progress(completedBytes, total)
                    continue
                }
                try FileManager.default.removeItem(at: part)
            }
            var success = false
            for source in manifest.sources {
                if badSources.contains(source) { continue }
                guard let url = URL(string: source + file.name) else { continue }
                var retriedWithoutPart = false
                while true {
                    try checkCancelled()
                    let offset = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.int64Value ?? 0
                    if offset > file.size { try FileManager.default.removeItem(at: part) }
                    let start = offset > file.size ? 0 : offset
                    var request = URLRequest(url: url)
                    if start > 0 { request.setValue("bytes=\(start)-", forHTTPHeaderField: "Range") }
                    let transfer = FileTransfer(target: part, offset: start, expectedSize: file.size,
                                                isCancelled: { [weak self] in self?.isCancelled ?? true }) { count in
                        progress(completedBytes + count, total)
                    }
                    let configuration = URLSessionConfiguration.default
                    configuration.timeoutIntervalForRequest = 60
                    configuration.timeoutIntervalForResource = 24 * 60 * 60
                    let session = URLSession(configuration: configuration, delegate: transfer, delegateQueue: nil)
                    let task = session.dataTask(with: request)
                    setCurrentTask(task)
                    task.resume()
                    if isCancelled { task.cancel() }
                    transfer.done.wait()
                    setCurrentTask(nil)
                    session.invalidateAndCancel()
                    if let error = transfer.error {
                        if case TransferFailure.cancelled = error { throw DownloadError.cancelled }
                        try checkCancelled()
                        if isDiskSpaceFailure(error) { throw DownloadError.insufficientSpace(0) }
                        if case TransferFailure.contentMismatch = error {
                            badSources.insert(source)
                            if FileManager.default.fileExists(atPath: part.path) { try FileManager.default.removeItem(at: part) }
                        } else if case TransferFailure.rangeUnsupported = error,
                                  start > 0, !retriedWithoutPart {
                            try FileManager.default.removeItem(at: part)
                            retriedWithoutPart = true
                            continue
                        }
                        break
                    }
                    let size = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.int64Value
                    if size == file.size && (try? ModelLocator.sha256(part))?.lowercased() == file.sha256.lowercased() {
                        try FileManager.default.moveItem(at: part, to: completed)
                        success = true
                        break
                    }
                    if FileManager.default.fileExists(atPath: part.path) { try FileManager.default.removeItem(at: part) }
                    // A resumed prefix may belong to another source or be
                    // corrupt. Judge this source only after a fresh download.
                    if start > 0 && !retriedWithoutPart {
                        retriedWithoutPart = true
                        continue
                    }
                    badSources.insert(source)
                    break
                }
                if success { break }
            }
            guard success else { throw DownloadError.allSourcesFailed(file.name) }
            completedBytes += file.size
            progress(completedBytes, total)
        }
        // Each completed file was hashed above; do not hash the whole model again.
        guard ModelLocator.isComplete(partial, manifest: manifest) else { throw DownloadError.invalidManifest }
        // A cancel during the last file's hash: leave the files in .partial
        // (the next download reuses them) instead of installing the model.
        try checkCancelled()
        let manifestData = try JSONEncoder().encode(manifest)
        try manifestData.write(to: partial.appendingPathComponent(".voiceinput-manifest.json"), options: .atomic)
        try checkCancelled()
        try ModelInstall.install(partial, as: final)
        return final
    }
}

/// Putting a finished download in place of the model folder without a
/// moment where neither is there: the old folder is renamed aside, the new
/// one moved in, and only then the old one removed. If moving the new one in
/// fails, the old one is put back. An aside folder left by a process that
/// died in between is put back (no model folder) or removed (the new one is
/// there) by the next install or download (recoverAside).
enum ModelInstall {
    /// `.<model>.old-<UUID>` next to the model folder.
    static func isAside(_ name: String, of model: String) -> Bool {
        let prefix = ".\(model).old-"
        guard name.hasPrefix(prefix) else { return false }
        let rest = String(name.dropFirst(prefix.count))
        return UUID(uuidString: rest)?.uuidString == rest
    }

    static func asides(of final: URL) -> [URL] {
        let parent = final.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        return names.filter { isAside($0, of: final.lastPathComponent) }.sorted()
            .map { parent.appendingPathComponent($0, isDirectory: true) }
    }

    /// With no model folder, put an aside one back; with one, remove the
    /// asides (they are older models already replaced).
    static func recoverAside(_ final: URL, move: (URL, URL) throws -> Void = defaultMove) {
        let fm = FileManager.default
        for aside in asides(of: final) {
            if !fm.fileExists(atPath: final.path) {
                do {
                    try move(aside, final)
                    NSLog("VoiceInput: model folder put back from %@", aside.lastPathComponent)
                    continue
                } catch {
                    NSLog("VoiceInput: cannot put back %@: %@", aside.path, error.localizedDescription)
                    return
                }
            }
            try? fm.removeItem(at: aside)
        }
    }

    static func defaultMove(_ from: URL, _ to: URL) throws {
        try FileManager.default.moveItem(at: from, to: to)
    }

    /// Replace `final` by `partial` (see above). `move` is for tests.
    static func install(_ partial: URL, as final: URL, move: (URL, URL) throws -> Void = defaultMove) throws {
        let fm = FileManager.default
        recoverAside(final, move: move)
        var aside: URL?
        if fm.fileExists(atPath: final.path) {
            let target = final.deletingLastPathComponent()
                .appendingPathComponent(".\(final.lastPathComponent).old-\(UUID().uuidString)", isDirectory: true)
            try move(final, target)
            aside = target
        }
        do {
            try move(partial, final)
        } catch {
            if let aside {
                do { try move(aside, final) } catch {
                    NSLog("VoiceInput: cannot put the old model back from %@: %@", aside.path, error.localizedDescription)
                }
            }
            throw error
        }
        if let aside { try? fm.removeItem(at: aside) }
    }
}
