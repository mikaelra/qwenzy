import CryptoKit
import Foundation
import Security

// Starting and stopping the Hetzner server from the phone, without the PC. Same settings as bin/qwenzy.py.

enum Q {
    static let server = "qwen4"
    static let serverType = "ccx43"
    static let location = "hel1"
    static let image = "ubuntu-24.04"
    static let volume = "qwen-data"
    static let volumeGB = 50
    static let sshKeyName = "qwen4-hetzner"
    static let model = "hf.co/satellitedown/Qwen4-35B-A3B-Abliterated-GGUF:Q4_K_M"
    static let ctx = 32768
    /// Where a phone-started server gets the phone page's code: this app's own repo and commit (set by CI).
    static var repo: String { info("QwenzyRepo", "mikaelra/qwenzy") }
    static var ref: String { info("QwenzyRef", "main") }

    private static func info(_ key: String, _ fallback: String) -> String {
        let v = Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
        return v.isEmpty || v.hasPrefix("$(") ? fallback : v
    }

    static func host(ip: String) -> String { ip.replacingOccurrences(of: ".", with: "-") + ".sslip.io" }
}

// ---------- Keychain ----------

enum Keychain {
    private static let service = "qwenzy"

    static func set(_ data: Data, _ account: String) {
        delete(account)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecValueData as String: data,
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        SecItemAdd(q as CFDictionary, nil)
    }

    static func get(_ account: String) -> Data? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    static func delete(_ account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}

/// The Hetzner API key and the chat disk's key: what lets the phone run servers. Same as the PC's
/// ~/.config/qwenzy/hcloud-token and ~/.config/qwen-web/volume.key.
struct HetznerKeys {
    let token: String
    let diskKey: Data

    static func load() -> HetznerKeys? {
        guard let t = Keychain.get("hcloud-token"), let token = String(data: t, encoding: .utf8),
              let disk = Keychain.get("disk-key") else { return nil }
        return HetznerKeys(token: token, diskKey: disk)
    }

    func save() {
        Keychain.set(Data(token.utf8), "hcloud-token")
        Keychain.set(diskKey, "disk-key")
    }

    static func remove() {
        for k in ["hcloud-token", "disk-key", "boot", "ssh-key"] { Keychain.delete(k) }
    }

    /// The QR from `qwen-web phone-setup`: "qwenzy-setup:" + base64url(JSON {"hcloud": token, "disk": base64 key}).
    init?(setupCode: String) {
        let prefix = "qwenzy-setup:"
        guard setupCode.hasPrefix(prefix) else { return nil }
        var b = String(setupCode.dropFirst(prefix.count)).replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        guard let d = Data(base64Encoded: b),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: String],
              let token = obj["hcloud"], let disk = obj["disk"].flatMap({ Data(base64Encoded: $0) }) else { return nil }
        self.init(token: token, diskKey: disk)
    }

    init(token: String, diskKey: Data) {
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        self.diskKey = diskKey
    }

    /// The app's login on the server (web/app.py owner_ok); the PC writes its hash there too (qwen-web deploy).
    var ownerKey: String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("qwenzy owner".utf8), using: SymmetricKey(data: Data(token.utf8)))
        return Data(mac).map { String(format: "%02x", $0) }.joined()
    }
}

// ---------- Hetzner API ----------

struct HServer: Decodable, Equatable {
    struct Net: Decodable, Equatable { struct V4: Decodable, Equatable { let ip: String }; let ipv4: V4 }
    let id: Int
    let status: String
    let created: String
    let public_net: Net
    var ip: String { public_net.ipv4.ip }
}

struct HetznerError: LocalizedError {
    let message: String
    let code: String
    var errorDescription: String? {
        switch code {
        case "unauthorized": return "Hetzner didn't accept the API key. Make a new one (Read & Write) and set it up again."
        case "token_readonly": return "The Hetzner API key is read-only. Make one with Read & Write access."
        case "resource_limit_exceeded", "limit_exceeded":
            return "Hetzner says your account limit is reached (\(message)). New accounts can ask Hetzner to raise it."
        case "resource_unavailable": return "Hetzner has no \(Q.serverType) free in \(Q.location) right now. Try again later."
        default: return "Hetzner: \(message)"
        }
    }
}

final class Hetzner: @unchecked Sendable {
    let token: String
    init(token: String) { self.token = token }

    private func call(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> Data {
        var r = URLRequest(url: URL(string: "https://api.hetzner.cloud/v1" + path)!)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (d, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if !(200..<300).contains(code) {
            let err = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["error"] as? [String: Any]
            throw HetznerError(message: err?["message"] as? String ?? "HTTP \(code)", code: err?["code"] as? String ?? "")
        }
        return d
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await call("GET", path))
    }

    func server() async throws -> HServer? {
        struct L: Decodable { let servers: [HServer] }
        let l: L = try await get("/servers?name=\(Q.server)")
        return l.servers.first
    }

    /// Gross price per started hour, as Hetzner bills it.
    func hourlyPrice() async throws -> Double {
        struct PH: Decodable { let gross: String }
        struct P: Decodable { let location: String; let price_hourly: PH }
        struct T: Decodable { let prices: [P] }
        struct L: Decodable { let server_types: [T] }
        let l: L = try await get("/server_types?name=\(Q.serverType)")
        guard let p = l.server_types.first?.prices.first(where: { $0.location == Q.location }),
              let v = Double(p.price_hourly.gross) else { throw HetznerError(message: "no price for \(Q.serverType)", code: "") }
        return v
    }

    func volumeID() async throws -> Int? {
        struct V: Decodable { let id: Int }
        struct L: Decodable { let volumes: [V] }
        let l: L = try await get("/volumes?name=\(Q.volume)")
        return l.volumes.first?.id
    }

    func createVolume() async throws -> Int {
        struct V: Decodable { let id: Int }
        struct R: Decodable { let volume: V }
        let d = try await call("POST", "/volumes", ["name": Q.volume, "size": Q.volumeGB, "location": Q.location,
                                                    "automount": false])
        return try JSONDecoder().decode(R.self, from: d).volume.id
    }

    /// The public SSH key the server lets in. The project's key from the PC if there is one (so the PC can still log
    /// in); otherwise the phone makes one, so Hetzner doesn't mail out a root password.
    func sshPublicKey() async throws -> String {
        struct K: Decodable { let public_key: String }
        struct L: Decodable { let ssh_keys: [K] }
        let l: L = try await get("/ssh_keys?name=\(Q.sshKeyName)")
        if let k = l.ssh_keys.first {   // Hetzner keeps the key as it was uploaded, often with a line break at the end
            return k.public_key.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let priv: Curve25519.Signing.PrivateKey
        if let raw = Keychain.get("ssh-key"), let k = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) {
            priv = k
        } else {
            priv = Curve25519.Signing.PrivateKey()
            Keychain.set(priv.rawRepresentation, "ssh-key")
        }
        func field(_ d: Data) -> Data { var n = UInt32(d.count).bigEndian; return Data(bytes: &n, count: 4) + d }
        let blob = field(Data("ssh-ed25519".utf8)) + field(priv.publicKey.rawRepresentation)
        let pub = "ssh-ed25519 " + blob.base64EncodedString() + " qwenzy-iphone"
        _ = try await call("POST", "/ssh_keys", ["name": Q.sshKeyName, "public_key": pub])
        return pub
    }

    func createServer(userData: String, volume: Int) async throws -> HServer {
        struct R: Decodable { let server: HServer }
        let d = try await call("POST", "/servers", [
            "name": Q.server, "server_type": Q.serverType, "location": Q.location, "image": Q.image,
            "ssh_keys": [Q.sshKeyName], "user_data": userData, "volumes": [volume], "automount": false])
        return try JSONDecoder().decode(R.self, from: d).server
    }

    func delete(_ id: Int) async throws {
        _ = try await call("DELETE", "/servers/\(id)")
    }
}

// ---------- hand-over to a phone-started server (web/boot.py) ----------

enum Boot {
    struct Pending: Codable {
        let serverID: Int
        let secret: Data
    }

    static func savePending(_ p: Pending) { if let d = try? JSONEncoder().encode(p) { Keychain.set(d, "boot") } }
    static func pending() -> Pending? { Keychain.get("boot").flatMap { try? JSONDecoder().decode(Pending.self, from: $0) } }
    static func clearPending() { Keychain.delete("boot") }

    /// The server's cloud-init, from the same commit as the phone page code it will fetch.
    static func userData(sshKey: String, secret: Data) async throws -> String {
        let url = URL(string: "https://raw.githubusercontent.com/\(Q.repo)/\(Q.ref)/cloud-init.yaml")!
        let (d, resp) = try await URLSession.shared.data(from: url)
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let t = String(data: d, encoding: .utf8) else {
            throw HetznerError(message: "couldn't get cloud-init.yaml for \(Q.repo)@\(Q.ref.prefix(7)) from GitHub", code: "")
        }
        let boot = try JSONSerialization.data(withJSONObject: ["secret": hex(secret), "repo": Q.repo, "ref": Q.ref])
        return t.replacingOccurrences(of: "__SSH_PUBLIC_KEY__", with: sshKey)
            .replacingOccurrences(of: "__MODEL__", with: Q.model)
            .replacingOccurrences(of: "__BOOT__", with: String(data: boot, encoding: .utf8)!)
    }

    enum Result { case notYet, done }

    /// One try: if the server is listening, check it's really ours, then send the keys encrypted to it.
    static func handOver(ip: String, secret: Data, payload: [String: Any]) async throws -> Result {
        let url = URL(string: "http://\(Q.host(ip: ip)):8000/boot")!
        var get = URLRequest(url: url)
        get.timeoutInterval = 8
        guard let res = try? await URLSession.shared.data(for: get),
              (res.1 as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: res.0) as? [String: Any],
              let pub = (obj["pub"] as? String).flatMap({ Data(base64Encoded: $0) }),
              let proof = (obj["proof"] as? String).flatMap({ Data(base64Encoded: $0) }) else { return .notYet }
        if obj["done"] as? Bool == true { return .done }
        // the server proves it knows the one-time value we gave only to it (through Hetzner)
        let want = HMAC<SHA256>.authenticationCode(for: Data("qwenzy-boot-server".utf8) + pub, using: SymmetricKey(data: secret))
        guard Data(want) == proof else {
            throw HetznerError(message: "the server at \(ip) couldn't prove it's yours; not sending it the keys", code: "")
        }
        let me = Curve25519.KeyAgreement.PrivateKey()
        let shared = try me.sharedSecretFromKeyAgreement(with: Curve25519.KeyAgreement.PublicKey(rawRepresentation: pub))
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: secret, sharedInfo: Data("qwenzy-boot".utf8),
                                                 outputByteCount: 32)
        let box = try ChaChaPoly.seal(try JSONSerialization.data(withJSONObject: payload), using: key, authenticating: pub)
        var post = URLRequest(url: url)
        post.httpMethod = "POST"
        post.timeoutInterval = 120
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        post.httpBody = try JSONSerialization.data(withJSONObject: [
            "pub": me.publicKey.rawRepresentation.base64EncodedString(), "box": box.combined.base64EncodedString()])
        let (rd, rresp) = try await URLSession.shared.data(for: post)
        let code = (rresp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 200 || code == 409 { return .done }
        let msg = ((try? JSONSerialization.jsonObject(with: rd)) as? [String: Any])?["error"] as? String ?? "HTTP \(code)"
        throw HetznerError(message: "setting up the server failed: \(msg)", code: "")
    }

    static func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

    static func random(_ n: Int) -> Data {
        var d = Data(count: n)
        _ = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, n, $0.baseAddress!) }
        return d
    }
}
