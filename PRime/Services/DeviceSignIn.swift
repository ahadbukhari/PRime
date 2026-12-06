import Foundation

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
    func token(for code: Code) async throws -> String {
        nonisolated struct Answer: Decodable {
            let access_token: String?
            let error: String?
            let error_description: String?
            let interval: Double?
        }
        var interval = code.interval
        while code.expires > .now {
            try await pause(interval)
            let answer: Answer
            do {
                answer = try await post("https://github.com/login/oauth/access_token",
                                        ["client_id": clientID, "device_code": code.deviceCode,
                                         "grant_type": "urn:ietf:params:oauth:grant-type:device_code"])
            } catch is URLError {
                // The connection may well be back by the next try; the code stays good meanwhile.
                try Task.checkCancellation()
                continue
            }
            if let token = answer.access_token, !token.isEmpty { return token }
            switch answer.error {
            case "authorization_pending": break
            // GitHub names the new interval, five seconds longer.
            case "slow_down": interval = answer.interval ?? interval + 5
            default: throw Self.failure(answer.error, answer.error_description)
            }
        }
        throw Self.failure("expired_token", nil)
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
