import Foundation

/// The temporary load folders QwenTranscriber.load makes (symlinks to the
/// model's files plus the tokenizer the loader generates), named
/// `voiceinput-model-<pid>-<UUID>`; builds before that used
/// `voiceinput-model-<UUID>`. A worker killed while loading leaves its folder
/// behind, so each load removes the ones whose owner is gone. Only a folder
/// whose whole name is one of these generated names, that is a real folder
/// (not a link) and holds no folder of its own, is ever removed. Foundation
/// only (native/tests/asr_helpers compiles it).
public enum ShadowFolders {
    public static let prefix = "voiceinput-model-"
    /// Unnamed folders of older builds are removed only after this long.
    public static let unnamedAge: TimeInterval = 3600

    public static func name(pid: Int32 = getpid(), uuid: UUID = UUID()) -> String {
        "\(prefix)\(pid)-\(uuid.uuidString)"
    }

    public enum Owner: Equatable {
        case process(Int32)
        /// An older build's folder: no pid.
        case unknown
    }

    /// Who made a folder with this name; nil when the name is not exactly
    /// one this code generates (or generated).
    public static func owner(ofName name: String) -> Owner? {
        guard name.hasPrefix(prefix) else { return nil }
        let rest = String(name.dropFirst(prefix.count))
        if let uuid = UUID(uuidString: rest), uuid.uuidString == rest { return .unknown }
        guard let dash = rest.firstIndex(of: "-") else { return nil }
        let pidText = String(rest[..<dash])
        let uuidText = String(rest[rest.index(after: dash)...])
        guard let pid = Int32(pidText), pid > 0, String(pid) == pidText,
              let uuid = UUID(uuidString: uuidText), uuid.uuidString == uuidText else { return nil }
        return .process(pid)
    }

    /// Folders in `directory` to remove now.
    public static func stale(in directory: URL, now: Date = Date(), isAlive: (Int32) -> Bool) -> [URL] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names.sorted().compactMap { name in
            guard let owner = owner(ofName: name) else { return nil }
            let url = directory.appendingPathComponent(name, isDirectory: true)
            guard let attributes = try? fm.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeDirectory else { return nil }
            switch owner {
            case .process(let pid):
                if pid == getpid() || isAlive(pid) { return nil }
            case .unknown:
                let modified = attributes[.modificationDate] as? Date ?? now
                if now.timeIntervalSince(modified) < unnamedAge { return nil }
            }
            // What load() puts there: links and files only.
            let entries = (try? fm.contentsOfDirectory(atPath: url.path)) ?? []
            let hasFolder = entries.contains { entry in
                (try? fm.attributesOfItem(atPath: url.appendingPathComponent(entry).path))?[.type] as? FileAttributeType
                    == .typeDirectory
            }
            return hasFolder ? nil : url
        }
    }

    public static func processIsAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    public static func removeStale(in directory: URL, now: Date = Date()) {
        for url in stale(in: directory, now: now, isAlive: processIsAlive) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
