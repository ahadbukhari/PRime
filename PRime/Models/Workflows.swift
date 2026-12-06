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

nonisolated struct WorkflowRun: Identifiable, Hashable, Sendable, Codable {
    nonisolated struct Actor: Hashable, Sendable, Codable {
        let login: String
        let avatar_url: URL?
    }
    nonisolated struct Repository: Hashable, Sendable, Codable {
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
    var workflow_id: Int? = nil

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
        var started_at: Date? = nil
        var completed_at: Date? = nil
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

/// Files a workflow run kept, offered as a zip.
nonisolated struct WorkflowArtifact: Identifiable, Hashable, Sendable, Decodable {
    let id: Int
    let name: String
    let size_in_bytes: Int64
    let expired: Bool
    let expires_at: Date?

    /// A new zip in `directory` named after the artifact, numbered if the name is taken. Whoever wrote the
    /// workflow chose the name, so nothing in it may lead out of the folder or hide the file.
    func destination(in directory: URL, exists: (URL) -> Bool) -> URL {
        let cleaned = String(name.map { "/:\\".contains($0) || $0.isNewline || $0 == "\0" ? "-" : $0 }
            .drop { $0 == "." || $0.isWhitespace }
            .prefix(120))
        let base = cleaned.isEmpty ? "artifact-\(id)" : cleaned
        var url = directory.appending(path: "\(base).zip")
        var number = 2
        while exists(url) {
            url = directory.appending(path: "\(base) \(number).zip")
            number += 1
        }
        return url
    }
}

/// One input a workflow asks for when started by hand.
nonisolated struct DispatchInput: Identifiable, Hashable, Sendable {
    var name: String
    var description = ""
    var isRequired = false
    /// `string`, `boolean`, `choice`, `number` or `environment`.
    var type = "string"
    var options: [String] = []
    var defaultValue = ""

    var id: String { name }
}

/// What a workflow file says about being started by hand. A small reader of the YAML, enough for the
/// `workflow_dispatch` trigger and its inputs; anything it cannot follow it leaves out rather than guesses.
nonisolated enum DispatchSpec {
    /// The inputs of the workflow, or nil when it cannot be started by hand.
    static func inputs(in yaml: String) -> [DispatchInput]? {
        let lines = yaml.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) }
        func indent(_ line: String) -> Int { line.prefix { $0 == " " }.count }
        func content(_ line: String) -> String {
            var text = line.trimmingCharacters(in: .whitespaces)
            if let hash = text.range(of: " #") { text = String(text[..<hash.lowerBound]) }
            return text.hasPrefix("#") ? "" : text
        }
        func value(_ text: String) -> String {
            var v = text.trimmingCharacters(in: .whitespaces)
            if v.count >= 2, let first = v.first, first == "\"" || first == "'", v.last == first { v = String(v.dropFirst().dropLast()) }
            return v
        }
        // The lines nested under the line at `index`.
        func block(after index: Int) -> ArraySlice<String> {
            let base = indent(lines[index])
            var end = index + 1
            while end < lines.count, content(lines[end]).isEmpty || indent(lines[end]) > base { end += 1 }
            return lines[(index + 1)..<end]
        }

        guard let start = lines.firstIndex(where: { content($0).hasPrefix("workflow_dispatch") }) else {
            // `on: workflow_dispatch` or `on: [push, workflow_dispatch]` on one line.
            return lines.contains { content($0).hasPrefix("on:") && content($0).contains("workflow_dispatch") } ? [] : nil
        }
        let body = block(after: start)
        guard let inputsLine = body.firstIndex(where: { content($0) == "inputs:" }) else { return [] }
        let inputs = block(after: inputsLine).filter { !content($0).isEmpty }
        guard let nameIndent = inputs.first.map(indent) else { return [] }

        var result: [DispatchInput] = []
        var optionsIndent: Int?
        for line in inputs {
            let text = content(line)
            let depth = indent(line)
            if depth == nameIndent, text.hasSuffix(":") {
                result.append(DispatchInput(name: value(String(text.dropLast()))))
                optionsIndent = nil
            } else if depth > nameIndent, !result.isEmpty {
                if text.hasPrefix("- "), optionsIndent != nil {
                    result[result.count - 1].options.append(value(String(text.dropFirst(2))))
                    continue
                }
                guard let colon = text.firstIndex(of: ":") else { continue }
                let key = String(text[..<colon])
                let rest = value(String(text[text.index(after: colon)...]))
                switch key {
                case "description": result[result.count - 1].description = rest
                case "required": result[result.count - 1].isRequired = rest == "true"
                case "type": result[result.count - 1].type = rest
                case "default": result[result.count - 1].defaultValue = rest
                case "options":
                    optionsIndent = depth
                    if rest.hasPrefix("[") {
                        result[result.count - 1].options = rest.dropFirst().dropLast().split(separator: ",").map { value(String($0)) }
                    }
                default: break
                }
            }
        }
        for index in result.indices where result[index].type == "choice" && result[index].defaultValue.isEmpty {
            result[index].defaultValue = result[index].options.first ?? ""
        }
        return result
    }
}
