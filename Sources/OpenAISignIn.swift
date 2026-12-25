// Continue with ChatGPT: OpenAI's own sign-in, which lets an app use the person's ChatGPT plan.
// OpenAI's guide: https://developers.openai.com/siwc/token-sharing-open-source
import AuthenticationServices
import CryptoKit
import Foundation
import Network
import Security
import UIKit

// MARK: - Pure parts, tested

enum SignIn {
    static let path = "/auth/callback"
    static let planScope = "chatgpt.tokens.use.direct"

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func data(base64URL text: String) -> Data? {
        var plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while plain.count % 4 != 0 { plain += "=" }
        return Data(base64Encoded: plain)
    }

    static func random() -> String {
        base64URL(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func form(_ fields: [(String, String)]) -> String {
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.map { name, value in
            name + "=" + (value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")
        }.joined(separator: "&")
    }

    /// The values the browser brought back, or nil if this request isn't the answer to our own sign-in.
    static func callback(requestLine: String, state: String, path: String = SignIn.path) -> [String: String]? {
        let words = requestLine.split(separator: " ")
        guard words.count >= 2, words[0] == "GET",
              let parts = URLComponents(string: "http://127.0.0.1" + words[1]), parts.path == path else { return nil }
        var values: [String: String] = [:]
        for item in parts.queryItems ?? [] { values[item.name] = item.value ?? "" }
        return values["state"] == state ? values : nil
    }

    /// An RSA public key in the layout Apple's Security framework reads (PKCS #1).
    static func rsaKey(modulus: Data, exponent: Data) -> Data {
        func block(_ tag: UInt8, _ body: Data) -> Data {
            var length = Data()
            if body.count < 128 {
                length.append(UInt8(body.count))
            } else {
                var count = body.count
                var bytes: [UInt8] = []
                while count > 0 { bytes.insert(UInt8(count & 0xFF), at: 0); count >>= 8 }
                length.append(0x80 | UInt8(bytes.count))
                length.append(contentsOf: bytes)
            }
            return Data([tag]) + length + body
        }
        func number(_ value: Data) -> Data {
            // A leading zero keeps a number with its top bit set from reading as negative.
            block(0x02, (value.first ?? 0) >= 0x80 ? Data([0]) + value : value)
        }
        return block(0x30, number(modulus) + number(exponent))
    }

    /// Checks who the ID token is for. Its signature is checked separately.
    static func subject(claims: [String: Any], clientID: String, nonce: String, now: Date = Date()) -> String? {
        let audience = claims["aud"] as? [String] ?? [claims["aud"] as? String ?? ""]
        guard claims["iss"] as? String == "https://auth.openai.com", audience.contains(clientID),
              claims["nonce"] as? String == nonce,
              let ends = claims["exp"] as? Double, ends > now.timeIntervalSince1970 - 5,
              let subject = claims["sub"] as? String, !subject.isEmpty else { return nil }
        return subject
    }
}

// MARK: - The one-time listener the browser returns to

/// The sign-in page sends the browser back to this address on the iPhone itself. It accepts one answer, then closes.
final class Loopback: @unchecked Sendable {
    private let queue = DispatchQueue(label: "roamie.sign-in") // everything below is only touched here
    private let listener: NWListener
    private let state: String
    private let path: String
    private var starting: CheckedContinuation<UInt16, Error>?
    private var waiting: CheckedContinuation<[String: String], Error>?
    private var result: Result<[String: String], Error>?

    init(state: String, path: String = SignIn.path) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        self.state = state
        self.path = path
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.starting = continuation
                self.listener.stateUpdateHandler = { [weak self] now in
                    guard let self else { return }
                    switch now {
                    case .ready:
                        self.starting?.resume(returning: self.listener.port?.rawValue ?? 0)
                        self.starting = nil
                    case .failed(let error):
                        self.starting?.resume(throwing: error)
                        self.starting = nil
                        self.finish(.failure(error))
                    case .cancelled:
                        self.starting?.resume(throwing: CancellationError())
                        self.starting = nil
                    default: break
                    }
                }
                self.listener.newConnectionHandler = { [weak self] connection in
                    guard let self else { return }
                    connection.start(queue: self.queue)
                    self.read(connection, soFar: Data())
                }
                self.listener.start(queue: self.queue)
            }
        }
    }

    func callback() async throws -> [String: String] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if let result = self.result { continuation.resume(with: result) } else { self.waiting = continuation }
            }
        }
    }

    func stop() {
        queue.async {
            self.finish(.failure(CancellationError()))
            self.listener.cancel()
        }
    }

    private func finish(_ value: Result<[String: String], Error>) {
        guard result == nil else { return }
        result = value
        waiting?.resume(with: value)
        waiting = nil
    }

    private func read(_ connection: NWConnection, soFar: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, ended, error in
            guard let self else { return connection.cancel() }
            let all = soFar + (data ?? Data())
            let text = String(decoding: all, as: UTF8.self)
            guard text.contains("\r\n\r\n") else {
                if ended || error != nil || all.count > 32768 { connection.cancel() } else { self.read(connection, soFar: all) }
                return
            }
            let line = text.components(separatedBy: "\r\n").first ?? ""
            let values = SignIn.callback(requestLine: line, state: self.state, path: self.path)
            let page = values == nil ? "Nothing here." : "All done. You can go back to Roamie."
            let head = "HTTP/1.1 \(values == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: text/plain; charset=utf-8\r\n"
            let reply = head + "Content-Length: \(page.utf8.count)\r\nConnection: close\r\n\r\n" + page
            connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in
                connection.cancel()
                self.queue.async { if let values { self.finish(.success(values)) } }
            })
        }
    }
}

// MARK: - The account

struct ChatGPTLogin: Codable, Equatable {
    var hostID: String?       // this iPhone, as a random id
    var clientID: String?     // what OpenAI issued for this account; kept after signing out
    var subject: String?
    var email: String?
    var idToken: String?
    var accessToken: String?
    var refreshToken: String?
    var expiresAt: Date?
    var scopes: [String] = []
}

@MainActor
final class ChatGPTAccount: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = ChatGPTAccount()
    static let usagePage = URL(string: "https://chatgpt.com/settings/usage")!

    @Published private(set) var login = ChatGPTLogin()
    private var refreshing: Task<String, Error>?
    private var browser: ASWebAuthenticationSession?
    private static let account = "chatgpt"
    private static let resource = "https://api.openai.com/v1"
    private static let base = "https://auth.openai.com/api/accounts"

    private override init() {
        super.init()
        load()
    }

    /// Reads again if nothing is loaded: just after a restart the Keychain stays shut until the first unlock.
    func load() {
        guard login.refreshToken == nil, let data = Keychain.read(Self.account),
              let saved = try? JSONDecoder().decode(ChatGPTLogin.self, from: data), saved != login else { return }
        login = saved
    }

    var isSignedIn: Bool { login.refreshToken != nil }
    var mayUsePlan: Bool { isSignedIn && login.scopes.contains(SignIn.planScope) }

    private func save(_ new: ChatGPTLogin) {
        login = new
        Keychain.write(try? JSONEncoder().encode(new), Self.account)
    }

    func signIn(anotherAccount: Bool = false) async throws {
        load()
        var next = login
        if next.hostID == nil {
            next.hostID = "urn:uuid:" + UUID().uuidString.lowercased()
            save(next)
        }
        let known = anotherAccount ? nil : next.clientID
        let state = SignIn.random(), nonce = SignIn.random(), verifier = SignIn.random()
        let loopback = try Loopback(state: state)
        defer { loopback.stop(); browser = nil }
        let port = try await loopback.start()
        let redirect = "http://127.0.0.1:\(port)\(SignIn.path)"

        var fields: [(String, String)] = [
            ("client_id", known ?? "dynamic_agent_client"), ("ext_agent_host_id", next.hostID ?? ""),
            ("response_type", "code"), ("redirect_uri", redirect),
            ("scope", "openid profile email offline_access resource.invoke \(SignIn.planScope)"),
            ("resource", Self.resource), ("state", state), ("nonce", nonce),
            ("code_challenge_method", "S256"), ("code_challenge", SignIn.challenge(for: verifier)),
        ]
        if known == nil { fields.append(("agent_name_hint", "Roamie Pocket")) }
        if known != nil, let hint = next.idToken { fields.append(("id_token_hint", hint)) }
        guard let url = URL(string: "\(Self.base)/authorize?" + SignIn.form(fields)) else {
            throw BrainError.message("Couldn't open the ChatGPT sign-in page.")
        }

        // The answer comes back through the listener. This callback only matters when the page is closed early.
        let session = ASWebAuthenticationSession(url: url, callback: .customScheme("roamie")) { @Sendable _, _ in loopback.stop() }
        session.presentationContextProvider = self
        browser = session
        guard session.start() else { throw BrainError.message("Couldn't open the ChatGPT sign-in page.") }
        let back: [String: String]
        do {
            back = try await loopback.callback()
        } catch is CancellationError {
            throw BrainError.message("Sign-in was closed before it finished.")
        }
        session.cancel()

        if let error = back["error"] {
            throw BrainError.message(error == "access_denied" ? "ChatGPT access wasn't allowed, so nothing was connected." : "ChatGPT sign-in failed: \(error)")
        }
        let issued = back["client_id"] ?? known ?? ""
        guard let code = back["code"], !code.isEmpty, !issued.isEmpty, issued != "dynamic_agent_client", known == nil || known == issued else {
            throw BrainError.message("ChatGPT sign-in came back incomplete. Try again.")
        }

        let (status, tokens) = try await Self.post("\(Self.base)/oauth/token", [
            ("grant_type", "authorization_code"), ("client_id", issued), ("code", code),
            ("code_verifier", verifier), ("redirect_uri", redirect), ("resource", Self.resource),
        ])
        guard status == 200, let idToken = tokens["id_token"] as? String else {
            throw BrainError.message("ChatGPT sign-in failed (\(Self.errorCode(tokens) ?? "error \(status)")). Try again.")
        }
        let claims = try await Self.verified(idToken)
        guard let subject = SignIn.subject(claims: claims, clientID: issued, nonce: nonce), known == nil || next.subject == nil || next.subject == subject else {
            throw BrainError.message("That sign-in didn't match this account, so I didn't keep it.")
        }
        next.clientID = issued
        next.subject = subject
        next.email = claims["email"] as? String
        next.idToken = idToken
        next.scopes = []
        Self.take(tokens, into: &next)
        save(next)
        guard mayUsePlan else {
            throw BrainError.message("You're signed in, but using your ChatGPT plan wasn't allowed. Sign in again and allow it, or use an OpenAI key.")
        }
    }

    /// A token that works now. Refresh tokens are single use, so two requests share one refresh.
    func accessToken() async throws -> String {
        load()
        guard mayUsePlan else { throw BrainError.message("Sign in with ChatGPT in Settings first.") }
        if let token = login.accessToken, let ends = login.expiresAt, ends > Date().addingTimeInterval(120) { return token }
        if let refreshing { return try await refreshing.value }
        let task = Task { try await self.refresh() }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    private func refresh() async throws -> String {
        let before = login
        let (status, tokens) = try await Self.post("\(Self.base)/oauth/token", [
            ("grant_type", "refresh_token"), ("client_id", before.clientID ?? ""),
            ("refresh_token", before.refreshToken ?? ""), ("resource", Self.resource),
        ])
        // Signed out while this was on its way: don't bring the account back.
        guard login.refreshToken == before.refreshToken else { throw BrainError.message("ChatGPT was signed out.") }
        guard status == 200, let token = tokens["access_token"] as? String else {
            let ended = ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"]
            if ended.contains(Self.errorCode(tokens) ?? "") {
                clearTokens()
                throw BrainError.message("Your ChatGPT sign-in has ended. Sign in again in Settings.")
            }
            throw BrainError.message("ChatGPT couldn't renew the sign-in just now. Try again soon.")
        }
        var next = login
        Self.take(tokens, into: &next)
        save(next)
        return token
    }

    /// Returns false when OpenAI couldn't be told, so the person can disconnect Roamie on ChatGPT's side.
    func signOut(forget: Bool = false) async -> Bool {
        load()
        let old = login
        if forget {
            login = ChatGPTLogin()
            Keychain.write(nil, Self.account)
        } else {
            clearTokens()
        }
        guard let token = old.refreshToken, let client = old.clientID else { return true }
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(attempt)) }
            let reply = try? await Self.post("\(Self.base)/oauth/revoke", [
                ("token", token), ("token_type_hint", "refresh_token"), ("client_id", client),
            ])
            if let reply, reply.0 < 500 { return reply.0 == 200 }
        }
        return false
    }

    private func clearTokens() {
        var next = login
        next.idToken = nil
        next.accessToken = nil
        next.refreshToken = nil
        next.expiresAt = nil
        next.scopes = []
        save(next)
    }

    /// The models this ChatGPT account may use, in OpenAI's order.
    func models() async throws -> [(id: String, name: String)] {
        var request = URLRequest(url: URL(string: "\(Self.resource)/models")!, timeoutInterval: 30)
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let list = json["models"] as? [[String: Any]] ?? []
        return list.filter { $0["visibility"] as? String == "list" }.compactMap { model in
            guard let id = model["slug"] as? String else { return nil }
            return (id: id, name: model["display_name"] as? String ?? id)
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first ?? ASPresentationAnchor()
    }

    // MARK: Helpers

    private static func take(_ tokens: [String: Any], into login: inout ChatGPTLogin) {
        login.accessToken = tokens["access_token"] as? String
        if let fresh = tokens["refresh_token"] as? String { login.refreshToken = fresh }
        login.expiresAt = Date().addingTimeInterval(tokens["expires_in"] as? Double ?? 3600)
        if let scope = tokens["scope"] as? String { login.scopes = scope.split(separator: " ").map(String.init) }
    }

    private static func errorCode(_ json: [String: Any]) -> String? {
        json["error"] as? String ?? (json["error"] as? [String: Any])?["code"] as? String
    }

    private static func post(_ address: String, _ fields: [(String, String)]) async throws -> (Int, [String: Any]) {
        var request = URLRequest(url: URL(string: address)!, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(SignIn.form(fields).utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, json)
    }

    /// The token's contents, only if OpenAI really signed it.
    private static func verified(_ token: String) async throws -> [String: Any] {
        func object(_ data: Data?) -> [String: Any] {
            data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
        }
        let parts = token.split(separator: ".").map(String.init)
        let bad = BrainError.message("I couldn't confirm that sign-in came from OpenAI, so I didn't keep it.")
        guard parts.count == 3, let signature = SignIn.data(base64URL: parts[2]) else { throw bad }
        let header = object(SignIn.data(base64URL: parts[0]))
        guard header["alg"] as? String == "RS256", let id = header["kid"] as? String else { throw bad }

        let (data, _) = try await URLSession.shared.data(from: URL(string: "https://auth.openai.com/.well-known/jwks.json")!)
        let keys = object(data)["keys"] as? [[String: Any]] ?? []
        guard let match = keys.first(where: { $0["kid"] as? String == id && $0["kty"] as? String == "RSA" }),
              let modulus = SignIn.data(base64URL: match["n"] as? String ?? ""), !modulus.isEmpty,
              let exponent = SignIn.data(base64URL: match["e"] as? String ?? ""), !exponent.isEmpty else { throw bad }
        let kind = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
        let signed = Data((parts[0] + "." + parts[1]).utf8)
        guard let key = SecKeyCreateWithData(SignIn.rsaKey(modulus: modulus, exponent: exponent) as CFData, kind, nil),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, signed as CFData, signature as CFData, nil) else { throw bad }
        return object(SignIn.data(base64URL: parts[1]))
    }
}
