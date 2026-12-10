import Foundation

/// Last N transcriptions, persisted to the same JSON file the Python build used
/// (`~/Library/Application Support/VoiceInput/history.json`) so the format stays
/// compatible.
enum History {
    static let maxCount = 10

    private static var url: URL {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VoiceInput", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("history.json")
    }

    static func load() -> [String] {
        guard let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return items
    }

    static func add(_ text: String) -> [String] {
        var items = load().filter { $0 != text }
        items.insert(text, at: 0)
        if items.count > maxCount { items = Array(items.prefix(maxCount)) }
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: url) }
        return items
    }
}
