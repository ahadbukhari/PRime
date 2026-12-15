import Foundation

/// Something the ⌘K panel can jump to.
nonisolated enum QuickResult: Hashable, Sendable, Identifiable {
    case repo(Repo)
    case repoSection(Repo, RepoTab)
    case item(WorkItem)
    case page(QuickPage)
    case code(CodeLocation)

    var id: String {
        switch self {
        case .repo(let repo): "repo:\(repo.fullName.lowercased())"
        case .repoSection(let repo, let tab): "section:\(repo.id):\(tab.rawValue)"
        case .item(let item): "item:\(item.id)"
        case .page(let page): "page:\(page.rawValue)"
        case .code(let location): "code:\(location.webURL.absoluteString)"
        }
    }

    var webURL: URL? {
        switch self {
        case .repo(let repo): repo.url
        case .repoSection(let repo, let tab):
            switch tab {
            case .code: repo.url
            case .pullRequests: repo.url.appending(path: "pulls")
            case .issues: repo.url.appending(path: "issues")
            case .actions: repo.url.appending(path: "actions")
            case .releases: repo.url.appending(path: "releases")
            }
        case .item(let item): item.url
        case .page: nil
        case .code(let location): location.webURL
        }
    }
}

nonisolated enum QuickPage: String, CaseIterable, Sendable {
    case overview = "Overview"
    case inbox = "Notifications"
    case pullRequests = "Pull Requests"
    case reviewRequests = "Review Requests"
    case issues = "Issues"
    case repositories = "Repositories"
    case actions = "Actions"
    case projects = "Projects"

    var symbol: String {
        switch self {
        case .overview: "house"
        case .inbox: "tray"
        case .pullRequests, .reviewRequests: "arrow.triangle.pull"
        case .issues: "smallcircle.filled.circle"
        case .repositories: "chevron.left.forwardslash.chevron.right"
        case .actions: "play.circle"
        case .projects: "square.stack.3d.up"
        }
    }

    var aliases: String {
        switch self {
        case .inbox: "inbox"
        case .actions: "workflows runs"
        case .repositories: "code repos"
        case .pullRequests: "prs pulls"
        default: ""
        }
    }
}

/// An exact repository or item reference, as opposed to a text search.
nonisolated struct QuickReference: Hashable, Sendable {
    let owner: String
    let name: String
    var number: Int?
    var kind: ItemKind?

    var repo: String { "\(owner)/\(name)" }

    init?(_ text: String, currentRepo: String? = nil) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let path: [String]
        if let url = URLComponents(string: value), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
            guard url.host?.lowercased() == "github.com", url.user == nil, url.password == nil else { return nil }
            path = url.path.split(separator: "/").map(String.init)
            if path.count >= 4, ["pull", "issues"].contains(path[2]) {
                guard let number = Self.itemNumber(path[3]) else { return nil }
                self.number = number
                kind = path[2] == "pull" ? .pullRequest : .issue
            } else if path.count != 2 {
                return nil
            }
        } else {
            let parts = value.split(separator: "#", omittingEmptySubsequences: false)
            guard parts.count <= 2 else { return nil }
            if parts.count == 2 {
                guard let number = Self.itemNumber(String(parts[1])) else { return nil }
                self.number = number
            }
            let givenRepo = String(parts[0])
            path = (givenRepo.isEmpty ? currentRepo ?? "" : givenRepo)
                .split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard path.count == 2 else { return nil }
        }
        guard path.count >= 2, path.prefix(2).allSatisfy({
            $0 != "." && $0 != ".." && $0.wholeMatch(of: /[A-Za-z0-9_.-]+/) != nil
        }) else { return nil }
        owner = path[0]
        name = path[1]
    }

    private static func itemNumber(_ text: String) -> Int? {
        guard text.wholeMatch(of: /[0-9]{1,10}/) != nil, let number = Int32(text), number > 0 else { return nil }
        return Int(number)
    }

    func matches(_ item: WorkItem) -> Bool {
        item.number == number && item.repo.caseInsensitiveCompare(repo) == .orderedSame
            && (kind == nil || kind == item.kind)
    }
}

/// Matching what was typed against what is loaded. Every word of the query must match somewhere;
/// a better match scores higher.
nonisolated enum QuickMatch {
    static func words(_ query: String) -> [String] {
        query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }

    static func score(_ repo: Repo, words: [String]) -> Int? {
        let name = repo.name.lowercased()
        let full = repo.fullName.lowercased()
        let description = repo.description.lowercased()
        return total(words) { word in
            if name == word || full == word { 100 }
            else if name.hasPrefix(word) { 80 }
            else if full.hasPrefix(word) { 70 }
            else if startsAWord(name, word) { 60 }
            else if full.contains(word) { 50 }
            else if description.contains(word) { 20 }
            else if word.count > 1 && isSubsequence(word, of: full) { 10 }
            else { nil }
        }
    }

    static func score(_ item: WorkItem, words: [String]) -> Int? {
        let title = item.title.lowercased()
        let repo = item.repo.lowercased()
        let number = String(item.number)
        let author = item.author.lowercased()
        return total(words) { word in
            // "#12", "12", "pulse#12" and "octocat/pulse#12".
            if let hash = word.lastIndex(of: "#") {
                let typed = word[word.index(after: hash)...]
                let name = word[..<hash]
                guard name.isEmpty || repo.contains(name), number.hasPrefix(typed) else { return nil }
                return number == typed ? 120 : 70
            }
            if word.allSatisfy(\.isNumber) && number.hasPrefix(word) { return number == word ? 110 : 60 }
            if title.hasPrefix(word) { return 80 }
            if startsAWord(title, word) { return 60 }
            if title.contains(word) { return 50 }
            if repo.contains(word) { return 40 }
            if author.hasPrefix(word) { return 25 }
            if word.count > 2 && isSubsequence(word, of: title) { return 5 }
            return nil
        }
    }

    private static func total(_ words: [String], _ score: (String) -> Int?) -> Int? {
        var sum = 0
        for word in words {
            guard let points = score(word) else { return nil }
            sum += points
        }
        return sum
    }

    private static func startsAWord(_ text: String, _ word: String) -> Bool {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0.hasPrefix(word) }
    }

    private static func isSubsequence(_ word: String, of text: String) -> Bool {
        var rest = text[...]
        for character in word {
            guard let found = rest.firstIndex(of: character) else { return false }
            rest = rest[rest.index(after: found)...]
        }
        return true
    }
}

/// What a search of all of GitHub found.
nonisolated struct GitHubSearchResults: Sendable {
    var repos: [Repo] = []
    var items: [WorkItem] = []
}

/// GitHub refused a search for now.
nonisolated struct SearchLimited: Error {
    let until: Date
}

/// Keeps searches within GitHub's search limit of 30 a minute, with room to spare for the rest of the app.
nonisolated struct SearchBudget: Sendable {
    static let limit = 20
    static let window: TimeInterval = 60

    private var sent: [Date] = []
    private var blockedUntil = Date.distantPast

    /// When the next search may go out; `now` or earlier means at once.
    func nextAllowed(now: Date = .now) -> Date {
        let recent = sent.filter { now.timeIntervalSince($0) < Self.window }
        let free = recent.count < Self.limit ? now : recent[recent.count - Self.limit].addingTimeInterval(Self.window)
        return max(free, blockedUntil)
    }

    mutating func spend(now: Date = .now) {
        sent = sent.filter { now.timeIntervalSince($0) < Self.window } + [now]
    }

    mutating func block(until date: Date) {
        blockedUntil = max(blockedUntil, date)
    }
}
