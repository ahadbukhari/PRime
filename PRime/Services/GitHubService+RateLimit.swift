import Foundation

// Every request to the GitHub API goes through `send` or `download`, which sign it and keep within the rate limits.

extension GitHubService {
    /// Sends a request unless GitHub has asked to wait, and notes what the answer says about the limits.
    /// Throws `RateLimit` in both cases of refusal; other statuses are left to the caller.
    func send(_ request: URLRequest, delegate: (any URLSessionTaskDelegate)? = nil) async throws
        -> (Data, URLResponse) {
        let resource = try allow(request)
        let sentWith = tokenNumber
        var signed = try await authorize(request)
        var (data, response) = try await session.data(for: signed, delegate: delegate)
        if try await shouldRetry(signed, response, sentWith: sentWith) {
            signed = try await authorize(request)
            (data, response) = try await session.data(for: signed, delegate: delegate)
        }
        try note(response, data, for: resource, sentWith: sentWith)
        return (data, response)
    }

    /// Like `send`, for answers too large to hold in memory. The caller owns the file.
    func download(_ request: URLRequest, delegate: (any URLSessionTaskDelegate)? = nil) async throws
        -> (URL, URLResponse) {
        let resource = try allow(request)
        let sentWith = tokenNumber
        var signed = try await authorize(request)
        var (file, response) = try await session.download(for: signed, delegate: delegate)
        if try await shouldRetry(signed, response, sentWith: sentWith) {
            try? FileManager.default.removeItem(at: file)
            signed = try await authorize(request)
            (file, response) = try await session.download(for: signed, delegate: delegate)
        }
        // Only a refusal's short explanation is worth reading.
        let succeeded = (response as? HTTPURLResponse).map { (200...299).contains($0.statusCode) } ?? true
        let explanation = succeeded ? Data() : (try? Data(contentsOf: file)) ?? Data()
        do {
            try note(response, explanation, for: resource, sentWith: sentWith)
            try validate(response, explanation)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        return (file, response)
    }

    private func allow(_ request: URLRequest) throws -> RateResource {
        let resource = RateResource(path: request.url?.path() ?? "")
        if let limit = rateTracker.block(for: resource) { throw limit }
        return resource
    }

    private func note(_ response: URLResponse, _ data: Data, for resource: RateResource, sentWith: Int) throws {
        // An answer to an earlier token says nothing about this one.
        guard sentWith == tokenNumber, let http = response as? HTTPURLResponse else { return }
        let headers = RateHeaders(http)
        let refused = isRefusal(http.statusCode, headers, data, resource: resource)
        let limit = rateTracker.record(headers, for: resource, refused: refused)
        publishRateStatus()
        if let limit { throw limit }
    }

    func publishRateStatus() {
        let status = rateTracker.status()
        guard status != publishedRateStatus else { return }
        publishedRateStatus = status
        rateContinuation.yield(status)
    }

    func rateStatus() -> RateStatus { rateTracker.status() }

    private func isRefusal(_ status: Int, _ headers: RateHeaders, _ data: Data, resource: RateResource) -> Bool {
        switch status {
        case 429: return true
        case 403:
            if headers.retryAfter != nil || headers.remaining == 0 { return true }
            let message = (try? decoder.decode(ErrorBody.self, from: data))?.message ?? ""
            return ["rate limit", "abuse detection"].contains { message.localizedCaseInsensitiveContains($0) }
        // GraphQL reports its limits as errors inside an ordinary answer.
        case 200 where resource == .graphql:
            return isRefusedQuery(data)
        default: return false
        }
    }

    /// True when a GraphQL answer carries a rate limit error and nothing else of use.
    private func isRefusedQuery(_ data: Data) -> Bool {
        nonisolated struct Answer: Decodable {
            nonisolated struct Failure: Decodable {
                let type: String?
                let message: String?
            }
            /// Only whether a top-level field came back matters, not what is in it.
            nonisolated struct Anything: Decodable {
                init(from decoder: any Decoder) throws {}
            }
            let data: [String: Anything?]?
            let errors: [Failure]?
        }
        // Spares decoding the large answers that went well.
        guard data.range(of: Data("\"errors\"".utf8)) != nil,
              let answer = try? decoder.decode(Answer.self, from: data) else { return false }
        let isLimit = (answer.errors ?? []).contains {
            $0.type?.hasPrefix("RATE_LIMIT") == true
                || $0.message?.localizedCaseInsensitiveContains("rate limit") == true
        }
        // A last allowed answer can still carry results; keep them.
        return isLimit && answer.data?.values.contains { $0 != nil } != true
    }
}
