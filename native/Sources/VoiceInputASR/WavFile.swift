import Foundation

/// Reads the PCM WAVs Recorder.swift writes (16 kHz mono 16-bit) into Float
/// samples, the same way the Python daemon's `_load_audio` did: 16- or 32-bit
/// integer PCM scaled to [-1, 1), several channels averaged to mono. The
/// sample rate is not resampled; the recorder always writes 16 kHz.
public enum WavFile {
    public struct FormatError: LocalizedError {
        public let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    public static func load(_ url: URL) throws -> [Float] {
        try decode(Data(contentsOf: url))
    }

    public static func decode(_ data: Data) throws -> [Float] {
        let bytes = [UInt8](data)
        func u16(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        func tag(_ i: Int) -> String { String(decoding: bytes[i..<i + 4], as: UTF8.self) }
        guard bytes.count >= 12, tag(0) == "RIFF", tag(8) == "WAVE" else {
            throw FormatError("file does not start with RIFF id")
        }
        var channels = 0, width = 0, format = 0
        var offset = 12
        var payload: Range<Int>?
        while offset + 8 <= bytes.count {
            let id = tag(offset)
            let size = u32(offset + 4)
            let start = offset + 8
            let end = min(start + size, bytes.count)
            if id == "fmt " && size >= 16 && end - start >= 16 {
                format = u16(start)
                channels = u16(start + 2)
                width = u16(start + 14) / 8
                if format == 0xFFFE && end - start >= 26 { format = u16(start + 24) }
            } else if id == "data" {
                payload = start..<end
                break
            }
            offset = start + size + (size & 1)
        }
        guard format != 0 else { throw FormatError("fmt chunk missing") }
        guard format == 1 else { throw FormatError("unknown format: \(format)") }
        guard let payload else { throw FormatError("data chunk missing") }
        guard width == 2 || width == 4 else { throw FormatError("Unsupported PCM sample width: \(width)") }
        guard channels >= 1 else { throw FormatError("bad # of channels") }
        let frameBytes = width * channels
        let frames = payload.count / frameBytes
        var samples = [Float](repeating: 0, count: frames)
        bytes.withUnsafeBufferPointer { buffer in
            let base = buffer.baseAddress! + payload.lowerBound
            for frame in 0..<frames {
                var sum: Float = 0
                for channel in 0..<channels {
                    let p = base + frame * frameBytes + channel * width
                    if width == 2 {
                        let v = Int16(bitPattern: UInt16(p[0]) | UInt16(p[1]) << 8)
                        sum += Float(v) / 32768.0
                    } else {
                        let raw = UInt32(p[0]) | UInt32(p[1]) << 8 | UInt32(p[2]) << 16 | UInt32(p[3]) << 24
                        sum += Float(Int32(bitPattern: raw)) / 2147483648.0
                    }
                }
                samples[frame] = channels == 1 ? sum : sum / Float(channels)
            }
        }
        return samples
    }
}
