import Foundation

extension GitHubService {
    func releases(in repo: String, limit: Int = 30) async throws -> [RepoRelease] {
        try decoder.decode([RepoRelease].self, from: try await rest("/repos/\(repo)/releases?per_page=\(limit)"))
    }

    /// Creates the tag too, from `target_commitish`, if it does not exist yet.
    func createRelease(_ release: NewRelease, in repo: String) async throws -> RepoRelease {
        let data = try await rest("/repos/\(repo)/releases", method: "POST", body: release)
        return try decoder.decode(RepoRelease.self, from: data)
    }

    func publish(_ release: RepoRelease, in repo: String) async throws -> RepoRelease {
        nonisolated struct Payload: Encodable { let draft = false }
        let data = try await rest("/repos/\(repo)/releases/\(release.id)", method: "PATCH", body: Payload())
        return try decoder.decode(RepoRelease.self, from: data)
    }

    /// GitHub's automatic notes: the pull requests merged since the previous release. Saves nothing.
    func releaseNotes(in repo: String, tag: String, target: String) async throws -> ReleaseNotes {
        nonisolated struct Payload: Encodable {
            let tag_name: String
            let target_commitish: String
        }
        let data = try await rest("/repos/\(repo)/releases/generate-notes", method: "POST",
                                  body: Payload(tag_name: tag, target_commitish: target))
        return try decoder.decode(ReleaseNotes.self, from: data)
    }
}
