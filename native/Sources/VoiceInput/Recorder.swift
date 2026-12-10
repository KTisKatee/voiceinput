import AVFoundation
import CoreAudio

/// Captures the mic via AVAudioEngine, downsamples to 16 kHz mono, and writes a
/// 16-bit PCM WAV. The engine owns the mic, so the TCC "Microphone" grant lands
/// on this app, not on Python.
final class Recorder {
    private var engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "voiceinput.recorder")
    private var samples: [Float] = []
    private var converter: AVAudioConverter?
    private let recordFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!

    /// Input device to capture from. `nil` means the built-in MacBook mic (the
    /// default, re-applied on every launch). Set from the menu to override for the
    /// session.
    var selectedDeviceID: AudioDeviceID?

    // MARK: - Locked-mode segmentation (long dictation)

    /// VAD frame = 0.1s at 16 kHz.
    private static let frameSamples = 1600
    private struct VAD {
        static let silenceCutSec = 0.8       // silence run that ends a segment
        static let segmentCapSec = 30.0      // hard cap per segment
        static let capSearchSec = 2.0        // window scanned for the min-energy cut point
        static let floorLeakPerFrame = 1.005 // ~x1.05/s upward leak (10 frames/s)
        static let speechEnter = 3.0         // rms > floor*speechEnter -> speech (hysteresis high)
        static let silenceEnter = 2.0        // rms < floor*silenceEnter -> silence (hysteresis low)
        static let seedFloorDefault: Float = 1e-4
        static let floorSnapWindow = 30      // frames (3s) of rolling-min noise re-estimation
        static let floorSnapRatio: Float = 4 // window min > floor*this => floor is wrong, snap up
    }

    private var locked = false
    private var onSegmentCut: ((String) -> Void)?
    private var noiseFloor: Float = VAD.seedFloorDefault
    private var inSpeech = false
    private var segmentHasSpeech = false
    private var silenceFrames = 0
    private var pendingVAD: [Float] = []          // samples not yet grouped into frames
    private var recentFrameRMS: [Float] = []      // rolling window for floor re-estimation (survives cuts)
    private var frameEnergies: [(offset: Int, rms: Float)] = []  // per-frame, offset into `samples`
    private var segmentIndex = 0
    private var sessionId = ""
    private let writeQueue = DispatchQueue(label: "voiceinput.segwriter", qos: .userInitiated)
    /// Cut WAVs written but not yet delivered to `onSegmentCut`. Appended on
    /// writeQueue after the write lands; removed (exactly once) either by the
    /// async main-queue delivery or by flushPendingCuts. Guarded by cutLock.
    private let cutLock = NSLock()
    private var pendingCutPaths: [String] = []

    var isRunning: Bool { engine.isRunning }

    /// Tap release inside the double-tap window: drop the tap's audio but keep
    /// the engine capturing so a lock entry needs no engine restart.
    func discardKeepRunning() {
        queue.sync { samples.removeAll(keepingCapacity: true) }
    }

    /// Double-tap window expired without a second press.
    func stopAndDiscard() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        converter = nil
        queue.sync { samples.removeAll(keepingCapacity: false) }
    }

    /// Begin locked-mode segmentation on the already-running engine.
    func enterLocked(onSegmentCut: @escaping (String) -> Void) -> Bool {
        guard engine.isRunning else { return false }
        queue.sync {
            self.onSegmentCut = onSegmentCut
            self.sessionId = String(UInt32.random(in: 0..<UInt32.max), radix: 36)
            self.segmentIndex = 0
            self.noiseFloor = Recorder.seedFloor(from: samples)
            self.inSpeech = false
            self.segmentHasSpeech = false
            self.silenceFrames = 0
            self.pendingVAD.removeAll()
            self.frameEnergies.removeAll()
            self.recentFrameRMS.removeAll()
            self.samples.removeAll(keepingCapacity: true)  // pre-lock grace audio is discarded
            self.locked = true
            self.cutLock.lock()
            self.pendingCutPaths.removeAll()  // straggler from an aborted session: drop (WAV stays on disk)
            self.cutLock.unlock()
        }
        return true
    }

    /// Drain in-flight segment cuts: wait for pending WAV writes to finish, then
    /// deliver any not-yet-delivered `onSegmentCut` callbacks synchronously on the
    /// caller's thread. Must be called on the main thread (callback delivery
    /// contract) BEFORE exitLocked, so late cuts get their ids ahead of the
    /// trailing segment. Delivery stays exactly-once: whichever of this drain or
    /// the queued main-async hop removes the path from pendingCutPaths first wins.
    func flushPendingCuts() {
        dispatchPrecondition(condition: .onQueue(.main))
        writeQueue.sync {}  // all queued writes done => their paths are appended
        let callback = queue.sync { onSegmentCut }
        while let path = takeNextPendingCut() {
            callback?(path)
        }
    }

    private func takeNextPendingCut() -> String? {
        cutLock.lock(); defer { cutLock.unlock() }
        return pendingCutPaths.isEmpty ? nil : pendingCutPaths.removeFirst()
    }

    /// Removes `path` if still undelivered; returns whether the caller owns delivery.
    private func takePendingCut(_ path: String) -> Bool {
        cutLock.lock(); defer { cutLock.unlock() }
        guard let index = pendingCutPaths.firstIndex(of: path) else { return false }
        pendingCutPaths.remove(at: index)
        return true
    }

    /// End the locked session: stop the engine and flush the trailing partial
    /// segment. Returns its WAV path, or nil if it held no speech.
    func exitLocked() -> String? {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        converter = nil
        return queue.sync {
            locked = false
            onSegmentCut = nil
            defer {
                samples.removeAll(keepingCapacity: false)
                pendingVAD.removeAll()
                frameEnergies.removeAll()
            }
            guard segmentHasSpeech, !samples.isEmpty else { return nil }
            segmentIndex += 1
            let url = Recorder.segmentURL(session: sessionId, index: segmentIndex)
            writeWav(samples, sampleRate: 16000, to: url)  // synchronous: caller needs the path now
            return url.path
        }
    }

    /// Noise-floor seed: 20th percentile of chunk RMS over the given samples,
    /// skipping everything before the first non-zero sample (engine spin-up
    /// silence would seed a spuriously low floor). Chunks are 25ms — grace
    /// audio from a fast double-tap can be under 100ms, and a full 0.1s frame
    /// requirement would leave nothing to seed from (seen in the field: 1360
    /// samples → default seed 15× below the real room floor → VAD deadlock).
    static func seedFloor(from samples: [Float]) -> Float {
        let chunk = 400  // 25ms at 16 kHz
        guard let firstLive = samples.firstIndex(where: { $0 != 0 }) else { return VAD.seedFloorDefault }
        let live = samples[firstLive...]
        var energies: [Float] = []
        var index = live.startIndex
        while live.distance(from: index, to: live.endIndex) >= chunk {
            let end = live.index(index, offsetBy: chunk)
            energies.append(rms(live[index..<end]))
            index = end
        }
        guard !energies.isEmpty else { return VAD.seedFloorDefault }
        energies.sort()
        return max(energies[energies.count / 5], VAD.seedFloorDefault)
    }

    private static func rms<C: Collection>(_ chunk: C) -> Float where C.Element == Float {
        guard !chunk.isEmpty else { return 0 }
        var acc: Float = 0
        for sample in chunk { acc += sample * sample }
        return (acc / Float(chunk.count)).squareRoot()
    }

    private static func segmentURL(session: String, index: Int) -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("voiceinput-seg-\(session)-\(index).wav")
    }

    /// Returns false if the capture engine failed to start (no mic permission,
    /// device wedged) so the caller can show an error instead of a fake recording.
    @discardableResult
    func start() -> Bool {
        queue.sync { samples.removeAll(keepingCapacity: true) }
        converter = nil
        // Point the system default INPUT at the built-in mic (unless overridden in
        // the menu) and leave it there. This keeps a Bluetooth device (JBL/AirPods)
        // from ever being opened for input — which would drag it into low-quality
        // HFP and muffle music playback — and lets AVAudioEngine capture through its
        // normal default-input path. Forcing an explicit device onto the engine's
        // input node instead (setDeviceID / kAudioOutputUnitProperty_CurrentDevice)
        // silently captures nothing on this macOS. Output routing is untouched, so
        // music keeps playing on the Bluetooth device in full quality.
        if let target = selectedDeviceID ?? Recorder.builtInMicDeviceID(),
           Recorder.defaultInputDevice() != target {
            Recorder.setDefaultInputDevice(target)
            // The switch is asynchronous in CoreAudio. Binding the engine while
            // it is mid-flight (AirPods -> built-in) makes the input node report
            // a bogus format and installTap throws an NSException Swift cannot
            // catch, aborting the app. Wait for the switch to land.
            for _ in 0..<20 where Recorder.defaultInputDevice() != target {
                usleep(20_000)
            }
        }
        // Fresh engine per recording so its input node binds to the *current*
        // default device with a correct format. Reusing one after the default
        // changed (a headset connected) left a stale format and crashed installTap.
        // Retry with a new engine while the node still reports an invalid format
        // (device transition settling), then fail soft instead of letting
        // installTap raise.
        for attempt in 0..<6 {
            if attempt > 0 { usleep(50_000) }
            engine = AVAudioEngine()
            let input = engine.inputNode
            let inputFormat = input.outputFormat(forBus: 0)
            guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { continue }
            // format: nil = tap in the node's own current format, so a device
            // change between the query above and this call cannot mismatch.
            input.installTap(onBus: 0, bufferSize: 4096, format: nil) { [weak self] buffer, _ in
                self?.append(buffer)
            }
            engine.prepare()
            do {
                try engine.start()
                return true
            } catch {
                NSLog("VoiceInput: mic engine failed to start: %@", error.localizedDescription)
                input.removeTap(onBus: 0)
            }
        }
        NSLog("VoiceInput: input device never produced a valid capture format")
        return false
    }

    /// Stop and flush to a new WAV (one file per recording, see PTTRecordings).
    /// Returns (path, durationSeconds), or nil if empty. The caller owns the file.
    func stop() -> (String, Double)? {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        converter = nil
        let captured = queue.sync { samples }
        guard !captured.isEmpty else { return nil }
        let url = PTTRecordings.newURL(in: URL(fileURLWithPath: NSTemporaryDirectory()))
        writeWav(captured, sampleRate: 16000, to: url)
        return (url.path, Double(captured.count) / 16000.0)
    }

    private static func defaultInputDevice() -> AudioDeviceID {
        var dev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev)
        return dev
    }

    private static func setDefaultInputDevice(_ dev: AudioDeviceID) {
        var d = dev
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
                                   UInt32(MemoryLayout<AudioDeviceID>.size), &d)
    }

    /// All input-capable devices as (id, name), for the menu picker.
    static func inputDevices() -> [(id: AudioDeviceID, name: String)] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var listAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(system, &listAddr, 0, nil, &size) == noErr else { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(system, &listAddr, 0, nil, &size, &devices) == noErr else { return [] }

        var result: [(id: AudioDeviceID, name: String)] = []
        for dev in devices {
            var streamsAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioObjectPropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain)
            var streamsSize = UInt32(0)
            guard AudioObjectGetPropertyDataSize(dev, &streamsAddr, 0, nil, &streamsSize) == noErr,
                  streamsSize > 0 else { continue }
            result.append((dev, deviceName(dev)))
        }
        return result
    }

    private static func deviceName(_ dev: AudioDeviceID) -> String {
        var name: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &name) == noErr else { return "Unknown" }
        return name as String
    }

    /// The built-in MacBook microphone's device ID, or nil if not found. Matches a
    /// device that has input streams and reports the built-in transport type.
    static func builtInMicDeviceID() -> AudioDeviceID? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var listAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(system, &listAddr, 0, nil, &size) == noErr else { return nil }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(system, &listAddr, 0, nil, &size, &devices) == noErr else { return nil }

        for dev in devices {
            // Require input streams.
            var streamsAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioObjectPropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain)
            var streamsSize = UInt32(0)
            guard AudioObjectGetPropertyDataSize(dev, &streamsAddr, 0, nil, &streamsSize) == noErr,
                  streamsSize > 0 else { continue }
            // Require built-in transport.
            var transport = UInt32(0)
            var tSize = UInt32(MemoryLayout<UInt32>.size)
            var tAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyTransportType,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(dev, &tAddr, 0, nil, &tSize, &transport) == noErr else { continue }
            if transport == kAudioDeviceTransportTypeBuiltIn { return dev }
        }
        return nil
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        // Build the converter lazily from the actual capture format — robust to
        // whatever sample rate / channel count the pinned device delivers.
        if converter == nil {
            guard buffer.format.channelCount > 0, buffer.format.sampleRate > 0 else { return }
            converter = AVAudioConverter(from: buffer.format, to: recordFormat)
        }
        guard let converter = converter else { return }
        let ratio = recordFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: recordFormat, frameCapacity: capacity) else { return }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard let channel = out.floatChannelData, out.frameLength > 0 else { return }
        let slice = Array(UnsafeBufferPointer(start: channel[0], count: Int(out.frameLength)))
        queue.sync {
            samples.append(contentsOf: slice)
            if locked { processVAD(slice) }
        }
    }

    /// Runs on `queue` (called from the tap thread inside queue.sync). Only
    /// bookkeeping and buffer swaps happen here; WAV writes go to writeQueue.
    private func processVAD(_ slice: [Float]) {
        pendingVAD.append(contentsOf: slice)
        while pendingVAD.count >= Recorder.frameSamples {
            let frame = Array(pendingVAD.prefix(Recorder.frameSamples))
            pendingVAD.removeFirst(Recorder.frameSamples)
            classify(frameRMS: Recorder.rms(frame))
        }
    }

    private func classify(frameRMS: Float) {
        let offset = samples.count - pendingVAD.count  // frame end offset in `samples`
        frameEnergies.append((offset: offset, rms: frameRMS))

        // Hysteresis classification.
        if inSpeech {
            if frameRMS < noiseFloor * Float(VAD.silenceEnter) { inSpeech = false }
        } else {
            if frameRMS > noiseFloor * Float(VAD.speechEnter) { inSpeech = true }
        }

        // Adaptive floor: gated update from non-speech frames, slow upward
        // leak to break the too-low-seed deadlock, immediate drop on quieter frames.
        if frameRMS < noiseFloor {
            noiseFloor = max(frameRMS, VAD.seedFloorDefault)
        } else if !inSpeech {
            noiseFloor = min(noiseFloor * Float(VAD.floorLeakPerFrame), frameRMS)
        } else {
            noiseFloor *= Float(VAD.floorLeakPerFrame)
        }

        // Rolling-min re-estimation: the quietest frame of the last 3s IS the
        // ambient level. If even that is far above the floor, the floor is
        // wrong (bad/low seed) and the leak alone recovers too slowly (field
        // case: seed 15× low, 12s session never detected silence) — snap up.
        recentFrameRMS.append(frameRMS)
        if recentFrameRMS.count > VAD.floorSnapWindow { recentFrameRMS.removeFirst() }
        if recentFrameRMS.count == VAD.floorSnapWindow,
           let windowMin = recentFrameRMS.min(),
           windowMin > noiseFloor * VAD.floorSnapRatio {
            noiseFloor = windowMin
        }

        if inSpeech {
            segmentHasSpeech = true
            silenceFrames = 0
        } else {
            silenceFrames += 1
        }

        let framesPerSecond = 16000 / Recorder.frameSamples  // 10
        let silenceCutFrames = Int(VAD.silenceCutSec * Double(framesPerSecond))
        let capFrames = Int(VAD.segmentCapSec * Double(framesPerSecond))

        if segmentHasSpeech && silenceFrames >= silenceCutFrames {
            cutSegment(at: samples.count)
        } else if frameEnergies.count >= capFrames {
            // Hard cap: cut at the lowest-energy frame boundary of the recent window.
            let searchFrames = Int(VAD.capSearchSec * Double(framesPerSecond))
            let window = frameEnergies.suffix(searchFrames)
            let cutOffset = window.min(by: { $0.rms < $1.rms })?.offset ?? samples.count
            if segmentHasSpeech {
                cutSegment(at: cutOffset)
            } else {
                // Pure silence up to the cap: discard, don't send.
                samples.removeAll(keepingCapacity: true)
                frameEnergies.removeAll()
                silenceFrames = 0
            }
        }
    }

    /// Runs on `queue`. Swap buffers here; write + callback elsewhere.
    private func cutSegment(at offset: Int) {
        let boundary = min(max(offset, 0), samples.count)
        let segment = Array(samples[0..<boundary])
        samples.removeFirst(boundary)
        frameEnergies.removeAll()
        silenceFrames = 0
        segmentHasSpeech = false
        // The remainder (post-cut audio) may already contain speech; it will
        // re-classify from fresh frames — acceptable for a 0.1s granularity.
        guard !segment.isEmpty else { return }
        segmentIndex += 1
        let url = Recorder.segmentURL(session: sessionId, index: segmentIndex)
        let callback = onSegmentCut
        writeQueue.async { [weak self] in
            writeWav(segment, sampleRate: 16000, to: url)
            guard let self else { return }
            self.cutLock.lock()
            self.pendingCutPaths.append(url.path)
            self.cutLock.unlock()
            DispatchQueue.main.async {
                // Deliver only if flushPendingCuts hasn't already (exactly-once).
                guard self.takePendingCut(url.path) else { return }
                callback?(url.path)
            }
        }
    }
}

private func writeWav(_ samples: [Float], sampleRate: Int, to url: URL) {
    let dataSize = samples.count * 2
    var data = Data(capacity: 44 + dataSize)
    func str(_ s: String) { data.append(contentsOf: s.utf8) }
    func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
    func u16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
    str("RIFF"); u32(UInt32(36 + dataSize)); str("WAVE")
    str("fmt "); u32(16); u16(1); u16(1)
    u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
    str("data"); u32(UInt32(dataSize))
    for sample in samples {
        let clamped = max(-1.0, min(1.0, sample))
        u16(UInt16(bitPattern: Int16(clamped * 32767)))
    }
    try? data.write(to: url)
}
