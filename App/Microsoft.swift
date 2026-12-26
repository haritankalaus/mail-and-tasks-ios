import AuthenticationServices
import CryptoKit
import UIKit
import MailCore

/// Signs in on Microsoft's own page. The app never sees the Microsoft password.
@MainActor
final class Microsoft: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = Microsoft()
    // The form Microsoft documents for iOS apps. It stays the same even if signing changes the bundle ID.
    static let scheme = "msauth.app.mailtasks.ios"
    static let redirect = scheme + "://auth"

    private let scope = "openid profile offline_access https://outlook.office.com/IMAP.AccessAsUser.All"
    private let base = URL(string: "https://login.microsoftonline.com/common/oauth2/v2.0/")!
    private var tokens: [UUID: (value: String, until: Date)] = [:]
    private var session: ASWebAuthenticationSession?

    private struct Answer: Decodable {
        var access_token: String?, refresh_token: String?, id_token: String?, expires_in: Double?
        var error: String?, error_description: String?
    }

    func signIn(_ account: UUID, clientID: String) async throws -> (email: String, refresh: String) {
        guard UUID(uuidString: clientID) != nil else { throw MailError.signIn("The Microsoft app ID should look like 1a2b3c4d-1234-1234-1234-123456789abc.") }
        let verifier = random(), state = random()
        let challenge = encode(Data(SHA256.hash(data: Data(verifier.utf8))))
        var url = URLComponents(url: base.appending(path: "authorize"), resolvingAgainstBaseURL: false)!
        url.queryItems = ["client_id": clientID, "response_type": "code", "redirect_uri": Microsoft.redirect, "scope": scope, "state": state,
                          "code_challenge": challenge, "code_challenge_method": "S256", "prompt": "select_account"].map { URLQueryItem(name: $0, value: $1) }
        let page = url.url!
        let back: URL = try await withCheckedThrowingContinuation { c in
            let s = ASWebAuthenticationSession(url: page, callbackURLScheme: Microsoft.scheme) { url, error in
                if let url { c.resume(returning: url) }
                else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { c.resume(throwing: CancellationError()) }
                else { c.resume(throwing: MailError.signIn(error?.localizedDescription ?? "")) }
            }
            s.presentationContextProvider = self
            session = s
            if !s.start() { c.resume(throwing: MailError.signIn("The Microsoft page could not open.")) }
        }
        session = nil
        let items = Dictionary((URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        guard items["state"] == state else { throw MailError.signIn("The answer did not match this sign-in. Try again.") }
        guard let code = items["code"] else { throw MailError.signIn(short(items["error_description"] ?? items["error"])) }
        let a = try await token(["client_id": clientID, "grant_type": "authorization_code", "code": code, "redirect_uri": Microsoft.redirect,
                                 "code_verifier": verifier, "scope": scope])
        guard let refresh = a.refresh_token, let email = a.id_token.flatMap(address) else { throw MailError.signIn("Microsoft did not say which account this is.") }
        keep(a, account)
        return (email, refresh)
    }

    func accessToken(_ account: UUID, refresh: String) async throws -> String {
        if let t = tokens[account], t.until > Date() { return t.value }
        let clientID = UserDefaults.standard.string(forKey: "microsoftAppID")?.trimmingCharacters(in: .whitespaces) ?? ""
        let a = try await token(["client_id": clientID, "grant_type": "refresh_token", "refresh_token": refresh, "scope": scope])
        if let new = a.refresh_token { try? Keychain.save(new, for: account) }
        keep(a, account)
        return a.access_token ?? ""
    }

    private func keep(_ a: Answer, _ account: UUID) {
        if let t = a.access_token { tokens[account] = (t, Date().addingTimeInterval((a.expires_in ?? 3600) - 300)) }
    }

    private func token(_ form: [String: String]) async throws -> Answer {
        var r = URLRequest(url: base.appending(path: "token"))
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        r.httpBody = Data(form.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: safe) ?? "")" }.joined(separator: "&").utf8)
        let (data, _) = try await URLSession.shared.data(for: r)
        let a = try JSONDecoder().decode(Answer.self, from: data)
        if a.error == "invalid_grant" { throw MailError.signIn("Microsoft needs you to sign in again. Remove this account and add it back.") }
        guard a.access_token != nil else { throw MailError.signIn(short(a.error_description ?? a.error)) }
        return a
    }

    private func short(_ s: String?) -> String { s?.split(whereSeparator: \.isNewline).first.map(String.init) ?? "Microsoft gave no reason." }

    private func address(_ idToken: String) -> String? {
        let parts = idToken.split(separator: ".")
        guard parts.count > 1 else { return nil }
        var s = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let d = Data(base64Encoded: s), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return ((j["preferred_username"] ?? j["email"]) as? String)?.lowercased()
    }

    private func random() -> String { encode(Data((0..<32).map { _ in UInt8.random(in: 0...255) })) }
    private func encode(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        }
    }
}
