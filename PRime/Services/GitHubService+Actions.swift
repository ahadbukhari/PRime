import Foundation

extension GitHubService {
    func runs(in repo: String, limit: Int, releaseOnly: Bool = false) async throws -> [WorkflowRun] {
        nonisolated struct Response: Decodable { let workflow_runs: [WorkflowRun] }
        let event = releaseOnly ? "&event=release" : ""
        let data = try await rest("/repos/\(repo)/actions/runs?per_page=\(limit)\(event)")
        return try decoder.decode(Response.self, from: data).workflow_runs
    }

    func run(_ id: Int, in repo: String) async throws -> WorkflowRun {
        try decoder.decode(WorkflowRun.self, from: try await rest("/repos/\(repo)/actions/runs/\(id)"))
    }

    func jobs(for run: WorkflowRun) async throws -> [WorkflowJob] {
        nonisolated struct Response: Decodable { let jobs: [WorkflowJob] }
        let data = try await rest("/repos/\(run.repo)/actions/runs/\(run.id)/jobs?per_page=100")
        return try decoder.decode(Response.self, from: data).jobs
    }

    func workflows(in repo: String) async throws -> [Workflow] {
        nonisolated struct Response: Decodable { let workflows: [Workflow] }
        let data = try await rest("/repos/\(repo)/actions/workflows?per_page=100")
        return try decoder.decode(Response.self, from: data).workflows
    }

    /// The last lines of a job's plain-text log.
    func log(for job: WorkflowJob, in repo: String, lastLines: Int = 1500) async throws -> String {
        let request = try makeRequest("/repos/\(repo)/actions/jobs/\(job.id)/logs")
        let (data, response) = try await send(request, delegate: DropAuthorizationOnRedirect())
        try validate(response, data)
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        return lines.suffix(lastLines).joined(separator: "\n")
    }

    /// One request's worth; a run rarely keeps more.
    static let artifactLimit = 100

    func artifacts(of run: WorkflowRun) async throws -> [WorkflowArtifact] {
        nonisolated struct Response: Decodable { let artifacts: [WorkflowArtifact] }
        let data = try await rest("/repos/\(run.repo)/actions/runs/\(run.id)/artifacts?per_page=\(Self.artifactLimit)")
        return try decoder.decode(Response.self, from: data).artifacts
    }

    /// Saves an artifact's zip into `directory` and says where.
    func download(_ artifact: WorkflowArtifact, in repo: String, to directory: URL) async throws -> URL {
        let request = try makeRequest("/repos/\(repo)/actions/artifacts/\(artifact.id)/zip")
        let (file, _) = try await download(request, delegate: DropAuthorizationOnRedirect())
        let files = FileManager.default
        defer { try? files.removeItem(at: file) }
        var destination = artifact.destination(in: directory) { files.fileExists(atPath: $0.path) }
        try files.moveItem(at: file, to: destination)
        // As a browser would, so that macOS checks anything run from inside.
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
                                       kLSQuarantineAgentNameKey as String: "PRime"]
        try? destination.setResourceValues(values)
        return destination
    }

    /// The text of a workflow's file on `ref`.
    func source(of workflow: Workflow, in repo: String, ref: String) async throws -> String {
        let escaped = ref.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ref
        var request = try makeRequest("/repos/\(repo)/contents/\(workflow.path)?ref=\(escaped)")
        request.setValue("application/vnd.github.raw+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await send(request)
        try validate(response, data)
        return String(decoding: data, as: UTF8.self)
    }

    /// Looks for the run a dispatch started, which GitHub takes a few seconds to create.
    func startedRun(of workflow: Workflow, in repo: String, since start: Date) async -> WorkflowRun? {
        for attempt in 0..<8 {
            try? await Task.sleep(for: .seconds(attempt == 0 ? 2 : 3))
            if Task.isCancelled { return nil }
            let found = try? await runs(in: repo, limit: 10).first {
                $0.workflow_id == workflow.id && $0.event == "workflow_dispatch" && $0.created_at >= start.addingTimeInterval(-10)
            }
            if let found { return found }
        }
        return nil
    }

    func rerun(job: WorkflowJob, in repo: String) async throws {
        try await rest("/repos/\(repo)/actions/jobs/\(job.id)/rerun", method: "POST")
    }

    func rerun(_ run: WorkflowRun, failedOnly: Bool) async throws {
        try await rest("/repos/\(run.repo)/actions/runs/\(run.id)/\(failedOnly ? "rerun-failed-jobs" : "rerun")",
                       method: "POST")
    }

    func cancel(_ run: WorkflowRun) async throws {
        try await rest("/repos/\(run.repo)/actions/runs/\(run.id)/cancel", method: "POST")
    }

    /// Starts a workflow that declares the `workflow_dispatch` trigger.
    func dispatch(_ workflow: Workflow, in repo: String, ref: String, inputs: [String: String]) async throws {
        nonisolated struct Payload: Encodable {
            let ref: String
            let inputs: [String: String]
        }
        try await rest("/repos/\(repo)/actions/workflows/\(workflow.id)/dispatches", method: "POST",
                       body: Payload(ref: ref, inputs: inputs))
    }
}

/// Log and artifact downloads redirect to a pre-signed storage URL; the GitHub token must not travel there.
nonisolated private final class DropAuthorizationOnRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        var request = request
        if request.url?.host() != "api.github.com" {
            request.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        completionHandler(request)
    }
}
