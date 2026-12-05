import Foundation
import Testing
@testable import PRime

private let patch = """
@@ -10,4 +10,5 @@ func greet()
 let name = "a"
-print(name)
-print("bye")
+print(name, terminator: "")
 done()
+extra()
\\ No newline at end of file
@@ -40 +41 @@
-old
+new
"""

struct DiffParsingTests {
    let lines = DiffLine.parse(patch)

    @Test func classifiesEveryLine() {
        #expect(lines.map(\.kind) == [.hunk, .context, .deletion, .deletion, .addition, .context, .addition, .note,
                                      .hunk, .deletion, .addition])
        #expect(lines.map(\.id) == Array(0..<11))
    }

    @Test func numbersBothSides() {
        #expect(lines.map(\.old) == [nil, 10, 11, 12, nil, 13, nil, nil, nil, 40, nil])
        #expect(lines.map(\.new) == [nil, 10, nil, nil, 11, 12, 13, nil, nil, nil, 41])
    }

    @Test func countsHunks() {
        #expect(lines.map(\.hunk) == [1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2])
    }

    @Test func keepsTheMarkerInTheText() {
        #expect(lines[2].text == "-print(name)")
        #expect(lines[7].text == "\\ No newline at end of file")
    }

    @Test func anchorsCommentsOnTheSideThatHasTheLine() {
        #expect(lines[0].anchor == nil)
        #expect(lines[2].anchor?.side == .left)
        #expect(lines[2].anchor?.line == 11)
        #expect(lines[1].anchor?.side == .right)
        #expect(lines[4].anchor?.line == 11)
        #expect(lines[7].anchor == nil)
        #expect(lines[2].matches(.left, 11))
        #expect(!lines[2].matches(.right, 11))
    }

    @Test func buildsAndExtendsARangeWithinOneHunk() throws {
        let start = try #require(LineRange(path: "a.swift", line: lines[2]))
        #expect(start.label == "Line 11 (removed)")
        let range = try #require(start.extended(to: lines[4], in: lines))
        #expect(range.label == "Lines 11 (removed) to 11")
        #expect(range.indices(in: lines) == 2...4)
        #expect(start.extended(to: lines[10], in: lines) == nil)
        #expect(start.extended(to: lines[0], in: lines) == nil)
        #expect(LineRange(path: "a.swift", line: lines[0]) == nil)
    }
}

struct SplitDiffTests {
    @Test func setsRemovalsBesideTheAdditionsThatReplaceThem() {
        let rows = SplitRow.pairing(DiffLine.parse(patch))
        let shape = rows.map { row -> String in
            switch row {
            case .full(let line): "full \(line.id)"
            case .pair(let left, let right): "\(left.map { "\($0.id)" } ?? "-")|\(right.map { "\($0.id)" } ?? "-")"
            }
        }
        #expect(shape == ["full 0", "1|1", "2|4", "3|-", "5|5", "-|6", "full 7", "full 8", "9|10"])
        #expect(Set(rows.map(\.id)).count == rows.count)
        #expect(rows[2].contains(4))
        #expect(!rows[2].contains(3))
    }

    @Test func removalsAfterAdditionsBeginANewBlock() {
        let rows = SplitRow.pairing(DiffLine.parse("+a\n-b"))
        #expect(rows.count == 2)
    }
}

struct ChangedFileTests {
    @Test(arguments: ["package-lock.json", "web/yarn.lock", "Package.resolved", "dist/app.min.js",
                      "api/service.pb.go", "lib/model.generated.swift"])
    func recognisesGeneratedFiles(_ name: String) {
        #expect(makeFile(name).isGenerated)
        #expect(makeFile(name).deferralReason == "Generated file")
    }

    @Test(arguments: ["Package.swift", "src/lock.js", "generated/readme.md"])
    func leavesOrdinaryFilesAlone(_ name: String) {
        #expect(!makeFile(name).isGenerated)
        #expect(makeFile(name).deferralReason == nil)
    }

    @Test func defersLargeDiffsOnlyBeyondTheThreshold() {
        #expect(makeFile("a.swift", additions: 600, deletions: 400).deferralReason == nil)
        #expect(makeFile("a.swift", additions: 600, deletions: 401).deferralReason == "Large diff")
        #expect(makeFile("a.swift", additions: 5000, patch: nil).deferralReason == nil)
    }

    @Test func treeListsFoldersFirstAndJoinsLoneFolders() {
        let tree = FileTree(files: ["z.md", "Sources/App/Views/b10.swift", "Sources/App/Views/b2.swift", "docs/a.md"]
            .map { makeFile($0) })
        let rows = tree.rows(collapsed: [])
        #expect(rows.map(\.name) == ["docs", "a.md", "Sources/App/Views", "b2.swift", "b10.swift", "z.md"])
        #expect(rows.map(\.depth) == [0, 1, 0, 1, 1, 0])
        #expect(tree.files.map(\.filename)
                == ["docs/a.md", "Sources/App/Views/b2.swift", "Sources/App/Views/b10.swift", "z.md"])
        #expect(tree.rows(collapsed: ["Sources/App/Views/"]).map(\.name)
                == ["docs", "a.md", "Sources/App/Views", "z.md"])
    }
}
