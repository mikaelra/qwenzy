import AVFoundation
import CryptoKit
import Foundation
import UIKit
import UserNotifications

/// Starting and stopping the Hetzner server from the phone (see Hetzner.swift and web/boot.py).
extension AppModel {
    func refreshHetzner() async {
        guard let keys = HetznerKeys.load() else {
            hasHetzner = false
            hServer = nil
            return
        }
        hasHetzner = true
        let h = Hetzner(token: keys.token)
        do {
            if hPrice == nil { hPrice = try await h.hourlyPrice() }
            let s = try await h.server()
            if s != hServer { hServer = s }
            scheduleBillWarnings()
        } catch {
            if startStep == nil { hError = error.localizedDescription }
        }
        billTick()
    }

    /// Hetzner key + disk key from the PC (`qwen-web phone-setup`).
    func importSetup(_ code: String) async {
        guard let keys = HetznerKeys(setupCode: code) else {
            status = "That QR isn't a Qwenzy setup code. On your PC run: qwen-web phone-setup"
            return
        }
        busy = true
        defer { busy = false }
        do {
            _ = try await Hetzner(token: keys.token).hourlyPrice()     // checks the key works
            keys.save()
            status = "Hetzner is set up on this phone."
            await refreshHetzner()
        } catch {
            status = error.localizedDescription
        }
    }

    /// No PC: just a Hetzner key. The phone then makes the chat disk's key, so this only works before there's a disk.
    func setUpWithoutPC(token: String) async {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        busy = true
        defer { busy = false }
        do {
            let h = Hetzner(token: t)
            _ = try await h.hourlyPrice()
            if try await h.volumeID() != nil {
                status = "You already have a chat disk, and its key is on your PC. Run qwen-web phone-setup there and scan that QR instead."
                return
            }
            HetznerKeys(token: t, diskKey: Boot.random(64)).save()
            status = "Hetzner is set up on this phone. Keep this phone's disk key safe: the chat disk can't be opened without it."
            await refreshHetzner()
        } catch {
            status = error.localizedDescription
        }
    }

    func removeHetzner() {
        HetznerKeys.remove()
        hasHetzner = false
        hServer = nil
        hPrice = nil
        cancelBillWarnings()
    }

    /// A server this phone created but hasn't finished handing the keys to (e.g. the app was closed meanwhile).
    var startUnfinished: Bool {
        guard let s = hServer, let p = Boot.pending() else { return false }
        return p.serverID == s.id
    }

    func startServer() {
        guard hTask == nil, let keys = HetznerKeys.load() else { return }
        hError = ""
        hTask = Task {
            await runStart(keys)
            hTask = nil
        }
    }

    private func runStart(_ keys: HetznerKeys) async {
        let h = Hetzner(token: keys.token)
        KeepAwake.shared.start()            // so the start carries on with the phone locked
        defer { KeepAwake.shared.stop() }
        do {
            if hPrice == nil { hPrice = try await h.hourlyPrice() }
            var secret: Data
            let s: HServer
            if let running = try await h.server() {
                guard let p = Boot.pending(), p.serverID == running.id else {
                    startStep = "Connecting…"           // already running and set up (maybe by the PC)
                    await open(running, waitMinutes: 1)
                    return
                }
                s = running
                secret = p.secret
            } else {
                requestNotifications()
                startStep = "Creating the server…"
                let sshKey = try await h.sshPublicKey()
                let vol: Int
                if let v = try await h.volumeID() {
                    vol = v
                } else {
                    startStep = "Creating your chat disk…"
                    vol = try await h.createVolume()
                }
                secret = Boot.random(32)
                let userData = try await Boot.userData(sshKey: sshKey, secret: secret)
                s = try await h.createServer(userData: userData, volume: vol)
                Boot.savePending(Boot.Pending(serverID: s.id, secret: secret))
                hServer = s
                scheduleBillWarnings()
            }
            startStep = "The server is booting (about 2–3 minutes)…"
            let link = Boot.random(32).base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            let payload: [String: Any] = [
                "disk_key": keys.diskKey.base64EncodedString(), "hcloud_token": keys.token, "link_token": link,
                "owner_key_sha": SHA256.hash(data: Data(keys.ownerKey.utf8)).map { String(format: "%02x", $0) }.joined(),
                "host": Q.host(ip: s.ip), "created": s.created, "price_hourly": hPrice ?? 0, "model": Q.model, "ctx": Q.ctx,
            ]
            // Counted from when the server was made, so coming back to the app doesn't restart the clock.
            let deadline = (AppModel.date(s.created) ?? Date()).addingTimeInterval(15 * 60)
            while try await Boot.handOver(ip: s.ip, secret: secret, payload: payload) == .notYet {
                if Date() > deadline {
                    throw HetznerError(message: "the server didn't get ready in 15 minutes. Tap Delete now so it isn't billed, and try again.", code: "")
                }
                try await Task.sleep(for: .seconds(4))
            }
            Boot.clearPending()
            startStep = "Chat disk unlocked. Installing the chat page (about 3 minutes)…"
            await open(s, waitMinutes: 12, notify: true)
        } catch {
            if Task.isCancelled { return }     // Stop was tapped; it shows its own progress
            startStep = nil
            hError = error.localizedDescription
        }
    }

    /// Log in to the running server with the owner key and open the chat.
    func open(_ s: HServer, waitMinutes: Double, notify: Bool = false) async {
        guard let keys = HetznerKeys.load() else { return }
        let host = Q.host(ip: s.ip)
        let srv = Server(host: host)
        let deadline = Date().addingTimeInterval(waitMinutes * 60)
        while true {
            do {
                try await srv.login(owner: keys.ownerKey)
                break
            } catch {
                if Date() > deadline {
                    startStep = nil
                    hError = "Couldn't log in to the server: \(error.localizedDescription)"
                    return
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
        startStep = nil
        server = srv
        UserDefaults.standard.set(host, forKey: "host")
        KeepAwake.shared.stop()             // the chat sets up its own audio
        await connect()
        if notify && screen == .chat && UIApplication.shared.applicationState != .active { notifyReady() }
    }

    /// "Qwen is ready" right away, for when the start finished with the app in the background or the phone locked.
    func notifyReady() {
        let c = UNMutableNotificationContent()
        c.title = "Qwen is ready"
        c.body = "The server is up. Open Qwenzy to chat."
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "ready", content: c, trigger: nil))
    }

    func openRunning() {
        guard let s = hServer, hTask == nil else { return }
        if startUnfinished { startServer(); return }
        hTask = Task {
            startStep = "Connecting…"
            await open(s, waitMinutes: 1)
            hTask = nil
        }
    }

    /// The normal stop goes through the server, like End: it saves, locks the chat disk and deletes itself.
    /// `force` deletes it straight through Hetzner (when the server can't be reached).
    func stopServer(force: Bool) async {
        guard let keys = HetznerKeys.load(), let s = hServer else { return }
        hTask?.cancel()
        hTask = nil
        hError = ""
        startStep = "Stopping…"
        do {
            if force {
                try await Hetzner(token: keys.token).delete(s.id)
            } else {
                let srv = Server(host: Q.host(ip: s.ip))
                try await srv.login(owner: keys.ownerKey)
                try await srv.end()
            }
        } catch {
            startStep = nil
            hError = force ? error.localizedDescription
                : "Couldn't reach the server to lock the chat disk (\(error.localizedDescription)). Use Delete now: the chats on the disk stay, it's just not closed cleanly."
            return
        }
        talkOff(nil)
        Boot.clearPending()
        for _ in 0..<60 {
            await refreshHetzner()
            if hServer == nil { break }
            try? await Task.sleep(for: .seconds(5))
        }
        startStep = nil
        cancelBillWarnings()
    }

    // ---------- 10-minute warnings that arrive even when the app isn't open ----------

    private static let billIDs = (1...24).map { "bill-\($0)" }

    func requestNotifications() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func cancelBillWarnings() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: Self.billIDs)
    }

    /// One notification 10 minutes before each billed hour ends, for the next 24 hours of this server.
    func scheduleBillWarnings() {
        let center = UNUserNotificationCenter.current()
        guard let s = hServer, let created = Self.date(s.created) else { cancelBillWarnings(); return }
        center.removePendingNotificationRequests(withIdentifiers: Self.billIDs)
        let price = hPrice.map { String(format: " (+€%.2f)", $0) } ?? ""
        for h in 1...24 {
            let wait = created.addingTimeInterval(Double(h) * 3600 - 600).timeIntervalSinceNow
            guard wait > 1 else { continue }
            let c = UNMutableNotificationContent()
            c.title = "Qwen server: 10 minutes left of hour \(h)"
            c.body = "Stop it before then, or hour \(h + 1) starts\(price)."
            c.sound = .default
            center.add(UNNotificationRequest(identifier: "bill-\(h)", content: c,
                                             trigger: UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)))
        }
    }

    static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    /// "Running 0h 23m · billed 1 h ≈ €0.47"
    var hRunning: String {
        guard let s = hServer, let created = Self.date(s.created) else { return "" }
        let secs = Date().timeIntervalSince(created)
        let hours = max(1, Int(ceil(secs / 3600)))
        let cost = hPrice.map { String(format: " ≈ €%.2f", Double(hours) * $0) } ?? ""
        return String(format: "Running %dh %02dm · billed %d h", Int(secs) / 3600, (Int(secs) / 60) % 60, hours) + cost
    }
}

/// Plays silence (mixed with other audio, so music keeps playing) while a server starts. iOS lets an app with the
/// background audio mode keep running as long as it plays, so the start and the "ready" notification still happen
/// with the phone locked. Stopped as soon as the chat opens or the start ends.
@MainActor
final class KeepAwake {
    static let shared = KeepAwake()
    private var player: AVAudioPlayer?

    func start() {
        guard player == nil else { return }
        let silence = Audio.wav([Float](repeating: 0, count: 16000))     // one second, looped
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            let p = try AVAudioPlayer(data: silence)
            p.numberOfLoops = -1
            p.volume = 0
            p.play()
            player = p
        } catch {
            player = nil
        }
    }

    func stop() {
        guard let p = player else { return }
        p.stop()
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }
}
