import Foundation

// GitHub Actions. These decode straight from the REST API.

nonisolated enum RunState: Sendable {
    case success, failure, running, queued, cancelled, skipped, other

    init(status: String, conclusion: String?) {
        switch (status, conclusion) {
        case ("completed", "success"): self = .success
        case ("completed", "failure"), ("completed", "timed_out"), ("completed", "startup_failure"): self = .failure
        case ("completed", "cancelled"): self = .cancelled
        case ("completed", "skipped"): self = .skipped
        case ("completed", _): self = .other
        case ("in_progress", _): self = .running
        default: self = .queued
        }
    }

    var isActive: Bool { self == .running || self == .queued }
}

nonisolated struct WorkflowRun: Identifiable, Hashable, Sendable, Decodable {
    nonisolated struct Actor: Hashable, Sendable, Decodable {
        let login: String
        let avatar_url: URL?
    }
    nonisolated struct Repository: Hashable, Sendable, Decodable {
        let full_name: String
    }

    let id: Int
    let name: String?
    let display_title: String
    let run_number: Int
    let run_attempt: Int?
    let event: String
    let status: String?
    let conclusion: String?
    let head_branch: String?
    let head_sha: String
    let html_url: URL
    let actor: Actor?
    let repository: Repository
    let created_at: Date
    let run_started_at: Date?
    let updated_at: Date

    var repo: String { repository.full_name }
    var workflowName: String { name ?? "Workflow" }
    var state: RunState { RunState(status: status ?? "", conclusion: conclusion) }

    func matches(_ search: String) -> Bool {
        search.isEmpty || [display_title, workflowName, repo, head_branch ?? "", actor?.login ?? ""]
            .contains { $0.localizedCaseInsensitiveContains(search) }
    }
}

nonisolated struct WorkflowJob: Identifiable, Hashable, Sendable, Decodable {
    nonisolated struct Step: Identifiable, Hashable, Sendable, Decodable {
        let number: Int
        let name: String
        let status: String
        let conclusion: String?
        var id: Int { number }
        var state: RunState { RunState(status: status, conclusion: conclusion) }
    }

    let id: Int
    let name: String
    let status: String
    let conclusion: String?
    let started_at: Date?
    let completed_at: Date?
    let steps: [Step]?

    var state: RunState { RunState(status: status, conclusion: conclusion) }
}

nonisolated struct Workflow: Identifiable, Hashable, Sendable, Decodable {
    let id: Int
    let name: String
    let path: String
    let state: String
}
