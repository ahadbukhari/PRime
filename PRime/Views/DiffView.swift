import SwiftUI

/// The comment being typed on the diff, and the review summary that goes with the pending ones.
@Observable
final class ReviewComposer {
    var range: LineRange?
    var text = ""
    /// Set while a pending comment is being rewritten.
    var editing: DraftComment.ID?
    var summary = ""
    /// Replies being typed on the diff, and threads opened or folded by hand, by thread id.
    var replies: [String: String] = [:]
    var openThreads: [String: Bool] = [:]

    func close() {
        (range, text, editing) = (nil, "", nil)
    }

    /// Starts a comment on a line, or with `extending` stretches the open one to it.
    /// What was already typed moves along, unless it belongs to a pending comment.
    func select(_ line: DiffLine, path: String, in lines: [DiffLine], extending: Bool) {
        if extending, let range, range.path == path, let longer = range.extended(to: line, in: lines) {
            self.range = longer
            return
        }
        if editing != nil { close() }
        range = LineRange(path: path, line: line)
    }

    func edit(_ draft: DraftComment) {
        (range, text, editing) = (draft.range, draft.body, draft.id)
    }
}

/// What the diff needs to show comments and take new ones.
struct DiffReview {
    let item: WorkItem
    let store: AppStore
    let composer: ReviewComposer
    var threads: [ReviewThread] = []
    /// Pending comments can be written once the diff has loaded.
    var canWrite = false
    /// Whether anything may be sent to GitHub now.
    var canPost = false
    var canMarkViewed = true
    var actions = CommentActions()
    var postNow: (LineRange, String) -> Void = { _, _ in }

    var drafts: [DraftComment] { store.reviewDrafts[item.id]?.comments ?? [] }

    /// Comments shown on each file's diff, pending ones included.
    var commentCounts: [String: Int] {
        var counts: [String: Int] = [:]
        for thread in threads where !thread.isOutdated { counts[thread.path, default: 0] += thread.comments.count }
        for draft in drafts { counts[draft.range.path, default: 0] += 1 }
        return counts
    }
}

/// The Files tab: a tree of the changed files beside their diffs.
struct FilesView: View {
    let item: WorkItem
    let model: FilesModel
    let isLoading: Bool
    /// What of the pull request wasn't fetched.
    var detail: ItemDetail?
    let paging: DetailPaging
    let filePages: Int
    let review: DiffReview
    let failed: (String) -> Void

    @AppStorage("diffStyle") private var style = DiffStyle.unified
    @AppStorage("diffIgnoresWhitespace") private var ignoresWhitespace = false
    @AppStorage("fileTreeWidth") private var treeWidth = 230.0
    @State private var width: CGFloat = 800

    fileprivate static let space = "diffs"

    private var showsTree: Bool { !model.files.isEmpty && (model.showsTree ?? (width >= 560)) }

    var body: some View {
        VStack(spacing: 0) {
            controls
            Rectangle().fill(Theme.line).frame(height: 1)
            missing
            HStack(spacing: 0) {
                if showsTree {
                    // The diff always keeps most of the room.
                    let range: ClosedRange<Double> = 160...max(160, min(420, Double(width) * 0.45))
                    FileTreeView(model: model, review: review)
                        .frame(width: min(max(treeWidth, range.lowerBound), range.upperBound))
                    ResizeHandle(width: $treeWidth, range: range)
                }
                diffs
            }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .onChange(of: model.currentFile, initial: true) { savePosition() }
        .onChange(of: filePages) { savePosition() }
    }

    private func savePosition() {
        guard let path = model.currentFile else { return }
        let position = ReviewPosition(path: path, filePages: filePages, showsFiles: true)
        guard review.store.reviewPositions[item.id] != position else { return }
        review.store.reviewPositions[item.id] = position
        review.store.saveWorkspace()
    }

    private var controls: some View {
        let nextFile = model.nextUnviewedFile
        let nextThread = model.nextUnresolvedThread(in: review.threads)
        return HStack(spacing: 10) {
            Button("File Tree", systemImage: "sidebar.left") { model.showsTree = !showsTree }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(model.files.isEmpty)
                .help(showsTree ? "Hide the file tree" : "Show the file tree")
            if model.viewed != nil && !model.files.isEmpty {
                ProgressView(value: Double(model.viewedCount), total: Double(model.files.count))
                    .frame(width: 60)
                    .accessibilityHidden(true)
                Text("\(model.viewedCount) of \(model.files.count) viewed")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button("Next Unviewed File", systemImage: "doc.badge.ellipsis") {
                if let nextFile { model.reveal(nextFile) }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .keyboardShortcut("f", modifiers: [.command, .option])
            .disabled(nextFile == nil)
            .help("Next unviewed file (⌥⌘F)")
            Button("Next Unresolved Thread", systemImage: "bubble.right") {
                guard let nextThread else { return }
                review.composer.openThreads[nextThread.id] = true
                model.reveal(nextThread)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .keyboardShortcut("t", modifiers: [.command, .option])
            .disabled(nextThread == nil)
            .help("Next unresolved thread in loaded diffs (⌥⌘T)")
            Toggle("Hide Whitespace", isOn: $ignoresWhitespace)
                .toggleStyle(.checkbox)
                .font(.caption)
                .fixedSize()
                .help("Show lines that differ only in whitespace as unchanged")
            Picker("Diff layout", selection: $style) {
                Image(systemName: "rectangle").tag(DiffStyle.unified).help("Unified").accessibilityLabel("Unified")
                Image(systemName: "rectangle.split.2x1").tag(DiffStyle.split).help("Side by Side")
                    .accessibilityLabel("Side by Side")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var diffs: some View {
        if model.files.isEmpty {
            Group {
                if isLoading { ProgressView() } else { Text("No changed files").foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    // One lazy list of lines, so only what is on screen gets built.
                    LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                        ForEach(model.files) { file in
                            FileSection(item: item, file: file, style: style, ignoresWhitespace: ignoresWhitespace,
                                        model: model, review: review, failed: failed) { threadID, destination in
                                proxy.scrollTo(destination, anchor: .center)
                                model.finishJump(to: threadID)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                }
                .coordinateSpace(.named(Self.space))
                .onChange(of: model.scrollRequest, initial: true) {
                    guard let path = model.currentFile else { return }
                    proxy.scrollTo(path, anchor: .top)
                }
                // The other layout has rows of other heights, so go back to the file being read.
                .onChange(of: [style == .split, ignoresWhitespace]) {
                    guard let path = model.topFile else { return }
                    Task { proxy.scrollTo(path, anchor: .top) }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    /// Above the diffs, where it is seen without scrolling to their end.
    @ViewBuilder
    private var missing: some View {
        if let detail, detail.unloadedFiles > 0 || detail.unloadedThreads > 0 {
            VStack(alignment: .leading, spacing: 4) {
                if detail.unloadedFiles > 0 {
                    let limit = detail.canLoadMoreFiles ? "" : " GitHub lists no more than these here."
                    MoreNotice(message: "\(detail.files.count) of \(detail.totalFiles) changed files loaded.\(limit)",
                               action: detail.canLoadMoreFiles ? "Load more files" : nil,
                               isLoading: paging.isLoading, load: paging.moreFiles,
                               url: item.url?.appending(path: "files"))
                }
                if detail.unloadedThreads > 0 {
                    MoreNotice(message: "\(counted(detail.unloadedThreads, "older code thread")) not loaded.",
                               action: "Load older", isLoading: paging.isLoading, load: paging.olderThreads)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }
}

/// One row below a file's header.
private enum DiffEntry: Identifiable {
    case line(DiffLine, isSelected: Bool)
    case split(SplitRow, selected: ClosedRange<DiffLine.ID>?)
    /// Comments under a line. In a side-by-side diff each sits under its own side.
    case annotations(id: String, [Annotation])

    var id: String {
        switch self {
        case .line(let line, _): "l\(line.id)"
        case .split(let row, _): row.id
        case .annotations(let id, _): id
        }
    }
}

private struct AnnotationPosition: Hashable {
    let path: String
    let rowID: String?
}

/// A file's pinned header and, when open, its diff.
private struct FileSection: View {
    let item: WorkItem
    let file: ChangedFile
    let style: DiffStyle
    let ignoresWhitespace: Bool
    let model: FilesModel
    let review: DiffReview
    let failed: (String) -> Void
    let jumpToThread: (String, AnnotationPosition) -> Void

    /// Very long patches start truncated.
    private static let limit = 600

    private var threads: [ReviewThread] { review.threads.filter { $0.path == file.filename && !$0.isOutdated } }
    private var drafts: [DraftComment] { review.drafts.filter { $0.range.path == file.filename } }

    var body: some View {
        // The gap above is part of the section, so scrolling to a file leaves its header clear.
        Section {
            if model.isExpanded(file) {
                content
                Color.clear.frame(height: 8).cardSlice(.bottom)
            }
        } header: {
            header
                .padding(.top, 12)
                .background(Theme.surface)
                .onGeometryChange(for: Bool.self) { abs($0.frame(in: .named(FilesView.space)).minY) < 1 } action: {
                    if $0 && model.threadTarget == nil { model.topFile = file.filename }
                }
                .task(id: threadJump) {
                    guard let jump = threadJump else { return }
                    await Task.yield()
                    guard !Task.isCancelled, model.threadTarget?.id == jump.threadID else { return }
                    jumpToThread(jump.threadID, jump.position)
                }
        }
    }

    private var header: some View {
        let isExpanded = model.isExpanded(file)
        let viewed = model.viewed?[file.filename]
        let comments = threads.reduce(0) { $0 + $1.comments.count } + drafts.count
        return HStack(spacing: 8) {
            Button {
                model.toggle(file)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right").frame(width: 12)
                    Text(file.previous_filename.map { "\($0) → \(file.filename)" } ?? file.filename)
                        .font(.callout.monospaced())
                        .lineLimit(1)
                        .truncationMode(.head)
                        .help(file.filename)
                    if file.status != "modified" { Pill(text: file.status, color: file.statusColor) }
                    if viewed == .dismissed { Pill(text: "Changed since viewed", color: .orange) }
                    Spacer(minLength: 4)
                    if comments > 0 {
                        Label("\(comments)", systemImage: "bubble.right").foregroundStyle(.secondary)
                    }
                    Text("+\(file.additions)").foregroundStyle(.green)
                    Text("−\(file.deletions)").foregroundStyle(.red)
                }
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if model.sending.contains(file.filename) {
                ProgressView().controlSize(.mini)
                    .accessibilityLabel("Saving viewed status")
                    .help("Saving viewed status…")
            }
            Toggle("Viewed", isOn: Binding { viewed == .viewed } set: { _ in
                let wasOpen = model.isExpanded(file)
                model.toggleViewed(file, item: item, store: review.store, failed: failed)
                // Folding a file away from under its pinned header would otherwise lose the place.
                if wasOpen && !model.isExpanded(file) { model.scroll(to: file.filename) }
            })
            .toggleStyle(.checkbox)
            .fixedSize()
            .disabled(model.viewed == nil || !review.canMarkViewed)
            .help(model.viewed == nil ? "GitHub didn't say which files you have viewed." : "Mark this file as viewed on GitHub")
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, 10)
        .frame(height: 36)
        .cardSlice(isExpanded ? .top : .whole, fill: Theme.canvas)
        .contextMenu {
            Button("Copy Path") { Pasteboard.copy(file.filename) }
        }
    }

    private struct ThreadJump: Equatable {
        let threadID: String
        let position: AnnotationPosition
    }

    private var loosePosition: AnnotationPosition {
        AnnotationPosition(path: file.filename, rowID: nil)
    }

    private var threadJump: ThreadJump? {
        guard let target = model.threadTarget, target.path == file.filename,
              threads.contains(where: { $0.id == target.id }) else { return nil }

        let loose = ThreadJump(threadID: target.id, position: loosePosition)
        if file.patch == nil || (file.deferralReason != nil && !model.requested.contains(file.filename)) {
            return loose
        }
        guard let diff = model.diff(of: file, ignoringWhitespace: ignoresWhitespace) else { return nil }
        let shown = displayedLines(of: diff)
        guard let number = target.line, let line = shown.first(where: { $0.matches(target.side, number) }) else {
            return loose
        }
        let rowID: String
        if style == .split {
            guard let row = displayedSplitRows(shown, of: diff).first(where: { $0.contains(line.id) }) else { return loose }
            rowID = "a" + row.id
        } else {
            rowID = "a\(line.id)"
        }
        return ThreadJump(threadID: target.id, position: AnnotationPosition(path: file.filename, rowID: rowID))
    }

    @ViewBuilder
    private var content: some View {
        if let reason = file.deferralReason, !model.requested.contains(file.filename) {
            HStack(spacing: 10) {
                Text("\(reason) · \(file.additions + file.deletions) changed lines")
                    .foregroundStyle(.secondary)
                Button("Load Diff") { model.requested.insert(file.filename) }.buttonStyle(.link)
            }
            .font(.caption)
            .padding(12)
            .frame(maxWidth: .infinity)
            .cardSlice(.middle)
            leftovers
        } else if file.patch != nil {
            if let diff = model.diff(of: file, ignoringWhitespace: ignoresWhitespace) {
                lines(of: diff)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .padding(12)
                    .frame(maxWidth: .infinity)
                    .cardSlice(.middle)
                    .task(id: [file.patch, ignoresWhitespace ? "-w" : ""]) {
                        await model.prepare(file, ignoringWhitespace: ignoresWhitespace)
                    }
            }
        } else {
            Text(file.status == "renamed" && file.additions + file.deletions == 0
                 ? "File renamed without changes." : "Binary file or diff too large to display.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardSlice(.middle)
            leftovers
        }
    }

    /// Comments on a file whose lines aren't being shown.
    @ViewBuilder
    private var leftovers: some View {
        let all = threads.map(Annotation.thread) + drafts.map(Annotation.draft)
        if !all.isEmpty { annotations(all).id(loosePosition) }
    }

    private func displayedLines(of diff: PreparedDiff) -> [DiffLine] {
        model.showsAll.contains(file.filename) ? diff.lines : Array(diff.lines.prefix(Self.limit))
    }

    private func displayedSplitRows(_ shown: [DiffLine], of diff: PreparedDiff) -> [SplitRow] {
        shown.count == diff.lines.count ? diff.splitRows : SplitRow.pairing(shown)
    }

    @ViewBuilder
    private func lines(of diff: PreparedDiff) -> some View {
        let shown = displayedLines(of: diff)
        let placed = Placement(lines: shown, threads: threads, drafts: drafts,
                               composing: review.composer.range.flatMap { $0.path == file.filename ? $0 : nil },
                               editing: review.composer.editing)
        let entries = style == .unified ? unified(shown, placed)
            : split(displayedSplitRows(shown, of: diff), placed)

        if diff.hasOnlyWhitespaceChanges {
            Text("Only whitespace changed in this file.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardSlice(.middle)
        }
        ForEach(entries) { entry in
            switch entry {
            case .line(let line, let isSelected):
                DiffCell(line: line, spans: diff.colors[line.id], changed: diff.emphasis[line.id],
                         numbers: [line.old, line.new],
                         isSelected: isSelected, canComment: review.canWrite && line.anchor != nil) {
                    select(line, in: diff, extending: $0)
                }
                .cardSlice(.middle)
            case .split(let row, let selected):
                splitRow(row, selected: selected, diff: diff)
                    .cardSlice(.middle)
            case .annotations(let id, let list):
                Group {
                    if style == .unified {
                        annotations(list)
                    } else {
                        sidedAnnotations(list)
                    }
                }
                .id(AnnotationPosition(path: file.filename, rowID: id))
            }
        }
        if diff.lines.count > shown.count {
            Button("Show \(diff.lines.count - shown.count) more lines") { model.showsAll.insert(file.filename) }
                .buttonStyle(.link)
                .font(.caption)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardSlice(.middle)
        }
        if !placed.loose.isEmpty {
            annotations(placed.loose).id(loosePosition)
        }
    }

    private func unified(_ lines: [DiffLine], _ placed: Placement) -> [DiffEntry] {
        lines.flatMap { line -> [DiffEntry] in
            let row = DiffEntry.line(line, isSelected: placed.selected?.contains(line.id) == true)
            guard let attached = placed.attached[line.id] else { return [row] }
            return [row, .annotations(id: "a\(line.id)", attached)]
        }
    }

    private func split(_ rows: [SplitRow], _ placed: Placement) -> [DiffEntry] {
        // The comment box goes under the last row it covers: side by side, that needn't be the row of its last line.
        let composerRow = placed.selected.flatMap { covered in
            rows.lastIndex { row in covered.contains { row.contains($0) } }
        }
        return rows.enumerated().flatMap { index, row -> [DiffEntry] in
            let ids: [DiffLine.ID] = switch row {
            case .full(let line): [line.id]
            case .pair(let left, let right):
                left?.id == right?.id ? [left?.id].compactMap { $0 } : [left?.id, right?.id].compactMap { $0 }
            }
            var attached = ids.flatMap { placed.attached[$0] ?? [] }.filter { !$0.isComposer }
            if index == composerRow { attached.append(.composer) }
            let entry = DiffEntry.split(row, selected: placed.selected)
            return attached.isEmpty ? [entry] : [entry, .annotations(id: "a" + row.id, attached)]
        }
    }

    private func select(_ line: DiffLine, in diff: PreparedDiff, extending: Bool) {
        review.composer.select(line, path: file.filename, in: diff.lines, extending: extending)
    }

    @ViewBuilder
    private func splitRow(_ row: SplitRow, selected: ClosedRange<DiffLine.ID>?, diff: PreparedDiff) -> some View {
        switch row {
        case .full(let line):
            DiffCell(line: line, spans: nil, changed: nil, numbers: [nil], isSelected: false, canComment: false) { _ in }
        case .pair(let left, let right):
            HStack(spacing: 0) {
                half(left, side: .left, selected: selected, diff: diff)
                Rectangle().fill(Theme.line).frame(width: 1)
                half(right, side: .right, selected: selected, diff: diff)
            }
            // Both halves as tall as the one that wraps furthest.
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func half(_ line: DiffLine?, side: DiffSide, selected: ClosedRange<DiffLine.ID>?, diff: PreparedDiff) -> some View {
        if let line {
            // A comment on an unchanged line belongs to the new file, so only the right half offers one.
            DiffCell(line: line, spans: diff.colors[line.id], changed: diff.emphasis[line.id],
                     numbers: [side == .left ? line.old : line.new],
                     isSelected: selected?.contains(line.id) == true,
                     canComment: review.canWrite && line.anchor?.side == side) {
                select(line, in: diff, extending: $0)
            }
        } else {
            Color.primary.opacity(0.035)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func annotations(_ list: [Annotation]) -> some View {
        stack(list)
            .frame(maxWidth: 780, alignment: .leading)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSlice(.middle)
    }

    private func sidedAnnotations(_ list: [Annotation]) -> some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach([DiffSide.left, .right], id: \.self) { side in
                let own = list.filter { $0.side(composing: review.composer.range) == side }
                Group {
                    if own.isEmpty {
                        Color.clear.frame(height: 0)
                    } else {
                        stack(own).padding(8)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .cardSlice(.middle)
    }

    private func stack(_ list: [Annotation]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(list) { annotation in
                switch annotation {
                case .thread(let thread):
                    ThreadCard(thread: thread, itemAuthor: review.item.author, actions: review.actions,
                               reply: Binding { review.composer.replies[thread.id] ?? "" }
                                   set: { review.composer.replies[thread.id] = $0 },
                               expanded: Binding { review.composer.openThreads[thread.id] }
                                   set: { review.composer.openThreads[thread.id] = $0 })
                case .draft(let draft):
                    PendingComment(draft: draft, edit: { review.composer.edit(draft) },
                                   remove: { review.store.removeDraft(draft.id, from: review.item) })
                case .composer:
                    LineComposer(review: review)
                }
            }
        }
    }
}

private enum Annotation: Identifiable {
    case thread(ReviewThread)
    case draft(DraftComment)
    case composer

    var id: String {
        switch self {
        case .thread(let thread): thread.id
        case .draft(let draft): draft.id.uuidString
        case .composer: "composer"
        }
    }

    var isComposer: Bool {
        if case .composer = self { true } else { false }
    }

    func side(composing range: LineRange?) -> DiffSide {
        switch self {
        case .thread(let thread): thread.side
        case .draft(let draft): draft.range.side
        case .composer: range?.side ?? .right
        }
    }
}

/// Which comments go under which line of a file.
private struct Placement {
    var attached: [DiffLine.ID: [Annotation]] = [:]
    /// Comments whose line isn't among those shown.
    var loose: [Annotation] = []
    /// The lines the comment being written covers.
    var selected: ClosedRange<DiffLine.ID>?

    init(lines: [DiffLine], threads: [ReviewThread], drafts: [DraftComment],
         composing: LineRange?, editing: DraftComment.ID?) {
        for thread in threads {
            add(.thread(thread), at: thread.line.flatMap { number in lines.first { $0.matches(thread.side, number) } })
        }
        // The one being rewritten is shown as the composer instead.
        for draft in drafts where draft.id != editing {
            add(.draft(draft), at: draft.range.indices(in: lines).map { lines[$0.upperBound] })
        }
        if let composing {
            let covered = composing.indices(in: lines)
            selected = covered.map { lines[$0.lowerBound].id...lines[$0.upperBound].id }
            add(.composer, at: covered.map { lines[$0.upperBound] })
        }
    }

    private mutating func add(_ annotation: Annotation, at line: DiffLine?) {
        if let line {
            attached[line.id, default: []].append(annotation)
        } else {
            loose.append(annotation)
        }
    }
}

/// One line of a file: its number or numbers, the button that comments on it, and the code.
private struct DiffCell: View {
    let line: DiffLine
    let spans: [SyntaxSpan]?
    /// Stretches that differ from the line this one replaced, or was replaced by.
    let changed: [Range<Int>]?
    let numbers: [Int?]
    let isSelected: Bool
    let canComment: Bool
    let comment: (_ extending: Bool) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(numbers.enumerated()), id: \.offset) { number($0.element) }
            ZStack {
                if canComment {
                    Button {
                        comment(NSEvent.modifierFlags.contains(.shift))
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 15, height: 15)
                            .background(Theme.blue, in: .rect(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                    .opacity(hovering ? 1 : 0)
                    .help("Comment on this line. Shift-click to cover several lines.")
                    .accessibilityLabel("Comment on line \(line.anchor?.line ?? 0)\(line.anchor?.side == .left ? " (removed)" : "")")
                }
            }
            .frame(width: 22, height: 15)
            Text(code)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 10)
        }
        .font(.system(.caption, design: .monospaced))
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(isSelected ? Color.yellow.opacity(0.28) : DiffColor.background(for: line.text[...]))
        .onHover { hovering = $0 }
    }

    private var code: AttributedString {
        guard !line.text.isEmpty else { return " " }
        // Spans count from after the marker.
        var code = AttributedString(code: line.text, spans: spans ?? [], offset: 1)
        code.highlight(changed ?? [], offset: 1, color: (line.kind == .deletion ? Color.red : .green).opacity(0.28))
        return code
    }

    private func number(_ value: Int?) -> some View {
        Text(value.map(String.init) ?? "")
            .foregroundStyle(.tertiary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(width: 38, alignment: .trailing)
    }
}

extension AttributedString {
    /// A line of code with its spans coloured. `offset` skips characters the spans don't count, such as a diff's marker.
    init(code text: String, spans: [SyntaxSpan], offset: Int = 0) {
        // An empty line still needs its height.
        guard !text.isEmpty, !spans.isEmpty else {
            self.init(text.isEmpty ? " " : text)
            return
        }
        let characters = Array(text)
        var result = AttributedString()
        var position = 0
        for span in spans {
            let start = span.start + offset, end = start + span.length
            guard start >= position, end <= characters.count else { continue }
            result += AttributedString(String(characters[position..<start]))
            var colored = AttributedString(String(characters[start..<end]))
            colored.foregroundColor = span.kind.color
            result += colored
            position = end
        }
        result += AttributedString(String(characters[position...]))
        self = result
    }
}

private extension AttributedString {
    /// Puts a background behind stretches of characters, counted after the first `offset`.
    mutating func highlight(_ ranges: [Range<Int>], offset: Int, color: Color) {
        let count = characters.count
        for range in ranges where range.upperBound + offset <= count {
            let start = characters.index(startIndex, offsetBy: range.lowerBound + offset)
            let end = characters.index(start, offsetBy: range.count)
            self[start..<end].backgroundColor = color
        }
    }
}

private extension SyntaxKind {
    var color: Color {
        switch self {
        case .comment: Color(light: "6E7781", dark: "8B949E")
        case .string: Color(light: "0A5C36", dark: "9ECE8A")
        case .number: Color(light: "0550AE", dark: "79C0FF")
        case .keyword: Color(light: "A3126B", dark: "FF7AB2")
        case .type: Color(light: "5B35B1", dark: "C8A8FF")
        }
    }
}

/// A file's card is drawn a row at a time, so that rows can be built only when they come into view.
private enum CardPart {
    case whole, top, middle, bottom
}

private extension View {
    @ViewBuilder
    func cardSlice(_ part: CardPart, fill: Color = Theme.surface) -> some View {
        let top: CGFloat = part == .whole || part == .top ? 12 : 0
        let bottom: CGFloat = part == .whole || part == .bottom ? 12 : 0
        let shape = UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom,
                                           bottomTrailingRadius: bottom, topTrailingRadius: top)
        let sides = HStack {
            Rectangle().fill(Theme.line).frame(width: 1)
            Spacer()
            Rectangle().fill(Theme.line).frame(width: 1)
        }
        .allowsHitTesting(false)
        switch part {
        case .whole, .top:
            background(fill, in: shape).clipShape(shape).overlay(shape.strokeBorder(Theme.line).allowsHitTesting(false))
        case .middle:
            background(fill).overlay(sides)
        case .bottom:
            // The outline's top edge is pushed out of sight.
            background(fill, in: shape)
                .overlay(shape.strokeBorder(Theme.line).padding(.top, -2).allowsHitTesting(false))
                .clipped()
        }
    }
}

/// The box a line comment is typed into.
private struct LineComposer: View {
    let review: DiffReview
    @FocusState private var focused: Bool

    private var composer: ReviewComposer { review.composer }
    private var text: String { composer.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        @Bindable var composer = review.composer
        VStack(alignment: .leading, spacing: 8) {
            Text(composer.range?.label ?? "").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            TextField("Leave a comment… Markdown is supported", text: $composer.text, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(3...12)
                .focused($focused)
                .padding(10)
                .background(Theme.canvas, in: .rect(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.line))
            // Under one side of a narrow side-by-side diff the buttons stack.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { buttons }.fixedSize()
                VStack(alignment: .leading, spacing: 8) { buttons }
            }
        }
        .card(padding: 12)
        // After a turn of the run loop: set any earlier, the field isn't in the window yet and focus goes elsewhere.
        .task(id: composer.range) {
            try? await Task.sleep(for: .milliseconds(50))
            focused = true
        }
    }

    @ViewBuilder
    private var buttons: some View {
        Button(composer.editing == nil ? "Add to Review" : "Save") { keep() }
            .buttonStyle(ActionStyle(prominent: true))
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(text.isEmpty)
            .help("Hold this comment until you submit your review (⌘↩)")
        if composer.editing == nil {
            Button("Comment Now") {
                if let range = composer.range { review.postNow(range, text) }
            }
            .buttonStyle(ActionStyle())
            .disabled(text.isEmpty || !review.canPost)
            .help("Post this comment on its own, straight away")
        }
        Button("Cancel") { composer.close() }
            .buttonStyle(ActionStyle(color: .primary))
            .keyboardShortcut(.cancelAction)
    }

    private func keep() {
        guard let range = composer.range else { return }
        if let id = composer.editing {
            review.store.updateDraft(DraftComment(id: id, range: range, body: text), of: review.item)
        } else {
            review.store.addDraft(DraftComment(range: range, body: text), to: review.item)
        }
        composer.close()
    }
}

private struct PendingComment: View {
    let draft: DraftComment
    let edit: () -> Void
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Pill(text: "Pending", color: .orange)
                Text(draft.range.label).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Edit", systemImage: "pencil", action: edit)
                Button("Delete", systemImage: "trash", role: .destructive, action: remove)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            MarkdownView(text: draft.body)
        }
        .card(padding: 12)
    }
}
