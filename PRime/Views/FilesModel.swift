import SwiftUI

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
    @ObservationIgnored var topFile: String?
    /// Counts the requests to scroll to the selected file.
    private(set) var scrollRequest = 0
    /// Paths whose tick is on its way to GitHub.
    private var sending: Set<String> = []

    var viewedCount: Int { files.count { viewed?[$0.filename] == .viewed } }

    func update(files: [ChangedFile], viewed: [String: ViewedState]?) {
        tree = FileTree(files: files)
        self.files = tree.files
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
