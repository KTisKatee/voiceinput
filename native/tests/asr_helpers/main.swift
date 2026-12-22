// Checks for the Foundation-only parts of Sources/VoiceInputASR (WavFile.swift,
// QwenLanguage.swift, ShadowFolders.swift). tests/test_swift_asr.py compiles this file together with
// them (no MLX needed) and runs the result. Exits 1 if any check fails.
import Foundation

var failures = 0
var checks = 0
func check(_ condition: Bool, _ label: String, line: Int = #line) {
    checks += 1
    if !condition {
        failures += 1
        print("FAIL line \(line): \(label)")
    }
}

func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16((v >> 16) & 0xFFFF) }
func chunk(_ id: String, _ body: [UInt8]) -> [UInt8] {
    Array(id.utf8) + le32(body.count) + body + (body.count % 2 == 1 ? [0] : [])
}
func wav(format: Int = 1, channels: Int = 1, width: Int = 2, extensible: Int? = nil,
         extra: [UInt8]? = nil, payload: [UInt8]) -> Data {
    var fmt = le16(extensible == nil ? format : 0xFFFE) + le16(channels) + le32(16000)
        + le32(16000 * channels * width) + le16(channels * width) + le16(width * 8)
    if let sub = extensible { fmt += le16(22) + le16(width * 8) + le32(0) + le16(sub) + [UInt8](repeating: 0, count: 14) }
    var body = Array("WAVE".utf8) + chunk("fmt ", fmt)
    if let extra { body += chunk("LIST", extra) }
    body += chunk("data", payload)
    return Data(Array("RIFF".utf8) + le32(body.count) + body)
}
func int16s(_ values: [Int16]) -> [UInt8] { values.flatMap { le16(Int(UInt16(bitPattern: $0))) } }
func int32s(_ values: [Int32]) -> [UInt8] { values.flatMap { le32(Int(UInt32(bitPattern: $0))) } }
func close(_ a: [Float], _ b: [Float]) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 1e-6 }
}
func error(_ data: Data) -> String? {
    do { _ = try WavFile.decode(data); return nil } catch { return error.localizedDescription }
}

// Same scaling as the Python daemon's _load_audio (tests/test_daemon.py).
check(close(try WavFile.decode(wav(payload: int16s([0, 16384, -32768]))), [0, 0.5, -1]), "int16 mono")
check(close(try WavFile.decode(wav(channels: 2, payload: int16s([16384, 0, -32768, 0]))), [0.25, -0.5]),
      "int16 stereo is averaged")
check(close(try WavFile.decode(wav(width: 4, payload: int32s([0, 1073741824, -2147483648]))), [0, 0.5, -1]),
      "int32 mono")
check(close(try WavFile.decode(wav(extensible: 1, payload: int16s([16384]))), [0.5]), "extensible PCM")
check(close(try WavFile.decode(wav(extra: [1, 2, 3], payload: int16s([-16384]))), [-0.5]),
      "odd-sized chunk before data is skipped")
check((try WavFile.decode(wav(payload: []))).isEmpty, "empty data")
check(error(wav(format: 3, width: 4, payload: int32s([0]))) == "unknown format: 3", "float WAV rejected")
check(error(wav(width: 1, payload: [0, 1])) == "Unsupported PCM sample width: 1", "8-bit rejected")
check(error(Data("not a wav file".utf8)) != nil, "not RIFF")
check(error(Data(Array("RIFF".utf8) + le32(4) + Array("WAVE".utf8))) == "fmt chunk missing", "no fmt")

// Language codes the app sends become the names in Qwen3-ASR's prompt.
let supported = ["Chinese", "English", "Cantonese", "Swedish"]
check(QwenLanguage.name(for: "zh", supported: supported) == "Chinese", "zh")
check(QwenLanguage.name(for: "en", supported: supported) == "English", "en")
check(QwenLanguage.name(for: "sv", supported: supported) == "Swedish", "sv")
check(QwenLanguage.name(for: "SWEDISH", supported: supported) == "Swedish", "name, any case")
check(QwenLanguage.name(for: "zh-CN", supported: supported) == "Chinese", "region subtag")
check(QwenLanguage.name(for: "zh_yue", supported: supported) == "Cantonese", "zh-yue")
check(QwenLanguage.name(for: nil, supported: supported) == nil, "nil: detect")
check(QwenLanguage.name(for: " ", supported: supported) == nil, "blank: detect")
check(QwenLanguage.name(for: "Klingon", supported: supported) == "Klingon", "unknown passes through")

// Load folders: only exactly generated names, real folders holding no
// folder, whose owner is gone (or, unnamed, older than an hour) are removed.
do {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("asr-helpers-\(getpid())-\(UUID().uuidString)")
    try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let uuid = UUID()
    check(ShadowFolders.name(pid: 42, uuid: uuid) == "voiceinput-model-42-\(uuid.uuidString)", "generated name")
    check(ShadowFolders.owner(ofName: "voiceinput-model-42-\(uuid.uuidString)") == .process(42), "pid parses")
    check(ShadowFolders.owner(ofName: "voiceinput-model-\(uuid.uuidString)") == .unknown, "older unnamed folder")
    for name in ["voiceinput-model-42-\(uuid.uuidString.lowercased())", "voiceinput-model-42-notauuid",
                 "voiceinput-model-42-\(uuid.uuidString)-x", "voiceinput-model-042-\(uuid.uuidString)",
                 "voiceinput-model-0-\(uuid.uuidString)", "voiceinput-model-42", "voiceinput-model-",
                 "voiceinput-model-x-\(uuid.uuidString)", "other-42-\(uuid.uuidString)"] {
        check(ShadowFolders.owner(ofName: name) == nil, "not generated: \(name)")
    }
    func folder(_ name: String, links: Bool = true) -> URL {
        let url = root.appendingPathComponent(name)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        if links { try? fm.createSymbolicLink(at: url.appendingPathComponent("config.json"),
                                              withDestinationURL: URL(fileURLWithPath: "/nonexistent")) }
        return url
    }
    let dead = folder(ShadowFolders.name(pid: 111))
    let alive = folder(ShadowFolders.name(pid: 222))
    let mine = folder(ShadowFolders.name())
    let near = folder("voiceinput-model-111-\(UUID().uuidString)-extra")
    let nested = folder(ShadowFolders.name(pid: 111))
    try? fm.createDirectory(at: nested.appendingPathComponent("sub"), withIntermediateDirectories: true)
    let file = root.appendingPathComponent(ShadowFolders.name(pid: 111))
    fm.createFile(atPath: file.path, contents: Data([1]))
    let oldUnnamed = folder("voiceinput-model-\(UUID().uuidString)")
    let newUnnamed = folder("voiceinput-model-\(UUID().uuidString)")
    let now = Date()
    try? fm.setAttributes([.modificationDate: now.addingTimeInterval(-7200)], ofItemAtPath: oldUnnamed.path)
    let stale = Set(ShadowFolders.stale(in: root, now: now, isAlive: { $0 == 222 }).map(\.lastPathComponent))
    check(stale == [dead.lastPathComponent, oldUnnamed.lastPathComponent], "only dead and old unnamed (\(stale))")
    _ = (alive, mine, near, file, newUnnamed)
}

print("\(checks - failures)/\(checks) checks passed")
exit(failures == 0 ? 0 : 1)
