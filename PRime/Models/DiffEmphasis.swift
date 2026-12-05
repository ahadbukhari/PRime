import Foundation

// Reading a patch more closely: leaving whitespace changes out, and marking what changed within a line.

nonisolated extension DiffLine {
    /// The patch with lines that differ only in whitespace shown as unchanged. GitHub's file listing can't be
    /// asked for this, so it is worked out here. Line numbers stay those of the real files.
    static func ignoringWhitespace(_ lines: [DiffLine]) -> [DiffLine] {
        var result: [DiffLine] = []
        var block: [DiffLine] = []

        func flush() {
            result += matched(block)
            block = []
        }

        for line in lines {
            switch line.kind {
            case .addition, .deletion, .note: block.append(line)
            case .context, .hunk:
                flush()
                result.append(line)
            }
        }
        flush()
        return result
    }

    /// One run of changed lines, with those that only moved their whitespace joined into one unchanged line.
    private static func matched(_ block: [DiffLine]) -> [DiffLine] {
        let removed = block.filter { $0.kind == .deletion }
        let added = block.filter { $0.kind == .addition }
        guard !removed.isEmpty, !added.isEmpty else { return block }
        func bare(_ line: DiffLine) -> String { String(line.text.dropFirst().filter { !$0.isWhitespace }) }

        var gone: Set<Int> = [], fresh: Set<Int> = []
        for change in added.map(bare).difference(from: removed.map(bare)) {
            switch change {
            case .remove(let offset, _, _): gone.insert(offset)
            case .insert(let offset, _, _): fresh.insert(offset)
            }
        }
        let keptOld = removed.indices.filter { !gone.contains($0) }
        let keptNew = added.indices.filter { !fresh.contains($0) }
        guard !keptOld.isEmpty else { return block }

        // "No newline at end of file" belongs to the line above it.
        var notes: [DiffLine.ID: [DiffLine]] = [:]
        var above: DiffLine.ID?
        for line in block {
            if line.kind != .note { above = line.id } else if let above { notes[above, default: []].append(line) }
        }
        func withNotes(_ lines: ArraySlice<DiffLine>) -> [DiffLine] {
            lines.flatMap { [$0] + (notes[$0.id] ?? []) }
        }

        var result: [DiffLine] = []
        var nextOld = 0, nextNew = 0
        for (old, new) in zip(keptOld, keptNew) {
            result += withNotes(removed[nextOld..<old]) + withNotes(added[nextNew..<new])
            var line = DiffLine(id: added[new].id, kind: .context, text: " " + added[new].text.dropFirst(),
                                old: removed[old].old, new: added[new].new)
            line.hunk = added[new].hunk
            result.append(line)
            (nextOld, nextNew) = (old + 1, new + 1)
        }
        return result + withNotes(removed[nextOld...]) + withNotes(added[nextNew...])
    }
}

/// The stretches of changed lines that differ from the line they replaced.
nonisolated enum WordDiff {
    /// Lines longer than this aren't compared.
    static let longestLine = 1000
    /// Lines sharing less than this much of their text are different lines, and marking nearly all of both says nothing.
    static let leastShared = 0.4

    /// By line id, in characters counted from after the marker. Removed and added lines are compared in the
    /// order they are set side by side.
    static func ranges(in lines: [DiffLine], ignoringWhitespace: Bool = false) -> [DiffLine.ID: [Range<Int>]] {
        var result: [DiffLine.ID: [Range<Int>]] = [:]
        for case .pair(let left?, let right?) in SplitRow.pairing(lines) where left.kind == .deletion {
            guard let changed = compare(String(left.text.dropFirst()), String(right.text.dropFirst()),
                                        ignoringWhitespace: ignoringWhitespace) else { continue }
            if !changed.old.isEmpty { result[left.id] = changed.old }
            if !changed.new.isEmpty { result[right.id] = changed.new }
        }
        return result
    }

    /// Nil when the lines are too long or have too little in common to be worth marking.
    static func compare(_ old: String, _ new: String, ignoringWhitespace: Bool = false)
        -> (old: [Range<Int>], new: [Range<Int>])? {
        guard old.count <= longestLine, new.count <= longestLine else { return nil }
        let before = tokens(old), after = tokens(new)
        var gone: Set<Int> = [], fresh: Set<Int> = []
        for change in after.difference(from: before) {
            switch change {
            case .remove(let offset, _, _): gone.insert(offset)
            case .insert(let offset, _, _): fresh.insert(offset)
            }
        }
        // Indentation in common doesn't make two lines alike.
        func solid(_ tokens: [String], without changed: Set<Int>) -> Int {
            tokens.indices.filter { !changed.contains($0) && !isSpace(tokens[$0]) }.reduce(0) { $0 + tokens[$1].count }
        }
        let longer = max(solid(before, without: []), solid(after, without: []))
        guard longer > 0, Double(solid(before, without: gone)) / Double(longer) >= leastShared else { return nil }

        func spans(_ tokens: [String], _ changed: Set<Int>) -> [Range<Int>] {
            var spans: [Range<Int>] = []
            var position = 0
            for (index, token) in tokens.enumerated() {
                let end = position + token.count
                if changed.contains(index) && !(ignoringWhitespace && isSpace(token)) {
                    if let last = spans.last, last.upperBound == position {
                        spans[spans.count - 1] = last.lowerBound..<end
                    } else {
                        spans.append(position..<end)
                    }
                }
                position = end
            }
            return spans
        }
        return (spans(before, gone), spans(after, fresh))
    }

    /// Words, runs of whitespace, and every other character on its own.
    static func tokens(_ text: String) -> [String] {
        func kind(_ character: Character) -> Int? {
            if character.isLetter || character.isNumber || character == "_" { return 0 }
            return character.isWhitespace ? 1 : nil
        }
        var result: [String] = []
        var previous: Int?
        for character in text {
            let current = kind(character)
            if let current, current == previous {
                result[result.count - 1].append(character)
            } else {
                result.append(String(character))
            }
            previous = current
        }
        return result
    }

    private static func isSpace(_ token: String) -> Bool { token.first?.isWhitespace == true }
}
