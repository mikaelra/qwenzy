import AVFoundation
import MediaPlayer
import SwiftUI

/// Everything the screens show, and the hands-free loop: listen, notice when you stop, send, play the reply, listen again.
/// The loop is the same as the phone page's (web/static/index.html), but runs natively so it keeps going when the phone is locked.
@MainActor
final class AppModel: ObservableObject {
    enum Screen { case home, chat, ended }
    enum Phase { case idle, listening, heard, thinking, speaking }

    @Published var screen: Screen = .home
    @Published var status = ""
    @Published var bill = ""
    @Published var busy = false
    @Published var chats: [ChatInfo] = []
    private var fresh: [String] = []
    @Published var current = UserDefaults.standard.string(forKey: "chat") ?? "" {
        didSet { UserDefaults.standard.set(current, forKey: "chat") }
    }
    @Published var messages: [Message] = []
    @Published var sending = false
    @Published var talk = false
    @Published var phase: Phase = .idle
    @Published var voiceReady = false
    @Published var lang = UserDefaults.standard.string(forKey: "lang") ?? "en" {
        didSet { UserDefaults.standard.set(lang, forKey: "lang") }
    }
    @Published var speak = UserDefaults.standard.object(forKey: "speak") as? Bool ?? true {
        didSet { UserDefaults.standard.set(speak, forKey: "speak"); if !speak { stopPlayback() } }
    }
    /// Seconds of quiet before what you said is sent.
    @Published var pause = UserDefaults.standard.object(forKey: "pause") as? Double ?? 1.5 {
        didSet { UserDefaults.standard.set(pause, forKey: "pause") }
    }

    // Hetzner, when this phone has the keys to start and stop the server itself (Hetzner.swift)
    @Published var hasHetzner = HetznerKeys.load() != nil
    @Published var hServer: HServer?
    @Published var hPrice: Double?
    @Published var startStep: String?
    @Published var hError = ""
    var hTask: Task<Void, Never>?

    private(set) var info: Status?
    var server: Server?
    let audio = Audio()
    private var playChain: Task<Void, Never>?
    private var playGen = 0
    private var billWarned = 0
    private var pendingWarn: String?
    private var interrupted = false
    private var timers: [Timer] = []

    // listening state (see level())
    private var listening = false
    private var floor: Float?
    private var speechMs = 0
    private var quietMs = 0
    private var heard = false
    private var listenStart = Date()
    private var heardAt = Date()

    init() {
        if let host = UserDefaults.standard.string(forKey: "host") {
            server = Server(host: host)
            Task {
                await connect()
                if screen == .home { status = "" }      // the last server is gone; that's normal, no need to say so
            }
        }
        observeAudioSession()
        setUpRemoteCommands()
        timers.append(Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.billTick() }
        })
        Task { await refreshHetzner() }
    }

    // ---------- pairing ----------

    func pair(_ text: String) async {
        if text.hasPrefix("qwenzy-setup:") { await importSetup(text); return }
        guard let link = PairLink(text) else {
            status = "That isn't a Qwenzy link. It looks like https://…sslip.io/#k=…"
            return
        }
        busy = true
        defer { busy = false }
        let s = Server(host: link.host)
        do {
            try await s.login(token: link.token)
        } catch {
            status = error.localizedDescription
            return
        }
        server = s
        UserDefaults.standard.set(link.host, forKey: "host")
        await connect()
    }

    func connect() async {
        guard let server else { return }
        busy = true
        defer { busy = false }
        do {
            do {
                try await loadChats()
            } catch ServerError.notLoggedIn {
                // this phone has the Hetzner key: log in with the owner key instead of a QR
                guard let keys = HetznerKeys.load() else { throw ServerError.notLoggedIn }
                try await server.login(owner: keys.ownerKey)
                try await loadChats()
            }
            screen = .chat
            status = ""
            await loadChat()
            Task { await pollStatus() }
        } catch ServerError.notLoggedIn {
            screen = .home
            status = "Scan the QR for this session (on your PC: qwen-session web)."
        } catch {
            screen = .home
            status = "Couldn't reach \(server.host): \(error.localizedDescription)"
        }
    }

    func forget() {
        goHome()
        UserDefaults.standard.removeObject(forKey: "host")
        server = nil
    }

    func reconnect() async {
        if server == nil, let host = UserDefaults.standard.string(forKey: "host") { server = Server(host: host) }
        await connect()
    }

    /// Back to the start screen; the server keeps running.
    func goHome() {
        talkOff(nil)
        info = nil
        messages = []
        chats = []
        screen = .home
        status = ""
        Task { await refreshHetzner() }
    }

    // ---------- chats ----------

    func loadChats() async throws {
        guard let server else { return }
        let list = try await server.chats()
        fresh = fresh.filter { n in !list.chats.contains { $0.name == n } }
        chats = fresh.map { ChatInfo(name: $0, messages: 0, updated: "") } + list.chats
        if current.isEmpty || !chats.contains(where: { $0.name == current }) {
            current = list.current.isEmpty ? (chats.first?.name ?? "") : list.current
        }
    }

    /// A new, empty chat. The server makes its file with the first message, so until then it lives only here.
    func newChat(_ raw: String) {
        guard !sending else { return }
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: " ", with: "-")
        name = String(name.filter { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) })
        while let f = name.first, !(f.isLetter || f.isNumber) { name.removeFirst() }
        name = String(name.prefix(64))
        guard !name.isEmpty else { status = "Chat names use letters, numbers, - and _"; return }
        if !chats.contains(where: { $0.name == name }) {
            fresh.insert(name, at: 0)
            chats.insert(ChatInfo(name: name, messages: 0, updated: ""), at: 0)
        }
        choose(name)
    }

    func loadChat() async {
        guard let server, !current.isEmpty, !sending else { return }
        do {
            let m = try await server.chat(current)
            if !sending { messages = m }
        } catch { failed(error) }
    }

    func refresh() async {
        guard screen == .chat, !sending else { return }
        do { try await loadChats() } catch { failed(error); return }
        await loadChat()
    }

    func choose(_ name: String) {
        guard name != current, !sending else { return }
        current = name
        messages = []
        Task { await loadChat() }
    }

    private func loggedOut(_ error: Error) -> Bool {
        if let e = error as? ServerError, case .notLoggedIn = e { return true }
        return false
    }

    func failed(_ error: Error) {
        if loggedOut(error) {
            talkOff(nil)
            screen = .home
            status = "Logged out. Scan the QR for this session (on your PC: qwen-session web)."
        } else {
            status = error.localizedDescription
        }
    }

    // ---------- status and billing ----------

    private func pollStatus() async {
        while screen == .chat, let server {
            do {
                let s = try await server.status()
                info = s
                voiceReady = s.voice == "ready"
                if s.ending { showEnded(); return }
                var parts: [String] = []
                if !s.qwen { parts.append("Qwen is still downloading on the server (about 10 min after start).") }
                if s.voice == "error" { parts.append("Voice failed to load: \(s.error)") }
                else if s.voice == "loading" { parts.append("Voice: loading…") }
                else if s.voice != "ready" { parts.append("Voice: still installing" + (s.qwen ? " (typing works already)." : ".")) }
                if !parts.isEmpty || status.hasPrefix("Qwen is still") || status.hasPrefix("Voice") {
                    status = parts.joined(separator: " ")
                }
                billTick()
                try? await Task.sleep(for: .seconds(s.qwen && voiceReady ? 60 : 5))
            } catch {
                if loggedOut(error) { failed(error); return }
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    private var created: Date? {
        guard let c = info?.created ?? hServer?.created, !c.isEmpty else { return nil }
        let f = ISO8601DateFormatter()
        if let d = f.date(from: c) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: c)
    }

    /// Hetzner bills every started hour from when the server was created: warn in the last 10 minutes of each one.
    var priceHourly: Double? { info?.price_hourly ?? hPrice }

    func billTick() {
        let running = screen == .chat ? !(info?.local ?? true) : hServer != nil
        guard running, let created, let price = priceHourly else { bill = ""; return }
        let secs = Date().timeIntervalSince(created)
        let hour = Int(secs / 3600) + 1
        let left = Int(ceil((Double(hour) * 3600 - secs) / 60))
        guard left <= 10 else { bill = ""; return }
        bill = "Billed hour \(hour) ends in \(left) min. End before then, or hour \(hour + 1) starts (+€\(String(format: "%.2f", price)))."
        if billWarned != hour {
            billWarned = hour
            pendingWarn = "Billed hour \(hour) ends in \(left) minutes."
        }
        deliverWarning()
    }

    /// The spoken bill warning waits for a pause: never in the middle of Qwen's answer or while you talk.
    /// Checked on every tick; in hands-free it also goes right after Qwen's answer, before the listen beep.
    private func deliverWarning() {
        guard pendingWarn != nil, !sending else { return }
        if talk {
            guard listening, !heard else { return }     // you're talking or Qwen is busy: wait
            listening = false
            _ = audio.endRecording()
            Task {
                await playWarning()
                if talk, !sending, !listening { listen(cue: true) }
            }
        } else {
            Task { await playWarning() }                // after any reply audio still playing
        }
    }

    private func playWarning() async {
        guard let say = pendingWarn else { return }
        pendingWarn = nil
        await playChain?.value
        audio.beep(660, ms: 120)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [audio] in audio.beep(660, ms: 120) }
        if talk || speak, voiceReady, let server {
            try? await Task.sleep(for: .milliseconds(500))
            enqueue { try? await server.tts(say, lang: "en") }
            await playChain?.value
        }
    }

    var runtime: String {
        guard let created, let price = priceHourly else { return "" }
        let secs = Date().timeIntervalSince(created)
        let hours = max(1, Int(ceil(secs / 3600)))
        return String(format: "Ran %dh %02dm, billed %d h ≈ €%.2f.", Int(secs) / 3600, (Int(secs) / 60) % 60,
                      hours, Double(hours) * price)
    }

    var isLocal: Bool { info?.local ?? false }

    func endSession() async {
        guard let server else { return }
        do {
            try await server.end()
            showEnded()
        } catch { failed(error) }
    }

    func showEnded() {
        talkOff(nil)
        stopPlayback()
        screen = .ended
        bill = ""
        status = ""
    }

    // ---------- sending ----------

    /// The line to the server dropped before any of the reply came. The server keeps going and saves the reply, so
    /// fetch the chat until it shows up (up to 10 minutes).
    private func waitForSaved(_ text: String, _ show: (String) -> Void) async -> String? {
        guard let server else { return nil }
        let chat = current
        show("Qwen is still thinking…")
        for _ in 0..<120 {
            if let m = try? await server.chat(chat), m.count >= 2,
               m[m.count - 1].role == "assistant", m[m.count - 2].role == "user",
               m[m.count - 2].content.trimmingCharacters(in: .whitespacesAndNewlines) == text {
                return m[m.count - 1].content
            }
            try? await Task.sleep(for: .seconds(5))
            if current != chat { return nil }
        }
        return nil
    }

    func send(_ raw: String) async {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending, let server, !current.isEmpty else { return }
        stopPlayback()
        sending = true
        if phase == .idle || talk { phase = .thinking }
        messages.append(Message(role: "user", content: text))
        messages.append(Message(role: "assistant", content: "…"))
        let idx = messages.count - 1
        var got = ""
        let started = Date()
        func show(_ s: String) { if idx < messages.count { messages[idx].content = s } }
        do {
            for try await ev in server.send(chat: current, text: text, lang: lang, speak: speak && voiceReady) {
                switch ev.type {
                case "text":
                    got += ev.delta ?? ""
                    show(got)
                case "audio":
                    if let id = ev.id { enqueue { try? await server.audio(id) } }
                case "wait":
                    // The server sends these every few seconds until the first words come. After a chat switch
                    // Qwen re-reads the whole chat, which takes minutes for a long one: say so instead of a bare "…".
                    if got.isEmpty {
                        let t = Int(Date().timeIntervalSince(started))
                        show("Qwen is reading the chat… \(t / 60):\(String(format: "%02d", t % 60))\n(a long chat can take several minutes after switching)")
                    }
                case "error":
                    status = ev.msg ?? ""
                default:
                    break
                }
            }
            if got.isEmpty { got = await waitForSaved(text, show) ?? "" }
            if got.isEmpty { show("(no reply)") }
        } catch {
            if got.isEmpty { got = await waitForSaved(text, show) ?? "" }
            show(got.isEmpty ? "(failed: \(error.localizedDescription))" : got)
            if got.isEmpty { failed(error) }
        }
        sending = false
        if !talk { phase = .idle }
    }

    /// Fetch now, play in order: sentence audio arrives while earlier sentences are still playing.
    private func enqueue(_ fetch: @escaping () async -> Data?) {
        let gen = playGen
        let data = Task { await fetch() }
        let prev = playChain
        playChain = Task { [weak self] in
            await prev?.value
            guard let d = await data.value, let self, self.playGen == gen else { return }
            if self.talk { self.phase = .speaking }
            await self.audio.play(wav: d)
        }
    }

    private func stopPlayback() {
        playGen += 1
        playChain = nil
        audio.stopPlayback()
    }

    // ---------- hands-free ----------

    func toggleTalk() {
        if talk { talkOff("Hands-free off.") } else { Task { await talkOn() } }
    }

    private func talkOn() async {
        guard !talk else { return }
        guard voiceReady else { status = "Voice isn't ready yet on the server; typing works."; return }
        guard await AVAudioApplication.requestRecordPermission() else {
            status = "Microphone access is off. Turn it on in Settings › Qwenzy."
            return
        }
        stopPlayback()
        do { try audio.start() } catch {
            status = "Microphone: \(error.localizedDescription)"
            return
        }
        audio.onLevel = { [weak self] db in Task { @MainActor in self?.level(db) } }
        talk = true
        interrupted = false
        nowPlaying()
        status = "Hands-free on. You can lock the phone. Tap the mic to stop."
        if !sending { listen(cue: true) } else { phase = .thinking }
    }

    func talkOff(_ message: String?) {
        let was = talk
        talk = false
        listening = false
        audio.onLevel = nil
        _ = audio.endRecording()
        if was { stopPlayback() }
        audio.stop()
        phase = sending ? .thinking : .idle
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        if let message { status = message }
    }

    private func listen(cue: Bool) {
        guard talk, !interrupted else { return }
        if cue { audio.beep(880) }
        floor = nil
        speechMs = 0
        quietMs = 0
        heard = false
        listenStart = Date()
        phase = .listening
        audio.beginRecording()
        listening = true
    }

    /// The phone page's rule: speech is 250 ms louder than the room's background noise plus 12 dB;
    /// after that, `pause` seconds of quiet means you're done.
    private func level(_ db: Float) {
        guard talk, listening, Date().timeIntervalSince(listenStart) > 0.2 else { return }   // skip the start beep
        let f = floor ?? db
        floor = f
        if db > max(f + 12, -58) {
            speechMs += 50
            quietMs = 0
            if !heard && speechMs >= 250 { heard = true; heardAt = Date(); phase = .heard }
        } else {
            floor = f * 0.97 + db * 0.03        // follow the room's background noise
            if heard { quietMs += 50 } else { speechMs = max(0, speechMs - 50) }
        }
        if heard && (Double(quietMs) >= pause * 1000 || Date().timeIntervalSince(heardAt) > 180) {
            listening = false
            Task { await finish() }
        } else if !heard && Date().timeIntervalSince(listenStart) > 30 {
            audio.beginRecording()              // nothing said: start a fresh recording
            listenStart = Date()
        }
    }

    private func finish() async {
        let samples = audio.endRecording()
        guard talk, let server else { return }
        audio.beep(520, ms: 70)
        phase = .thinking
        status = "Listening back…"
        do {
            let text = try await server.stt(wav: Audio.wav(samples), lang: lang)
            status = ""
            if !text.isEmpty && talk {
                await send(text)
                await playChain?.value          // let Qwen finish talking before listening again
            }
        } catch {
            failed(error)
            if loggedOut(error) { return }
        }
        if talk { await playWarning() }             // a bill warning that came while you talked or Qwen answered
        if talk { listen(cue: true) }
    }

    // ---------- phone calls, Siri, other apps ----------

    private func observeAudioSession() {
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                               queue: .main) { [weak self] n in
            let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ?? 0
            let type = AVAudioSession.InterruptionType(rawValue: raw)
            Task { @MainActor in self?.interruption(type) }
        }
    }

    private func interruption(_ type: AVAudioSession.InterruptionType?) {
        guard talk else { return }
        if type == .began {
            interrupted = true
            listening = false
            _ = audio.endRecording()
            status = "Paused: a call or another app took the audio. Hands-free picks up again after."
        } else if type == .ended {
            interrupted = false
            do {
                try audio.restart()
                status = "Hands-free on again."
                if !sending { listen(cue: true) }
            } catch {
                talkOff("Hands-free stopped: couldn't get the microphone back (\(error.localizedDescription)). Open the app and tap the mic.")
            }
        }
    }

    // ---------- lock screen ----------

    private func nowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: "Qwenzy hands-free",
            MPMediaItemPropertyArtist: current,
        ]
    }

    private func setUpRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.toggleTalk() }
            return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.talk == true { self?.talkOff("Hands-free off.") } }
            return .success
        }
        c.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.talk == false { self?.toggleTalk() } }
            return .success
        }
    }
}
