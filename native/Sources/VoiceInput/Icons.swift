import AppKit

/// Menu-bar SF Symbol template images (auto-invert for light/dark), matching the
/// original app: mic / waveform / hourglass.
enum Icons {
    private static let symbols: [String: String] = [
        "idle": "mic",
        "recording": "waveform",
        "locked": "waveform.circle.fill",
        "working": "hourglass",
        "error": "exclamationmark.triangle",
    ]
    private static var cache: [String: NSImage] = [:]

    static func image(_ state: String) -> NSImage? {
        let name = symbols[state] ?? "mic"
        if let cached = cache[name] { return cached }
        let description = state == "locked" ? "recording locked" : nil
        let image = NSImage(systemSymbolName: name, accessibilityDescription: description)
        if image == nil, state == "locked" {
            // Symbol unavailable on this macOS — fall back to the plain recording glyph.
            return Icons.image("recording")
        }
        image?.isTemplate = true
        cache[name] = image
        return image
    }
}
