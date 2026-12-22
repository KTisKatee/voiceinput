import Foundation
import VoiceInputASR

// vi-transcribe --model DIR [--cases cases.json --wav-dir DIR] | [--language L] [--prompt P] WAV...
// Prints one JSON object: load time, per-case text and times, peak memory.
// stdout carries only that object; anything a library prints goes to stderr.
OutputChannel.claim()
QwenTranscriber.useBundledMetallib()
var args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let value = args[i + 1]; args.removeSubrange(i...i + 1); return value
}
guard let modelPath = option("--model") else {
    FileHandle.standardError.write(Data("usage: vi-transcribe --model DIR [--language L] [--prompt P] [--repeat N] WAV... | --cases FILE --wav-dir DIR\n".utf8))
    exit(2)
}
let casesPath = option("--cases"), wavDir = option("--wav-dir")
let language = option("--language"), prompt = option("--prompt")
let repeats = Int(option("--repeat") ?? "1") ?? 1
struct Case { var wav: String; var language: String?; var prompt: String?; var repeats: Int }
var cases: [Case] = args.map { Case(wav: $0, language: language, prompt: prompt, repeats: repeats) }
if let casesPath {
    let list = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: casesPath))) as! [[String: Any]]
    cases = list.map { Case(wav: URL(fileURLWithPath: wavDir ?? ".").appendingPathComponent($0["wav"] as! String).path,
                            language: $0["language"] as? String, prompt: $0["prompt"] as? String,
                            repeats: $0["repeat"] as? Int ?? 1) }
}
do {
    let transcriber = try QwenTranscriber(modelDirectory: URL(fileURLWithPath: modelPath))
    try transcriber.load()
    var results: [[String: Any]] = []
    for c in cases {
        let samples = try WavFile.load(URL(fileURLWithPath: c.wav))
        var text = "", times: [Double] = []
        for _ in 0..<max(1, c.repeats) {
            let t = Date()
            text = try transcriber.transcribe(samples: samples, language: c.language, context: c.prompt)
            times.append(Date().timeIntervalSince(t))
        }
        var r: [String: Any] = ["wav": (c.wav as NSString).lastPathComponent, "text": text, "times": times]
        if let l = c.language { r["language"] = l }
        if let p = c.prompt { r["prompt"] = p }
        results.append(r)
    }
    var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
    let out: [String: Any] = ["load_s": transcriber.loadSeconds, "results": results,
                              "peak_mlx_gb": Double(QwenTranscriber.peakMemoryBytes) / 1e9,
                              "maxrss_gb": Double(usage.ru_maxrss) / 1e9]
    let data = try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .withoutEscapingSlashes])
    OutputChannel.write(String(decoding: data, as: UTF8.self))
} catch {
    FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
    exit(1)
}
