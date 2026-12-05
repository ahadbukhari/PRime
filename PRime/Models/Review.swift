import Foundation

// Commenting on the lines of a pull request's diff.

/// Which version of the file a line number belongs to.
nonisolated enum DiffSide: String, Codable, Hashable, Sendable {
    /// The old file: removed lines.
    case left = "LEFT"
    /// The new file: added and unchanged lines.
    case right = "RIGHT"
}

nonisolated struct DiffLine: Identifiable, Hashable, Sendable {
    enum Kind: Sendable { case hunk, context, addition, deletion, note }

    /// Position in the patch.
    let id: Int
    let kind: Kind
    /// As it appears in the patch, with its leading marker.
    let text: String
    var old: Int?
    var new: Int?
    /// Which block of changes the line is in; a comment can't span two.
    var hunk = 0

    /// Where a comment on this line goes. Nil for lines that aren't part of either file.
    var anchor: (side: DiffSide, line: Int)? {
        if kind == .deletion { return old.map { (.left, $0) } }
        return new.map { (.right, $0) }
    }

    func matches(_ side: DiffSide, _ line: Int) -> Bool {
        switch side {
        case .left: old == line
        case .right: new == line
        }
    }

    /// Numbers the lines of a patch as GitHub's file listing returns it.
    static func parse(_ patch: String) -> [DiffLine] {
        var result: [DiffLine] = []
        var old = 0, new = 0, hunk = 0
        for (index, raw) in patch.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let text = String(raw)
            var line: DiffLine
            if text.hasPrefix("@@") {
                // "@@ -12,7 +12,9 @@ context"
                let ranges = text.split(separator: " ").dropFirst().prefix(2).map {
                    Int($0.dropFirst().prefix { $0 != "," }) ?? 0
                }
                if ranges.count == 2 { (old, new) = (ranges[0], ranges[1]) }
                hunk += 1
                line = DiffLine(id: index, kind: .hunk, text: text)
            } else if text.hasPrefix("+") {
                line = DiffLine(id: index, kind: .addition, text: text, new: new)
                new += 1
            } else if text.hasPrefix("-") {
                line = DiffLine(id: index, kind: .deletion, text: text, old: old)
                old += 1
            } else if text.hasPrefix(" ") {
                line = DiffLine(id: index, kind: .context, text: text, old: old, new: new)
                old += 1
                new += 1
            } else {
                // "\ No newline at end of file"
                line = DiffLine(id: index, kind: .note, text: text)
            }
            line.hunk = hunk
            result.append(line)
        }
        return result
    }
}

/// The line, or run of lines, a new comment is about.
nonisolated struct LineRange: Codable, Hashable, Sendable {
    let path: String
    /// The last line covered, which is where the comment is shown.
    var side: DiffSide
    var line: Int
    /// The first line, set when the comment covers several.
    var startSide: DiffSide?
    var startLine: Int?

    init?(path: String, line: DiffLine) {
        guard let anchor = line.anchor else { return nil }
        self.path = path
        (side, self.line) = anchor
    }

    var label: String {
        let end = Self.name(side, line)
        guard let startLine else { return "Line \(end)" }
        return "Lines \(Self.name(startSide ?? side, startLine)) to \(end)"
    }

    private static func name(_ side: DiffSide, _ line: Int) -> String {
        side == .left ? "\(line) (removed)" : "\(line)"
    }

    /// Where the covered lines sit in a parsed patch. Nil when the patch no longer has them.
    func indices(in lines: [DiffLine]) -> ClosedRange<Int>? {
        guard let last = lines.firstIndex(where: { $0.matches(side, line) }) else { return nil }
        let first = startLine.flatMap { number in lines.firstIndex { $0.matches(startSide ?? side, number) } } ?? last
        return min(first, last)...max(first, last)
    }

    /// This range stretched to take in `other`. Nil when they are in different blocks of changes.
    func extended(to other: DiffLine, in lines: [DiffLine]) -> LineRange? {
        guard other.anchor != nil, let covered = indices(in: lines),
              let clicked = lines.firstIndex(where: { $0.id == other.id }),
              lines[covered.upperBound].hunk == other.hunk else { return nil }
        let first = min(covered.lowerBound, clicked), last = max(covered.upperBound, clicked)
        guard let top = lines[first].anchor, let bottom = lines[last].anchor else { return nil }
        var range = self
        (range.side, range.line) = bottom
        range.startSide = first == last ? nil : top.side
        range.startLine = first == last ? nil : top.line
        return range
    }
}

/// A comment written but not yet sent, waiting to go out with a review.
nonisolated struct DraftComment: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var range: LineRange
    var body: String
}

/// The unsent review of one pull request.
nonisolated struct ReviewDraft: Codable, Hashable, Sendable {
    /// The head commit the line numbers refer to.
    var commit: String?
    var comments: [DraftComment] = []
}

nonisolated enum ReviewVerdict: String, CaseIterable, Sendable {
    case comment = "COMMENT"
    case approve = "APPROVE"
    case requestChanges = "REQUEST_CHANGES"

    var label: String {
        switch self {
        case .comment: "Comment"
        case .approve: "Approve"
        case .requestChanges: "Request changes"
        }
    }

    var success: String {
        switch self {
        case .comment: "Review submitted."
        case .approve: "Pull request approved."
        case .requestChanges: "Changes requested."
        }
    }
}
