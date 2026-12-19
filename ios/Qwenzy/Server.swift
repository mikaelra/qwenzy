import Foundation

// Talks to the same API as the phone page (web/app.py). The login cookie the server sets is kept by
// URLSession's cookie store, exactly like a browser would.

struct ChatInfo: Decodable, Hashable, Identifiable {
    let name: String
    let messages: Int
    let updated: String
    var id: String { name }
}

struct ChatList: Decodable {
    let current: String
    let chats: [ChatInfo]
}

struct Message: Identifiable, Equatable {
    let id = UUID()
    let role: String
    var content: String
}

struct Status: Decodable {
    let voice: String
    let error: String
    let qwen: Bool
    let created: String
    let price_hourly: Double
    let ending: Bool
    let local: Bool
}

struct SendEvent: Decodable {
    let type: String
    let delta: String?
    let id: String?
    let ok: Bool?
    let msg: String?
}

enum ServerError: LocalizedError {
    case notLoggedIn
    case linkUsed
    case wrongLink
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .notLoggedIn: return "Not logged in. Scan the QR from qwen-session web."
        case .linkUsed: return "That link was already used by another device. Run qwen-web link --new on your PC and scan again."
        case .wrongLink: return "That link didn't work. Run qwen-session web on your PC for a fresh one."
        case .http(let code, let detail): return detail.isEmpty ? "HTTP \(code)" : detail
        }
    }
}

/// The link the PC shows: https://<host>/#k=<token>
struct PairLink {
    let host: String
    let token: String

    init?(_ text: String) {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https", let host = url.host, !host.isEmpty,
              let frag = url.fragment else { return nil }
        var found: String?
        for part in frag.split(separator: "&") {
            let kv = part.split(separator: "=", maxSplits: 1)
            if kv.count == 2 && kv[0] == "k" { found = String(kv[1]).removingPercentEncoding }
        }
        guard let found, !found.isEmpty else { return nil }
        self.host = host + (url.port.map { ":\($0)" } ?? "")
        self.token = found
    }
}

final class Server: @unchecked Sendable {
    let host: String
    private let base: URL
    private let session: URLSession

    init(host: String) {
        self.host = host
        base = URL(string: "https://\(host)")!
        let c = URLSessionConfiguration.default
        c.httpCookieStorage = .shared
        c.httpCookieAcceptPolicy = .always
        c.httpShouldSetCookies = true
        c.timeoutIntervalForRequest = 120
        c.timeoutIntervalForResource = 1800
        session = URLSession(configuration: c)
    }

    private func request(_ path: String, method: String = "GET", json: [String: Any]? = nil,
                         body: Data? = nil, type: String? = nil) -> URLRequest {
        var r = URLRequest(url: URL(string: path, relativeTo: base)!)
        r.httpMethod = method
        if let json {
            r.httpBody = try? JSONSerialization.data(withJSONObject: json)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if let body {
            r.httpBody = body
            if let type { r.setValue(type, forHTTPHeaderField: "Content-Type") }
        }
        return r
    }

    fileprivate static func check(_ response: URLResponse, _ data: Data) throws {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(code) { return }
        var detail = ""
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            detail = obj["detail"] as? String ?? ""
        }
        if code == 401 { throw detail == "wrong link" ? ServerError.wrongLink : ServerError.notLoggedIn }
        if code == 403 && detail == "used" { throw ServerError.linkUsed }
        throw ServerError.http(code, detail)
    }

    private func data(_ r: URLRequest) async throws -> Data {
        let (d, resp) = try await session.data(for: r)
        try Self.check(resp, d)
        return d
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await data(request(path)))
    }

    func login(token: String) async throws {
        _ = try await data(request("/api/login", method: "POST", json: ["k": token]))
    }

    /// The iPhone app's own login, with the key made from the Hetzner API key (no QR needed).
    func login(owner: String) async throws {
        _ = try await data(request("/api/login", method: "POST", json: ["owner": owner]))
    }

    func chats() async throws -> ChatList { try await get("/api/chats") }

    func chat(_ name: String) async throws -> [Message] {
        let raw: RawChat = try await get("/api/chat/\(escape(name))")
        return raw.messages.map { Message(role: $0.role, content: $0.content) }
    }

    func status() async throws -> Status { try await get("/api/status") }

    func end() async throws { _ = try await data(request("/api/end", method: "POST")) }

    func stt(wav: Data, lang: String) async throws -> String {
        let d = try await data(request("/api/stt?lang=\(lang)", method: "POST", body: wav, type: "audio/wav"))
        let obj = try JSONSerialization.jsonObject(with: d) as? [String: Any]
        return (obj?["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func audio(_ id: String) async throws -> Data { try await data(request("/api/audio/\(id)")) }

    func tts(_ text: String, lang: String) async throws -> Data {
        try await data(request("/api/tts", method: "POST", json: ["text": text, "lang": lang]))
    }

    /// The reply streams back as one JSON event per line: text pieces, audio ids (one per sentence), saved, done.
    func send(chat: String, text: String, lang: String, speak: Bool) -> AsyncThrowingStream<SendEvent, Error> {
        let r = request("/api/chat/\(escape(chat))/send", method: "POST",
                        json: ["text": text, "lang": lang, "speak": speak])
        let session = self.session
        return AsyncThrowingStream { cont in
            let task = Task {
                do {
                    let (bytes, resp) = try await session.bytes(for: r)
                    if let code = (resp as? HTTPURLResponse)?.statusCode, !(200..<300).contains(code) {
                        var d = Data()
                        for try await b in bytes { d.append(b) }
                        try Server.check(resp, d)
                    }
                    for try await line in bytes.lines {
                        guard let d = line.data(using: .utf8), !d.isEmpty,
                              let ev = try? JSONDecoder().decode(SendEvent.self, from: d) else { continue }
                        cont.yield(ev)
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    private func escape(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? s
    }
}

private struct RawMessage: Decodable { let role: String; let content: String }
private struct RawChat: Decodable { let messages: [RawMessage] }
