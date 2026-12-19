import AVFoundation

/// One audio engine for both the microphone and Qwen's voice. While it runs (with the "audio" background
/// mode in Info.plist) iOS keeps the app alive with the screen locked, which is the point of this app.
final class Audio: NSObject, AVAudioPlayerDelegate {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let lock = NSLock()
    private let micFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private let playFormat = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    private var converter: AVAudioConverter?
    private var attached = false
    private var recording = false
    private var samples: [Float] = []
    private var winSum: Float = 0
    private var winN = 0

    /// Loudness in dB every 50 ms while the engine runs. Called on the audio thread.
    var onLevel: ((Float) -> Void)?
    private(set) var running = false

    // Used for spoken replies when hands-free is off, so the microphone isn't opened just to play a reply.
    private var simple: AVAudioPlayer?
    private var simpleDone: CheckedContinuation<Void, Never>?

    override init() {
        super.init()
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                               queue: nil) { [weak self] _ in
            // headphones plugged in or out, Bluetooth connected: the mic format changes, so set up again
            guard let self, self.running else { return }
            self.running = false
            try? self.start()
        }
    }

    // ---------- engine ----------

    func start() throws {
        if running { return }
        stopSimple()
        let s = AVAudioSession.sharedInstance()
        try s.setCategory(.playAndRecord, mode: .voiceChat,
                          options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP])
        try s.setActive(true)
        let input = engine.inputNode
        if !attached {
            try? input.setVoiceProcessingEnabled(true)   // echo cancelling, so Qwen's voice doesn't count as you talking
            engine.attach(player)
            attached = true
        }
        engine.connect(player, to: engine.mainMixerNode, format: playFormat)
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0 else { throw NSError(domain: "Qwenzy", code: 1,
                                                       userInfo: [NSLocalizedDescriptionKey: "no microphone"]) }
        converter = AVAudioConverter(from: fmt, to: micFormat)
        converter?.downmix = true
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buf, _ in self?.process(buf) }
        engine.prepare()
        try engine.start()
        player.play()
        running = true
    }

    /// After a phone call: the engine was stopped by iOS; start it again.
    func restart() throws {
        running = false
        engine.stop()
        try start()
    }

    func stop() {
        guard running else { return }
        running = false
        engine.inputNode.removeTap(onBus: 0)
        player.stop()
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // ---------- microphone ----------

    private func process(_ buf: AVAudioPCMBuffer) {
        guard let conv = converter else { return }
        let cap = AVAudioFrameCount(Double(buf.frameLength) * micFormat.sampleRate / buf.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: micFormat, frameCapacity: cap) else { return }
        var fed = false
        var err: NSError?
        conv.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buf
        }
        guard err == nil, let ch = out.floatChannelData?[0] else { return }
        let p = UnsafeBufferPointer(start: ch, count: Int(out.frameLength))
        lock.lock()
        if recording { samples.append(contentsOf: p) }
        lock.unlock()
        for x in p {
            winSum += x * x
            winN += 1
            if winN >= 800 {          // 50 ms at 16 kHz
                let db = 10 * log10(winSum / Float(winN) + 1e-12)
                winSum = 0
                winN = 0
                onLevel?(db)
            }
        }
    }

    /// Start (or restart) keeping what the mic hears. Recording runs all along while listening, so the first word isn't cut.
    func beginRecording() {
        lock.lock()
        samples.removeAll(keepingCapacity: true)
        recording = true
        lock.unlock()
    }

    func endRecording() -> [Float] {
        lock.lock()
        recording = false
        let s = samples
        samples.removeAll()
        lock.unlock()
        return s
    }

    /// 16 kHz mono 16-bit WAV, which the server's ffmpeg reads as is.
    static func wav(_ samples: [Float]) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let rate: UInt32 = 16000, n = UInt32(samples.count)
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + n * 2)
        d.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(n * 2)
        d.reserveCapacity(d.count + samples.count * 2)
        for x in samples {
            let v = Int16(max(-1, min(1, x)) * 32767)
            withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }
        }
        return d
    }

    // ---------- playing ----------

    /// Plays one WAV and returns when it has been heard (or was stopped).
    func play(wav: Data) async {
        if running {
            guard let buf = decode(wav) else { return }
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                player.scheduleBuffer(buf, at: nil, options: [], completionCallbackType: .dataPlayedBack) { _ in c.resume() }
            }
            return
        }
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .spokenAudio)
        try? s.setActive(true)
        guard let p = try? AVAudioPlayer(data: wav) else { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                self.stopSimple()
                self.simpleDone = c
                self.simple = p
                p.delegate = self
                if !p.play() { self.stopSimple() }
            }
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { if player === self.simple { self.stopSimple() } }
    }

    private func stopSimple() {
        simple?.stop()
        simple = nil
        let c = simpleDone
        simpleDone = nil
        c?.resume()
    }

    /// Stop whatever is playing now and anything queued.
    func stopPlayback() {
        if running {
            player.stop()          // calls the completion handlers of everything scheduled
            player.play()
        }
        if Thread.isMainThread { stopSimple() } else { DispatchQueue.main.async { self.stopSimple() } }
    }

    func beep(_ freq: Double, ms: Double = 90, volume: Float = 0.15) {
        guard running else { return }
        let n = AVAudioFrameCount(playFormat.sampleRate * ms / 1000)
        guard let buf = AVAudioPCMBuffer(pcmFormat: playFormat, frameCapacity: n),
              let ch = buf.floatChannelData?[0] else { return }
        buf.frameLength = n
        for i in 0..<Int(n) {
            let t = Double(i) / playFormat.sampleRate
            let fade = Float(1 - Double(i) / Double(n))
            ch[i] = Float(sin(2 * .pi * freq * t)) * volume * fade
        }
        player.scheduleBuffer(buf, completionHandler: nil)
    }

    private func decode(_ wav: Data) -> AVAudioPCMBuffer? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        guard (try? wav.write(to: url)) != nil, let file = try? AVAudioFile(forReading: url),
              let src = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: src)) != nil,
              let conv = AVAudioConverter(from: src.format, to: playFormat) else { return nil }
        let cap = AVAudioFrameCount(Double(src.frameLength) * playFormat.sampleRate / src.format.sampleRate) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: playFormat, frameCapacity: cap) else { return nil }
        var fed = false
        var err: NSError?
        conv.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return src
        }
        return err == nil ? out : nil
    }
}
