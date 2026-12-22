import Foundation

/// Maps the app's language codes to the names Qwen3-ASR's prompt uses, like
/// mlx-audio's Python `normalize_language`: a supported name (any case) is
/// kept, a known ISO 639 code becomes its name, anything else passes through.
public enum QwenLanguage {
    static let codes: [String: String] = [
        "ar": "Arabic", "cs": "Czech", "da": "Danish", "de": "German", "el": "Greek",
        "en": "English", "es": "Spanish", "fa": "Persian", "fi": "Finnish", "fil": "Filipino",
        "fr": "French", "hi": "Hindi", "hu": "Hungarian", "id": "Indonesian", "it": "Italian",
        "ja": "Japanese", "ko": "Korean", "mk": "Macedonian", "ms": "Malay", "nl": "Dutch",
        "pl": "Polish", "pt": "Portuguese", "ro": "Romanian", "ru": "Russian", "sv": "Swedish",
        "th": "Thai", "tl": "Filipino", "tr": "Turkish", "vi": "Vietnamese", "yue": "Cantonese",
        "zh": "Chinese",
    ]

    public static func name(for language: String?, supported: [String]) -> String? {
        guard let raw = language?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let key = raw.lowercased().replacingOccurrences(of: "_", with: "-")
        if let name = supported.first(where: { $0.lowercased() == key }) { return name }
        let subtags = key.split(separator: "-", maxSplits: 2).map(String.init)
        if subtags.count >= 2 && subtags[0] == "zh" && subtags[1] == "yue" { return "Cantonese" }
        return codes[subtags.first ?? key] ?? raw
    }
}
