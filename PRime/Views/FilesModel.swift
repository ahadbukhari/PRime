import SwiftUI

nonisolated struct ReviewPosition: Codable, Equatable, Sendable {
    var path: String?
    var filePages = DetailDepth().filePages
    var showsFiles = false
}

/// What the Files tab remembers while its pull request is open: parsed diffs, what is folded, and the ticks.
@Observable
final class FilesModel {
    /// In the order the tree shows them.
    private(set) var files: [ChangedFile] = []
    private(set) var tree = FileTree(files: [])
    private(set) var diffs: [String: PreparedDiff] = [:]
    /// Nil until GitHub has said, and when it couldn't.
    private(set) var viewed: [String: ViewedState]?
    /// Files opened or folded by hand; the others follow their tick.
    private var expanded: [String: Bool] = [:]
    /// Large and generated files that were asked for.
    var requested: Set<String> = []
    /// Long diffs shown to the end.
    var showsAll: Set<String> = []
    var collapsedFolders: Set<String> = []
    var filter = ""
    /// Whether the tree was opened or closed by hand; otherwise it follows the room there is.
    var showsTree: Bool?
    /// The file last picked in the tree.
    private(set) var selected: String?
    /// The file whose header was last pinned at the top, to return to when the layout changes.
    var topFile: String?
    /// Counts the requests to scroll to the selected file.
    private(set) var scrollRequest = 0
    /// The destination while its file is being brought on screen and its diff prepared.
    private(set) var threadTarget: ReviewThread?
    private var lastThread: ReviewThread?
    /// Paths whose tick is on its way to GitHub.
    private(set) var sending: Set<String> = []

    var currentFile: String? { topFile ?? selected ?? files.first?.filename }

    var nextUnviewedFile: String? {
        guard let viewed else { return nil }
        let start = files.firstIndex { $0.filename == currentFile } ?? 0
        let later = files.dropFirst(start + 1)
        let earlier = files.prefix(start)
        return later.first { viewed[$0.filename] != .viewed }?.filename
            ?? earlier.first { viewed[$0.filename] != .viewed }?.filename
    }

    func nextUnresolvedThread(in threads: [ReviewThread]) -> ReviewThread? {
        let order = Dictionary(files.enumerated().map { ($0.element.filename, $0.offset) }, uniquingKeysWith: min)
        let candidates = threads.filter { !$0.isResolved && !$0.isOutdated && order[$0.path] != nil }
            .sorted {
                (order[$0.path] ?? 0, $0.line ?? Int.max, $0.id)
                    < (order[$1.path] ?? 0, $1.line ?? Int.max, $1.id)
            }
        if let lastThread, lastThread.path == currentFile,
           let index = candidates.firstIndex(where: { $0.id == lastThread.id }) {
            return candidates.dropFirst(index + 1).first ?? candidates.first
        }
        let currentIndex = currentFile.flatMap { order[$0] } ?? 0
        return candidates.first { (order[$0.path] ?? 0) >= currentIndex } ?? candidates.first
    }

    func reveal(_ thread: ReviewThread) {
        reveal(thread.path)
        threadTarget = thread
        lastThread = thread
    }

    func finishJump(to threadID: String) {
        if threadTarget?.id == threadID { threadTarget = nil }
    }

    var viewedCount: Int { files.count { viewed?[$0.filename] == .viewed } }

    func update(files: [ChangedFile], viewed: [String: ViewedState]?) {
        tree = FileTree(files: files)
        self.files = tree.files
        if let topFile, !self.files.contains(where: { $0.filename == topFile }) { self.topFile = nil }
        if let selected, !self.files.contains(where: { $0.filename == selected }) { self.selected = nil }
        let patches = Dictionary(files.map { ($0.filename, $0.patch) }) { first, _ in first }
        diffs = diffs.filter { patches[$0.key] == $0.value.patch }
        guard var fresh = viewed else { return }
        // A tick still being sent is newer than what was just read.
        for path in sending { fresh[path] = self.viewed?[path] }
        // A file that changed since it was ticked opens again.
        for (path, state) in fresh where state == .dismissed && self.viewed?[path] == .viewed { expanded[path] = nil }
        self.viewed = fresh
    }

    /// The parsed diff of a file, if it is the one wanted.
    func diff(of file: ChangedFile, ignoringWhitespace: Bool) -> PreparedDiff? {
        diffs[file.filename].flatMap { $0.patch == file.patch && $0.ignoresWhitespace == ignoringWhitespace ? $0 : nil }
    }

    func prepare(_ file: ChangedFile, ignoringWhitespace: Bool) async {
        guard let patch = file.patch, diff(of: file, ignoringWhitespace: ignoringWhitespace) == nil else { return }
        let prepared = await PreparedDiff.make(patch: patch, path: file.filename, ignoringWhitespace: ignoringWhitespace)
        // The setting changed meanwhile.
        guard !Task.isCancelled else { return }
        diffs[file.filename] = prepared
    }

    func isExpanded(_ file: ChangedFile) -> Bool {
        expanded[file.filename] ?? (viewed?[file.filename] != .viewed)
    }

    func toggle(_ file: ChangedFile) {
        expanded[file.filename] = !isExpanded(file)
    }

    func reveal(_ path: String) {
        expanded[path] = true
        scroll(to: path)
    }

    func scroll(to path: String) {
        selected = path
        topFile = path
        lastThread = nil
        threadTarget = nil
        scrollRequest += 1
    }

    /// Ticks or unticks a file at once, then tells GitHub; if it refuses, the tick goes back.
    func toggleViewed(_ file: ChangedFile, item: WorkItem, store: AppStore, failed: @escaping (String) -> Void) {
        let path = file.filename
        guard let before = viewed?[path] ?? (viewed == nil ? nil : .unviewed) else { return }
        let wanted = before != .viewed
        viewed?[path] = wanted ? .viewed : .unviewed
        expanded[path] = !wanted
        // Sample data is only ticked on screen. A request already running picks up the change.
        guard !store.isDemo, sending.insert(path).inserted else { return }
        Task {
            var confirmed = before
            do {
                while (viewed?[path] == .viewed) != (confirmed == .viewed) {
                    let next = viewed?[path] == .viewed
                    try await store.service.setViewed(next, path: path, of: item)
                    confirmed = next ? .viewed : .unviewed
                }
                viewed?[path] = confirmed
            } catch {
                viewed?[path] = confirmed
                expanded[path] = confirmed != .viewed
                failed("Couldn't update “viewed” for \(path). \(error.localizedDescription)")
            }
            sending.remove(path)
        }
    }
}
