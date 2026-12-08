import Foundation
import Testing
@testable import PRime

struct AppVersionTests {
    @Test func readsATagWithOrWithoutABuild() throws {
        #expect(AppVersion(tag: "v1.2.3") == AppVersion(number: "1.2.3", build: nil))
        #expect(AppVersion(tag: "v1.2.3-45") == AppVersion(number: "1.2.3", build: 45))
        #expect(try #require(AppVersion(tag: "v1.2.3-45")).description == "1.2.3 (build 45)")
        #expect(try #require(AppVersion(tag: "v1.2.3")).description == "1.2.3")
    }

    @Test(arguments: ["1.2.3", "v1.2", "v1.2.3.4", "v1.2.3-beta", "v1.2.3-", "release-v1.2.3", "v1.2.3 ", ""])
    func rejectsOtherTags(_ tag: String) {
        #expect(AppVersion(tag: tag) == nil)
    }

    @Test(arguments: [("v1.2.3", "v1.2.4"), ("v1.9.0", "v1.10.0"), ("v9.0.0", "v10.0.0"),
                      ("v1.2.3-9", "v1.2.3-10"), ("v1.2.3-99", "v1.2.4-1")])
    func ordersVersionsByNumber(_ older: String, _ newer: String) throws {
        let first = try #require(AppVersion(tag: older)), second = try #require(AppVersion(tag: newer))
        #expect(first < second)
        #expect(!(second < first))
    }

    @Test func aMissingBuildDoesNotBreakATie() throws {
        let plain = try #require(AppVersion(tag: "v1.2.3")), built = try #require(AppVersion(tag: "v1.2.3-5"))
        #expect(!(plain < built))
        #expect(!(built < plain))
    }
}

struct LatestReleaseParsingTests {
    private func payload(tag: String = "v1.2.0", assets: String) -> Data {
        Data(#"{"tag_name":"\#(tag)","html_url":"https://example.invalid/release","assets":[\#(assets)]}"#.utf8)
    }

    private let image = #"{"name":"PRime-1.2.0.dmg","browser_download_url":"https://example.invalid/PRime.dmg","digest":"sha256:abc123"}"#
    private let notes = #"{"name":"notes.txt","browser_download_url":"https://example.invalid/notes.txt","digest":null}"#

    @Test func picksTheDiskImageAndItsChecksum() throws {
        let release = try #require(try Updates.parse(payload(assets: "\(notes),\(image)")))
        #expect(release.version == AppVersion(number: "1.2.0", build: nil))
        #expect(release.sha256 == "abc123")
        #expect(release.download.lastPathComponent == "PRime.dmg")
        #expect(release.page.lastPathComponent == "release")
    }

    @Test func aReleaseStillBeingBuiltIsNoRelease() throws {
        #expect(try Updates.parse(payload(assets: notes)) == nil)
    }

    @Test func refusesAnImageWithoutAChecksum() {
        for digest in ["null", #""md5:abc""#] {
            let asset = #"{"name":"a.dmg","browser_download_url":"https://example.invalid/a.dmg","digest":\#(digest)}"#
            #expect(throws: UpdateError.self) { try Updates.parse(payload(assets: asset)) }
        }
    }

    @Test func refusesAnUnexpectedTag() {
        #expect(throws: UpdateError("The latest release has an unexpected tag, nightly.")) {
            try Updates.parse(payload(tag: "nightly", assets: image))
        }
    }

    @Test func refusesAnswersThatAreNotAReleaseAtAll() {
        #expect(throws: DecodingError.self) { try Updates.parse(Data("{}".utf8)) }
    }

    @Test func downloadProgressNeedsAKnownSize() {
        #expect(DownloadProgress(received: 50, total: 200).fraction == 0.25)
        #expect(DownloadProgress(received: 300, total: 200).fraction == 1)
        #expect(DownloadProgress(received: 50, total: 0).fraction == nil)
        #expect(DownloadProgress(received: 50).fraction == nil)
    }
}

struct RepoReleaseTagTests {
    @Test(arguments: [("v1.2.3", "v1.2.4"), ("1.2.9", "1.2.10"), ("v1.2.3-45", "v1.2.4")])
    func suggestsTheNextPatch(_ tag: String, _ next: String) {
        #expect(RepoRelease.tag(after: tag) == next)
    }

    @Test(arguments: ["nightly", "v1.2", "release-1.2.3"])
    func suggestsNothingAfterOtherTags(_ tag: String) {
        #expect(RepoRelease.tag(after: tag) == nil)
    }

    @Test(arguments: ["v1.0.0", "release/1", "beta_2"])
    func acceptsValidTags(_ tag: String) {
        #expect(RepoRelease.isValidTag(tag))
    }

    @Test(arguments: ["", "-v1", "/v1", "v1/", "v1.", "v..1", "v 1", "v~1", "v^1", "v:1", "v?1", "v*1", "v[1", "v\\1"])
    func refusesWhatGitRefuses(_ tag: String) {
        #expect(!RepoRelease.isValidTag(tag))
    }
}

struct ReleasePublishingTests {
    private let published = """
    {"id":7,"tag_name":"v1.0.18","draft":false,"prerelease":false,
    "created_at":"2026-01-01T00:00:00Z","published_at":"2026-01-01T00:01:00Z",
    "html_url":"https://github.com/octocat/pulse/releases/tag/v1.0.18","assets":[]}
    """

    @Test func usesTheCreatedReleaseWithoutASecondRequest() async throws {
        let stub = GitHubStub([.json(published, status: 201)])
        let request = NewRelease(tag_name: "v1.0.18", target_commitish: "main", name: "Test release",
                                 body: "", draft: false, prerelease: false, make_latest: "true")
        let release = try await stub.service().createRelease(request, in: "octocat/pulse")
        #expect(release.tag_name == request.tag_name)
        #expect(release.published_at != nil)
        #expect(stub.requests.map(\.method) == ["POST"])
    }

    @Test func readsReleaseWorkflowRunsSeparatelyFromOtherRuns() async throws {
        let stub = GitHubStub([.json(#"{"workflow_runs":[]}"#)])
        let runs = try await stub.service().runs(in: "octocat/pulse", limit: 30, releaseOnly: true)
        #expect(runs.isEmpty)
        #expect(stub.requests.first?.target == "/repos/octocat/pulse/actions/runs?per_page=30&event=release")
    }
}
