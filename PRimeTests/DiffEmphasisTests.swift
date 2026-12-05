import Foundation
import Testing
@testable import PRime

struct IgnoreWhitespaceTests {
    private func shape(_ patch: String) -> [String] {
        DiffLine.ignoringWhitespace(DiffLine.parse(patch))
            .map { "\($0.old.map(String.init) ?? "-") \($0.new.map(String.init) ?? "-") \($0.text)" }
    }

    @Test func showsReindentedLinesAsUnchanged() {
        #expect(shape("@@ -1,2 +1,3 @@\n-let a = 1\n-let b = 2\n+if x {\n+    let a = 1\n+    let b = 3")
                == ["- - @@ -1,2 +1,3 @@", "- 1 +if x {", "1 2      let a = 1", "2 - -let b = 2", "- 3 +    let b = 3"])
    }

    @Test func leavesRealChangesAlone() {
        let lines = DiffLine.parse("@@ -1 +1 @@\n-one\n+two\n context")
        #expect(DiffLine.ignoringWhitespace(lines) == lines)
    }

    @Test func dropsTheNoteOfALineThatOnlyGainedItsNewline() {
        #expect(shape("@@ -1 +1 @@\n-end\n\\ No newline at end of file\n+end") == ["- - @@ -1 +1 @@", "1 1  end"])
    }

    @Test func keepsTheLineIdsDistinctAndTheHunk() {
        let lines = DiffLine.ignoringWhitespace(DiffLine.parse("@@ -1,2 +1,2 @@\n- a\n-b\n+a\n+c"))
        #expect(Set(lines.map(\.id)).count == lines.count)
        #expect(lines.allSatisfy { $0.hunk == 1 })
    }

    @Test func commentsOnTheOldLineStillFindTheirPlace() {
        let lines = DiffLine.ignoringWhitespace(DiffLine.parse("@@ -7 +9 @@\n-  a\n+a"))
        #expect(lines[1].matches(.left, 7))
        #expect(lines[1].matches(.right, 9))
        #expect(lines[1].anchor?.side == .right)
    }
}

struct WhitespaceOnlyTests {
    @Test(arguments: [("@@ -1 +1 @@\n-  a\n+a", true, true), ("@@ -1 +1 @@\n-  a\n+a", false, false),
                      ("@@ -1 +1 @@\n-a\n+b", true, false)])
    func knowsWhenNothingElseChanged(_ patch: String, _ ignoring: Bool, _ expected: Bool) async {
        let diff = await PreparedDiff.make(patch: patch, path: "a.swift", ignoringWhitespace: ignoring)
        #expect(diff.hasOnlyWhitespaceChanges == expected)
    }
}

struct WordDiffTests {
    private func marked(_ text: String, _ ranges: [Range<Int>]) -> [String] {
        let characters = Array(text)
        return ranges.map { String(characters[$0]) }
    }

    @Test func splitsIntoWordsSpacesAndSymbols() {
        #expect(WordDiff.tokens("a_1 +=  b()") == ["a_1", " ", "+", "=", "  ", "b", "(", ")"])
    }

    @Test func marksOnlyWhatChanged() throws {
        let old = "let total = count + 1", new = "let total = items.count + 2"
        let changed = try #require(WordDiff.compare(old, new))
        #expect(marked(old, changed.old) == ["1"])
        #expect(marked(new, changed.new) == ["items.", "2"])
    }

    @Test func marksNothingBetweenUnrelatedLines() {
        #expect(WordDiff.compare("    return nil", "    print(\"hello\")") == nil)
        #expect(WordDiff.compare("", "") == nil)
        let long = String(repeating: "a ", count: WordDiff.longestLine)
        #expect(WordDiff.compare(long, long) == nil)
    }

    @Test func canLeaveWhitespaceUnmarked() throws {
        let changed = try #require(WordDiff.compare("call(a,b)", "call(a, c)", ignoringWhitespace: true))
        #expect(marked("call(a, c)", changed.new) == ["c"])
    }

    @Test func comparesTheLinesThatStandSideBySide() {
        let ranges = WordDiff.ranges(in: DiffLine.parse("@@ -1,2 +1,2 @@\n-let a = 1\n-x\n+let a = 2\n+y\n+extra"))
        #expect(ranges == [1: [8..<9], 3: [8..<9]])
    }
}
