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
        #expect(request.json as? [String: String] == ["client_id": "client", "scope": "repo read:org project"])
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
        #expect(token == "given-token")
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

    @Test func givesUpOnACodeThatHasRunOut() async {
        let stub = GitHubStub()
        let code = DeviceSignIn.Code(userCode: "A", verificationURL: URL(string: "https://github.com/login/device")!,
                                     deviceCode: "d", interval: 5, expires: .distantPast)
        await #expect(throws: GitHubError.self) { try await flow(stub).token(for: code) }
        #expect(stub.requests.isEmpty)
    }
}
