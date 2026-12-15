import Foundation
import Synchronization
import Testing
@testable import PRime

private nonisolated final class Pauses: Sendable {
    private let list = Mutex<[TimeInterval]>([])
    var all: [TimeInterval] { list.withLock { $0 } }
    func add(_ interval: TimeInterval) { list.withLock { $0.append(interval) } }
}

private let codeJSON = #"{"device_code":"device","user_code":"ABCD-1234","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#

private func pairJSON(_ access: String, _ refresh: String) -> String {
    #"{"access_token":"\#(access)","refresh_token":"\#(refresh)","expires_in":28800}"#
}

struct DeviceSignInTests {
    private let pauses = Pauses()

    private func flow(_ stub: GitHubStub) -> DeviceSignIn {
        var flow = DeviceSignIn(clientID: "client", configuration: stub.configuration)
        flow.pause = { [pauses] in pauses.add($0) }
        return flow
    }

    @Test func asksForACodeWithTheScopesPRimeNeeds() async throws {
        let stub = GitHubStub([.json(codeJSON)])
        let code = try await flow(stub).requestCode()
        #expect(code.userCode == "ABCD-1234")
        let request = try #require(stub.requests.first)
        #expect(request.url.absoluteString == "https://github.com/login/device/code")
        #expect(request.json as? [String: String] == ["client_id": "client", "scope": "repo read:org project offline_access"])
        #expect(request.header("Authorization") == nil)
    }

    @Test(arguments: ["http://github.com/login/device", "https://github.example.invalid/login/device"])
    func sendsTheUserNowhereButGitHub(_ address: String) async {
        let stub = GitHubStub([.json(codeJSON.replacingOccurrences(of: "https://github.com/login/device", with: address))])
        await #expect(throws: GitHubError.self) { try await flow(stub).requestCode() }
    }

    @Test func waitsUntilApprovedAndSlowsDownWhenTold() async throws {
        let stub = GitHubStub([
            .json(codeJSON),
            .json(#"{"error":"authorization_pending"}"#),
            .json(#"{"error":"slow_down","interval":10}"#),
            .json(#"{"access_token":"given-token","token_type":"bearer"}"#),
        ])
        let flow = flow(stub)
        let token = try await flow.token(for: try await flow.requestCode())
        #expect(token == Credential("given-token"))
        #expect(pauses.all == [5, 5, 10])
        #expect(stub.requests.last?.json["device_code"] as? String == "device")
    }

    @Test(arguments: [("access_denied", "The sign-in was cancelled on GitHub."),
                      ("expired_token", "The code ran out before it was approved. Start again."),
                      ("incorrect_client_credentials", "GitHub couldn't sign you in.")])
    func stopsWhenGitHubRefuses(_ error: String, _ message: String) async throws {
        let stub = GitHubStub([.json(codeJSON), .json(#"{"error":"\#(error)"}"#)])
        let flow = flow(stub)
        let code = try await flow.requestCode()
        let failure = await #expect(throws: GitHubError.self) { try await flow.token(for: code) }
        #expect(failure?.errorDescription == message)
        #expect(stub.requests.count == 2)
    }

    @Test func keepsTheRefreshTokenOfATokenThatExpires() async throws {
        let stub = GitHubStub([.json(codeJSON), .json(pairJSON("first", "again"))])
        let flow = flow(stub)
        let credential = try await flow.token(for: try await flow.requestCode())
        #expect(credential.accessToken == "first")
        #expect(credential.refreshToken == "again")
        #expect(!credential.isDue)
    }

    @Test func renewsAnExpiredTokenOnceForRequestsMadeTogether() async throws {
        let stub = GitHubStub([.json(pairJSON("second", "later")), .json("{}"), .json("{}")])
        let service = await expired(stub)
        async let one = service.rest("/one")
        async let two = service.rest("/two")
        _ = try await (one, two)
        #expect(stub.requests.map(\.url.path).first == "/login/oauth/access_token")
        #expect(stub.requests.count == 3)
        #expect(stub.requests.first?.json as? [String: String]
            == ["client_id": DeviceSignIn.appClientID, "grant_type": "refresh_token", "refresh_token": "again"])
        #expect(stub.requests.dropFirst().allSatisfy { $0.header("Authorization") == "Bearer second" })
        let credential = await service.credential
        #expect(credential.refreshToken == "later")
        #expect(credential.session == "mine")
    }

    @Test func renewsAndRetriesWhenGitHubRefusesTheToken() async throws {
        let stub = GitHubStub([.json("{}", status: 401), .json(pairJSON("second", "later")), .json("{}")])
        let service = GitHubService(configuration: stub.configuration)
        await service.setCredential(Credential("first", refreshToken: "again"))
        try await service.rest("/one")
        #expect(stub.requests.last?.header("Authorization") == "Bearer second")
    }

    @Test func asksToSignInAgainWhenTheRefreshTokenIsRefused() async {
        let stub = GitHubStub([.json(#"{"error":"bad_refresh_token"}"#)])
        let service = await expired(stub)
        let failure = await #expect(throws: GitHubError.self) { try await service.rest("/one") }
        #expect(failure?.errorDescription == GitHubError.unauthorized.errorDescription)
        #expect(stub.requests.count == 1)
    }

    private func expired(_ stub: GitHubStub) async -> GitHubService {
        let service = GitHubService(configuration: stub.configuration)
        await service.setCredential(Credential("first", refreshToken: "again", expires: .distantPast, session: "mine"))
        return service
    }

    @Test func givesUpOnACodeThatHasRunOut() async {
        let stub = GitHubStub()
        let code = DeviceSignIn.Code(userCode: "A", verificationURL: URL(string: "https://github.com/login/device")!,
                                     deviceCode: "d", interval: 5, expires: .distantPast)
        await #expect(throws: GitHubError.self) { try await flow(stub).token(for: code) }
        #expect(stub.requests.isEmpty)
    }
}

struct RememberedConnectionTests {
    @Test func preservesRenewedCredentialsWithPrivatePermissionsAndRemovesThemOnSignOut() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let connection = RememberedConnection(directory: directory)
        let initial = Credential("first", refreshToken: "refresh", session: "session")
        let renewed = Credential("second", refreshToken: "rotated", session: "session")
        #expect(try connection.load() == nil)
        try connection.save(initial)
        #expect(try connection.load() == initial)
        try connection.save(renewed)
        #expect(try RememberedConnection(directory: directory).load() == renewed)
        let file = directory.appending(path: "github-session.json")
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
        try connection.clear()
        #expect(try connection.load() == nil)
    }
}
