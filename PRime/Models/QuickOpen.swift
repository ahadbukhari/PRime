import Foundation

/// Something the ⌘K panel can jump to.
nonisolated enum QuickResult: Hashable, Sendable, Identifiable {
    case repo(Repo)
    case item(WorkItem)

    var id: String {
        switch self {
        case .repo(let repo): "repo:\(repo.fullName.lowercased())"
        case .item(let item): "item:\(item.id)"
        }
    }

    var webURL: URL? {
        switch self {
        case .repo(let repo): repo.url
        case .item(let item): item.url
        }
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
