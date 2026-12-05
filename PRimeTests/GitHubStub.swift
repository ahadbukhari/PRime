import Foundation
import Synchronization
@testable import PRime

/// Stands in for GitHub: gives out queued answers and keeps what was asked.
/// Each stub belongs to one session, so tests can run side by side.
nonisolated final class GitHubStub: Sendable {
    struct Reply: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()

        static func json(_ text: String, status: Int = 200, headers: [String: String] = [:]) -> Reply {
            Reply(status: status, headers: headers, body: Data(text.utf8))
        }
    }

    struct Request: Sendable {
        let method: String
        let url: URL
        let headers: [String: String]
        let body: Data

        func header(_ name: String) -> String? {
            headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }

        /// Path and query, as written.
        var target: String {
            url.path(percentEncoded: true) + (url.query(percentEncoded: true).map { "?\($0)" } ?? "")
        }

        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
        var query: String { json["query"] as? String ?? "" }
        var variables: [String: String] { json["variables"] as? [String: String] ?? [:] }
    }

    private struct State {
        var replies: [Reply] = []
        var requests: [Request] = []
    }

    static let idHeader = "X-PRime-Stub"
    private static let all = Mutex<[String: GitHubStub]>([:])

    private let id = UUID().uuidString
    private let state: Mutex<State>

    init(_ replies: [Reply] = []) {
        state = Mutex(State(replies: replies))
        Self.all.withLock { $0[id] = self }
    }

    static func find(_ id: String) -> GitHubStub? { all.withLock { $0[id] } }

    var requests: [Request] { state.withLock { $0.requests } }

    func enqueue(_ replies: Reply...) {
        state.withLock { $0.replies += replies }
    }

    /// Records the request. Nil when no answer is left, which fails the request.
    func answer(_ request: Request) -> Reply? {
        state.withLock {
            $0.requests.append(request)
            return $0.replies.isEmpty ? nil : $0.replies.removeFirst()
        }
    }

    /// Nothing sent through this reaches the network.
    var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        configuration.httpAdditionalHeaders = [Self.idHeader: id]
        return configuration
    }

    func service(token: String = "test-token") async -> GitHubService {
        let service = GitHubService(configuration: configuration)
        await service.setToken(token)
        return service
    }
}

nonisolated final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url,
              let stub = request.value(forHTTPHeaderField: GitHubStub.idHeader).flatMap(GitHubStub.find),
              let reply = stub.answer(.init(method: request.httpMethod ?? "GET", url: url,
                                            headers: request.allHTTPHeaderFields ?? [:], body: Self.body(of: request))),
              let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                             headerFields: reply.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        if (300..<400).contains(reply.status), let location = reply.headers["Location"].flatMap(URL.init(string:)) {
            var next = request
            next.url = location
            // The session takes over from here and loads `next`.
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    /// URLSession hands a protocol the body as a stream.
    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { return data }
            data.append(contentsOf: buffer[0..<count])
        }
    }
}
