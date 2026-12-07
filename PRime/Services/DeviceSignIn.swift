import Foundation

/// What PRime signs its requests with. A pasted token is only the access token. Browser sign-in may also
/// give a token that runs out after some hours, with a second one that renews it.
nonisolated struct Credential: Codable, Sendable, Equatable {
    var accessToken: String
    var refreshToken: String?
    var expires: Date?
    /// Names one sign-in, and stays the same while its tokens are renewed.
    var session: String?

    init(_ accessToken: String, refreshToken: String? = nil, expires: Date? = nil, session: String? = nil) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expires = expires
        self.session = session
    }

    /// Run out, or about to.
    var isDue: Bool {
        guard refreshToken != nil, let expires else { return false }
        return expires.timeIntervalSinceNow < 5 * 60
    }

    /// What the snapshot on disk belongs to.
    var cacheKey: String { session ?? accessToken }

    /// As kept in the Keychain: a token on its own stays plain text, as earlier versions wrote it.
    var stored: String {
        guard refreshToken != nil, let data = try? JSONEncoder().encode(self) else { return accessToken }
        return String(decoding: data, as: UTF8.self)
    }

    init(stored: String) {
        // No GitHub token starts with a brace.
        self = stored.hasPrefix("{") ? (try? JSONDecoder().decode(Self.self, from: Data(stored.utf8))) ?? Self(stored)
            : Self(stored)
    }
}

/// Signing in through the browser with GitHub's device flow: PRime shows a short code, the user types it on
/// github.com, and PRime is given a token. No client secret is involved.
nonisolated struct DeviceSignIn: Sendable {
    /// The client ID of the OAuth app that PRime signs in as, with device flow enabled. It is not a secret.
    /// While this is empty, browser sign-in isn't offered.
    static let appClientID = "Ov23li3KAnD1KXbgUnkX"
    static let scopes = "repo read:org project"

    let clientID: String
    let session: URLSession
    /// Waiting between two questions; replaced in tests.
    var pause: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    init(clientID: String = appClientID, configuration: URLSessionConfiguration = .ephemeral) {
        self.clientID = clientID
        session = URLSession(configuration: configuration)
    }

    /// What the user needs to approve the sign-in.
    struct Code: Sendable, Equatable {
        let userCode: String
        let verificationURL: URL
        let deviceCode: String
        let interval: TimeInterval
        let expires: Date
    }

    func requestCode() async throws -> Code {
        nonisolated struct Answer: Decodable {
            let device_code: String?
            let user_code: String?
            let verification_uri: URL?
            let expires_in: Double?
            let interval: Double?
            let error: String?
            let error_description: String?
        }
        let answer: Answer = try await post("https://github.com/login/device/code",
                                            ["client_id": clientID, "scope": Self.scopes])
        guard let device = answer.device_code, let user = answer.user_code, let url = answer.verification_uri else {
            throw Self.failure(answer.error, answer.error_description)
        }
        // Only ever send the user to GitHub itself.
        guard url.scheme == "https", url.host() == "github.com" else {
            throw GitHubError.api("GitHub gave an unexpected address to sign in at.")
        }
        return Code(userCode: user, verificationURL: url, deviceCode: device, interval: answer.interval ?? 5,
                    expires: .now.addingTimeInterval(answer.expires_in ?? 900))
    }

    /// Asks until the user has approved the code, refused it, or let it run out.
    func token(for code: Code) async throws -> Credential {
        var interval = code.interval
        while code.expires > .now {
            try await pause(interval)
            let answer: TokenAnswer
            do {
                answer = try await post("https://github.com/login/oauth/access_token",
                                        ["client_id": clientID, "device_code": code.deviceCode,
                                         "grant_type": "urn:ietf:params:oauth:grant-type:device_code"])
            } catch is URLError {
                // The connection may well be back by the next try; the code stays good meanwhile.
                try Task.checkCancellation()
                continue
            }
            if let credential = answer.credential(session: UUID().uuidString) { return credential }
            switch answer.error {
            case "authorization_pending": break
            // GitHub names the new interval, five seconds longer.
            case "slow_down": interval = answer.interval ?? interval + 5
            default: throw Self.failure(answer.error, answer.error_description)
            }
        }
        throw Self.failure("expired_token", nil)
    }

    /// Trades a refresh token for a new pair; the old two stop working. No client secret is needed for
    /// tokens from the device flow. Throws `unauthorized` when only signing in again will help.
    func renew(_ refreshToken: String, session: String?) async throws -> Credential {
        let answer: TokenAnswer = try await post("https://github.com/login/oauth/access_token",
                                                 ["client_id": clientID, "grant_type": "refresh_token",
                                                  "refresh_token": refreshToken])
        if let credential = answer.credential(session: session) { return credential }
        if answer.error == "bad_refresh_token" { throw GitHubError.unauthorized }
        throw Self.failure(answer.error, answer.error_description)
    }

    private struct TokenAnswer: Decodable {
        let access_token: String?
        let refresh_token: String?
        let expires_in: Double?
        let error: String?
        let error_description: String?
        let interval: Double?

        func credential(session: String?) -> Credential? {
            guard let access_token, !access_token.isEmpty else { return nil }
            // Without a refresh token there is nothing to renew.
            guard let refresh_token, !refresh_token.isEmpty else { return Credential(access_token) }
            return Credential(access_token, refreshToken: refresh_token,
                              expires: expires_in.map { .now.addingTimeInterval($0) }, session: session)
        }
    }

    private static func failure(_ error: String?, _ description: String?) -> GitHubError {
        switch error {
        case "expired_token": .api("The code ran out before it was approved. Start again.")
        case "access_denied": .api("The sign-in was cancelled on GitHub.")
        case "device_flow_disabled": .api("Browser sign-in is turned off for this app on GitHub.")
        default: .api(description ?? "GitHub couldn't sign you in.")
        }
    }

    private func post<Answer: Decodable>(_ address: String, _ fields: [String: String]) async throws -> Answer {
        var request = URLRequest(url: URL(string: address)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("PRime", forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONEncoder().encode(fields)
        let (data, response) = try await session.data(for: request)
        // Refusals may come with status 200 or 400; the body says why either way.
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw GitHubError.api("GitHub answered the sign-in with status \(status).")
        }
        return answer
    }
}
