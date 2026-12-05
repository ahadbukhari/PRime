import Foundation
import Testing
@testable import PRime

private func artifact(_ name: String) -> WorkflowArtifact {
    WorkflowArtifact(id: 7, name: name, size_in_bytes: 3, expired: false, expires_at: nil)
}

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "PRimeTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

struct ArtifactNameTests {
    private let folder = URL(filePath: "/downloads")

    @Test(arguments: [("logs", "logs.zip"), ("../../etc/passwd", "-..-etc-passwd.zip"), (".hidden", "hidden.zip"),
                      ("a:b\\c\nd", "a-b-c-d.zip"), (" .. ", "artifact-7.zip")])
    func keepsTheFileInTheFolderAndVisible(_ name: String, _ file: String) {
        let url = artifact(name).destination(in: folder) { _ in false }
        #expect(url.lastPathComponent == file)
        #expect(url.deletingLastPathComponent().path == folder.path)
    }

    @Test func numbersANameThatIsTaken() {
        let taken = ["logs.zip", "logs 2.zip"]
        let url = artifact("logs").destination(in: folder) { taken.contains($0.lastPathComponent) }
        #expect(url.lastPathComponent == "logs 3.zip")
    }
}

struct ArtifactTransportTests {
    @Test func listsTheArtifactsOfARun() async throws {
        let run = try #require(DemoData.runs.first)
        let stub = GitHubStub([.json(#"{"total_count":1,"artifacts":[{"id":7,"name":"logs","size_in_bytes":3,"expired":false,"expires_at":"2026-01-02T03:04:05Z"}]}"#)])
        let found = try await stub.service().artifacts(of: run)
        #expect(found.map(\.name) == ["logs"])
        #expect(stub.requests.first?.target == "/repos/\(run.repo)/actions/runs/\(run.id)/artifacts?per_page=100")
    }

    @Test func savesTheZipWithoutSendingTheTokenToStorage() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let stub = GitHubStub([
            GitHubStub.Reply(status: 302, headers: ["Location": "https://storage.example.invalid/zip"]),
            .json("zip"),
        ])
        let saved = try await stub.service().download(artifact("logs"), in: "octocat/pulse", to: folder)
        #expect(saved.lastPathComponent == "logs.zip")
        #expect(try Data(contentsOf: saved) == Data("zip".utf8))
        #expect(stub.requests.first?.target == "/repos/octocat/pulse/actions/artifacts/7/zip")
        #expect(stub.requests.last?.header("Authorization") == nil)
    }

    @Test func leavesNothingBehindWhenRefused() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let stub = GitHubStub([.json(#"{"message":"Artifact has expired"}"#, status: 410)])
        let service = await stub.service()
        let error = await #expect(throws: GitHubError.self) {
            try await service.download(artifact("logs"), in: "octocat/pulse", to: folder)
        }
        #expect(error?.errorDescription == "Artifact has expired")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func aRateLimitedDownloadStopsFurtherRequests() async throws {
        let stub = GitHubStub([.json("{}", status: 429, headers: ["retry-after": "60"])])
        let service = await stub.service()
        for _ in 0..<2 {
            await #expect(throws: RateLimit.self) {
                try await service.download(artifact("logs"), in: "octocat/pulse", to: .temporaryDirectory)
            }
        }
        #expect(stub.requests.count == 1)
    }
}
