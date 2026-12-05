import SwiftUI

/// What the conversation shows of the history.
enum ConversationFilter: String, CaseIterable {
    case all = "Everything"
    case discussion = "Comments"
    case activity = "Activity"

    func includes(_ entry: TimelineEntry) -> Bool {
        switch self {
        case .all: true
        case .discussion: entry.isDiscussion
        case .activity: !entry.isDiscussion
        }
    }
}

/// Actions a comment offers.
struct CommentActions {
    var canReact = false
    var react: (_ subjectID: String, _ content: String, _ add: Bool) -> Void = { _, _, _ in }
    var quote: ((ItemComment) -> Void)?
    /// `sent` is called once GitHub has the reply, so that it isn't cleared if sending fails.
    var reply: (_ thread: ReviewThread, _ body: String, _ sent: @escaping () -> Void) -> Void = { _, _, _ in }
    var resolve: (_ thread: ReviewThread, _ resolved: Bool) -> Void = { _, _ in }
}

/// Fetching what a long pull request or issue left out.
struct DetailPaging {
    var isLoading = false
    var moreFiles: () -> Void = {}
    var olderHistory: () -> Void = {}
    var olderThreads: () -> Void = {}
}

struct ConversationView: View {
    let item: WorkItem
    let detail: ItemDetail?
    let isLoading: Bool
    let actions: CommentActions
    let editing: ListEditing
    let paging: DetailPaging
    @AppStorage("conversationFilter") private var filter = ConversationFilter.all

    private var opening: ItemComment {
        detail?.opening ?? ItemComment(id: item.id, author: item.author, avatar: item.authorAvatar,
                                       body: item.body, createdAt: item.updatedAt)
    }

    private var entries: [TimelineEntry] { (detail?.timeline ?? []).filter { filter.includes($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let detail {
                PeopleCard(detail: detail, editing: editing)
                if !detail.checks.isEmpty {
                    ChecksCard(checks: detail.checks, unloaded: detail.unloadedChecks, url: item.url)
                }
                HStack {
                    Text(summary(detail)).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Picker("Show", selection: $filter) {
                        ForEach(ConversationFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .segmentedStyle()
                }
            }
            LazyVStack(alignment: .leading, spacing: 0) {
                TimelineRow(isLast: entries.isEmpty) {
                    Avatar(url: opening.avatar, login: opening.author, size: 28)
                } content: {
                    CommentCard(comment: opening, itemAuthor: item.author, isDescription: true, hasDate: detail != nil,
                                actions: actions)
                }
                if detail?.isTruncated == true {
                    TimelineRow(isLast: false) {
                        EventDot(symbol: "ellipsis", color: .gray)
                    } content: {
                        MoreNotice(message: "Earlier history isn't loaded.", action: "Load older",
                                   isLoading: paging.isLoading, load: paging.olderHistory, url: item.url)
                            .padding(.top, 7)
                    }
                }
                if let missing = detail?.unloadedThreads, missing > 0 {
                    TimelineRow(isLast: false) {
                        EventDot(symbol: "text.bubble", color: .gray)
                    } content: {
                        MoreNotice(message: "\(counted(missing, "older code thread")) not loaded.", action: "Load older",
                                   isLoading: paging.isLoading, load: paging.olderThreads, url: item.url)
                            .padding(.top, 7)
                    }
                }
                let blocks = TimelineBlock.group(entries)
                ForEach(blocks) { block in
                    row(block, isLast: block.id == blocks.last?.id)
                }
            }
            if isLoading { ProgressView().frame(maxWidth: .infinity) }
            if detail != nil && entries.isEmpty {
                Text(filter == .activity ? "No activity yet." : "No replies yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func summary(_ detail: ItemDetail) -> String {
        var comments = 0, commits = 0
        for entry in detail.timeline {
            switch entry {
            case .comment(let comment):
                comments += (comment.body.isEmpty ? 0 : 1) + comment.threads.reduce(0) { $0 + $1.comments.count }
            case .thread(let thread): comments += thread.comments.count
            case .commit: commits += 1
            case .event: break
            }
        }
        var parts = ["\(comments) comment\(comments == 1 ? "" : "s")"]
        if item.kind == .pullRequest { parts.append("\(commits) commit\(commits == 1 ? "" : "s")") }
        let people = detail.participants.count
        if people > 0 { parts.append("\(people) participant\(people == 1 ? "" : "s")") }
        let isPartial = detail.isTruncated || detail.unloadedThreads > 0
        return parts.joined(separator: " · ") + (isPartial ? " in what's loaded" : "")
    }

    @ViewBuilder
    private func row(_ block: TimelineBlock, isLast: Bool) -> some View {
        switch block {
        case .commits(let commits):
            TimelineRow(isLast: isLast) {
                EventDot(symbol: "point.3.connected.trianglepath.dotted", color: .gray)
            } content: {
                CommitsCard(commits: commits)
            }
        case .single(.comment(let comment)):
            TimelineRow(isLast: isLast) {
                if let verdict = Verdict(comment.reviewState) {
                    Avatar(url: comment.avatar, login: comment.author, size: 28)
                        .overlay(alignment: .bottomTrailing) {
                            EventDot(symbol: verdict.symbol, color: verdict.color, size: 15).offset(x: 4, y: 4)
                        }
                } else {
                    Avatar(url: comment.avatar, login: comment.author, size: 28)
                }
            } content: {
                VStack(alignment: .leading, spacing: 8) {
                    if comment.body.isEmpty {
                        ReviewLine(comment: comment)
                    } else {
                        CommentCard(comment: comment, itemAuthor: item.author, actions: actions)
                    }
                    ForEach(comment.threads) { ThreadCard(thread: $0, itemAuthor: item.author, actions: actions) }
                }
            }
        case .single(.thread(let thread)):
            TimelineRow(isLast: isLast) {
                EventDot(symbol: "text.bubble", color: .blue)
            } content: {
                ThreadCard(thread: thread, itemAuthor: item.author, actions: actions)
            }
        case .single(.event(let event)):
            TimelineRow(isLast: isLast) {
                EventDot(symbol: event.kind.symbol, color: event.kind.color)
            } content: {
                EventLine(event: event)
            }
        case .single(.commit(let commit)):
            TimelineRow(isLast: isLast) {
                EventDot(symbol: "smallcircle.filled.circle", color: .gray)
            } content: {
                CommitsCard(commits: [commit])
            }
        }
    }
}

// MARK: - Timeline chrome

/// A marker on the rail, with its content beside it.
private struct TimelineRow<Marker: View, Content: View>: View {
    let isLast: Bool
    @ViewBuilder let marker: Marker
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            marker.frame(width: 30, height: 30)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, isLast ? 0 : 14)
        }
        .background(alignment: .topLeading) {
            if !isLast {
                Rectangle()
                    .fill(Theme.line)
                    .frame(width: 2)
                    .padding(.top, 30)
                    .padding(.leading, 14)
            }
        }
    }
}

private struct EventDot: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 26

    var body: some View {
        Circle()
            .fill(color.gradient)
            .frame(width: size, height: size)
            .overlay(Image(systemName: symbol).font(.system(size: size * 0.45, weight: .bold)).foregroundStyle(.white))
            .overlay(Circle().strokeBorder(Theme.surface, lineWidth: 1.5))
    }
}

private struct Verdict {
    let text: String
    let symbol: String
    let color: Color

    init?(_ state: String?) {
        switch state {
        case "APPROVED": (text, symbol, color) = ("Approved", "checkmark", .green)
        case "CHANGES_REQUESTED": (text, symbol, color) = ("Requested changes", "exclamationmark", .orange)
        case "COMMENTED": (text, symbol, color) = ("Reviewed", "ellipsis", .gray)
        case "DISMISSED": (text, symbol, color) = ("Review dismissed", "minus", .gray)
        case "REQUESTED": (text, symbol, color) = ("Review requested", "questionmark", .blue)
        default: return nil
        }
    }
}

/// A review that says nothing beyond its verdict or its code comments.
private struct ReviewLine: View {
    let comment: ItemComment

    private var action: String {
        switch comment.reviewState {
        case "APPROVED": "approved these changes"
        case "CHANGES_REQUESTED": "requested changes"
        case "DISMISSED": "left a review that was dismissed"
        default: "reviewed"
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            Text(comment.author).fontWeight(.semibold)
            Text(action).foregroundStyle(.secondary)
            Timestamp(date: comment.createdAt)
        }
        .font(.callout)
        .padding(.top, 6)
    }
}

private struct Timestamp: View {
    let date: Date

    var body: some View {
        Text(date, format: .relative(presentation: .named))
            .font(.caption)
            .foregroundStyle(.secondary)
            .help(date.formatted(date: .complete, time: .shortened))
    }
}

// MARK: - Comments

private struct CommentCard: View {
    let comment: ItemComment
    let itemAuthor: String
    var isDescription = false
    var hasDate = true
    /// Inside a thread the card is part of a larger one.
    var isNested = false
    let actions: CommentActions

    private var role: String? {
        switch comment.association {
        case "OWNER": "Owner"
        case "MEMBER": "Member"
        case "COLLABORATOR": "Collaborator"
        case "CONTRIBUTOR": "Contributor"
        case "FIRST_TIME_CONTRIBUTOR", "FIRST_TIMER": "First contribution"
        default: nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if !isNested { Rectangle().fill(Theme.line).frame(height: 1) }
            VStack(alignment: .leading, spacing: 10) {
                if comment.body.isEmpty {
                    Text("No description provided.").italic().foregroundStyle(.secondary)
                } else {
                    MarkdownView(text: comment.body)
                }
                ReactionBar(comment: comment, actions: actions)
            }
            .padding(.horizontal, isNested ? 12 : 14)
            .padding(.vertical, isNested ? 6 : 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isNested ? .clear : Theme.surface, in: .rect(cornerRadius: 12))
        .overlay { if !isNested { RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line) } }
        .contextMenu { menu }
    }

    private var header: some View {
        HStack(spacing: 7) {
            if isNested { Avatar(url: comment.avatar, login: comment.author, size: 18) }
            Text(comment.author).font(.callout.weight(.semibold)).lineLimit(1)
            if hasDate {
                if isDescription { Text("opened").font(.caption).foregroundStyle(.secondary) }
                Timestamp(date: comment.createdAt)
            }
            Spacer(minLength: 6)
            if let verdict = Verdict(comment.reviewState), !isNested {
                Pill(text: verdict.text, color: verdict.color)
            }
            if comment.author == itemAuthor && !isDescription { Pill(text: "Author", color: .blue) }
            if let role { Pill(text: role, color: .gray) }
            Menu {
                menu
            } label: {
                Image(systemName: "ellipsis").frame(width: 20, height: 18).contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .foregroundStyle(.secondary)
            .help("Comment actions")
        }
        .padding(.horizontal, isNested ? 12 : 14)
        .padding(.vertical, isNested ? 4 : 9)
        .background(isNested ? .clear : Theme.canvas,
                    in: .rect(topLeadingRadius: 12, topTrailingRadius: 12))
    }

    @ViewBuilder
    private var menu: some View {
        if let quote = actions.quote, !comment.body.isEmpty {
            Button("Quote Reply", systemImage: "text.quote") { quote(comment) }
        }
        if actions.canReact {
            Menu("Add Reaction", systemImage: "face.smiling") {
                ForEach(Reaction.all, id: \.self) { content in
                    Button(Reaction.emoji(content)) {
                        let mine = comment.reactions.contains { $0.content == content && $0.isMine }
                        actions.react(comment.id, content, !mine)
                    }
                }
            }
        }
        Button("Copy Text", systemImage: "doc.on.doc") { Pasteboard.copy(comment.body) }
            .disabled(comment.body.isEmpty)
        if let url = comment.url {
            Button("Copy Link", systemImage: "link") { Pasteboard.copy(url.absoluteString) }
            Link(destination: url) { Label("Open on GitHub", systemImage: "safari") }
        }
    }
}

private struct ReactionBar: View {
    let comment: ItemComment
    let actions: CommentActions

    var body: some View {
        if !comment.reactions.isEmpty || actions.canReact {
            HStack(spacing: 6) {
                ForEach(comment.reactions) { reaction in
                    Button {
                        actions.react(comment.id, reaction.content, !reaction.isMine)
                    } label: {
                        Text("\(Reaction.emoji(reaction.content)) \(reaction.count)")
                            .font(.caption.monospacedDigit())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(reaction.isMine ? Theme.blue.opacity(0.16) : Color.primary.opacity(0.05),
                                        in: .capsule)
                            .overlay(Capsule().strokeBorder(reaction.isMine ? Theme.blue.opacity(0.6) : Theme.line))
                    }
                    .buttonStyle(.plain)
                    .disabled(!actions.canReact)
                    .help(reaction.isMine ? "Remove your reaction" : "React too")
                }
                if actions.canReact {
                    Menu {
                        ForEach(Reaction.all, id: \.self) { content in
                            Button(Reaction.emoji(content)) {
                                let mine = comment.reactions.contains { $0.content == content && $0.isMine }
                                actions.react(comment.id, content, !mine)
                            }
                        }
                    } label: {
                        Image(systemName: "face.smiling")
                            .font(.caption)
                            .frame(width: 28, height: 22)
                            .background(Color.primary.opacity(0.05), in: .capsule)
                            .contentShape(.capsule)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .foregroundStyle(.secondary)
                    .help("Add reaction")
                }
            }
        }
    }
}

/// Inline review comments with the lines they refer to. Resolved threads start folded.
struct ThreadCard: View {
    let thread: ReviewThread
    let itemAuthor: String
    let actions: CommentActions
    /// Kept outside the card where it can scroll out of existence, as in a diff.
    private let storedReply: Binding<String>?
    private let storedExpanded: Binding<Bool?>?
    @State private var ownReply = ""
    @State private var ownExpanded: Bool?

    private var reply: Binding<String> { storedReply ?? $ownReply }
    private var expanded: Binding<Bool> {
        let stored = storedExpanded ?? $ownExpanded
        return Binding { stored.wrappedValue ?? (!thread.isResolved && !thread.isOutdated) }
            set: { stored.wrappedValue = $0 }
    }

    private var trimmedReply: String { reply.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canToggle: Bool { thread.isResolved ? thread.canUnresolve : thread.canResolve }

    init(thread: ReviewThread, itemAuthor: String, actions: CommentActions,
         reply: Binding<String>? = nil, expanded: Binding<Bool?>? = nil) {
        self.thread = thread
        self.itemAuthor = itemAuthor
        self.actions = actions
        storedReply = reply
        storedExpanded = expanded
    }

    var body: some View {
        DisclosureGroup(isExpanded: expanded) {
            VStack(alignment: .leading, spacing: 4) {
                if !thread.diffHunk.isEmpty { DiffExcerpt(hunk: thread.diffHunk) }
                ForEach(thread.comments) { comment in
                    CommentCard(comment: comment, itemAuthor: itemAuthor, isNested: true, actions: actions)
                }
                if thread.canReply || canToggle { footer }
            }
            .padding(.top, 8)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                Text(thread.line.map { "\(thread.path):\($0)" } ?? thread.path)
                    .font(.caption.monospaced())
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer(minLength: 6)
                if thread.isOutdated { Pill(text: "Outdated", color: .orange) }
                if thread.isResolved { Pill(text: "Resolved", icon: "checkmark", color: .purple) }
                Label("\(thread.comments.count)", systemImage: "bubble.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .contentShape(.rect)
            .onTapGesture { expanded.wrappedValue.toggle() }
        }
        .card(padding: 10)
        .onChange(of: thread.isResolved) { _, resolved in expanded.wrappedValue = !resolved }
    }

    /// `canReact` doubles as "writes are possible right now".
    private var footer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if thread.canReply {
                TextField("Reply…", text: reply, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Theme.canvas, in: .rect(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Theme.line))
                Button("Reply") {
                    actions.reply(thread, trimmedReply) { reply.wrappedValue = "" }
                }
                .buttonStyle(ActionStyle(prominent: true))
                .disabled(trimmedReply.isEmpty || !actions.canReact)
            } else {
                Spacer()
            }
            if canToggle {
                Button(thread.isResolved ? "Unresolve" : "Resolve") { actions.resolve(thread, !thread.isResolved) }
                    .buttonStyle(ActionStyle(color: .purple))
                    .disabled(!actions.canReact)
            }
        }
        .padding(.top, 6)
    }
}

/// The last few lines of a diff hunk: the ones the comment is about.
private struct DiffExcerpt: View {
    let hunk: String

    var body: some View {
        let lines = Array(hunk.split(separator: "\n", omittingEmptySubsequences: false).suffix(5).enumerated())
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(lines, id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : String(line))
                        .font(.system(.caption, design: .monospaced))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(DiffColor.background(for: line))
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.vertical, 4)
        }
        .background(Theme.canvas, in: .rect(cornerRadius: 8))
        .clipShape(.rect(cornerRadius: 8))
    }
}

enum DiffColor {
    static func background(for line: Substring) -> Color {
        if line.hasPrefix("+") { return .green.opacity(0.16) }
        if line.hasPrefix("-") { return .red.opacity(0.16) }
        if line.hasPrefix("@@") { return .blue.opacity(0.12) }
        return .clear
    }
}

enum Pasteboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

// MARK: - Commits and events

private struct CommitsCard: View {
    let commits: [CommitEntry]
    @State private var showAll = false

    var body: some View {
        let shown = showAll ? commits : Array(commits.suffix(5))
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text("\(commits.count) commit\(commits.count == 1 ? "" : "s")").fontWeight(.semibold)
                if let last = commits.last { Timestamp(date: last.date) }
                Spacer()
                if commits.count > 5 {
                    Button(showAll ? "Show fewer" : "Show all") { showAll.toggle() }
                        .buttonStyle(.link)
                }
            }
            .font(.callout)
            ForEach(shown) { commit in
                HStack(spacing: 8) {
                    Avatar(url: commit.author.avatar, login: commit.author.login, size: 16)
                    Text(commit.headline).lineLimit(1).help("\(commit.headline)\n\(commit.author.login)")
                    Spacer(minLength: 6)
                    CIIndicator(status: commit.status)
                    if let url = commit.url {
                        Link(commit.sha, destination: url).font(.caption.monospaced())
                    } else {
                        Text(commit.sha).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                .contextMenu { Button("Copy Commit ID", systemImage: "doc.on.doc") { Pasteboard.copy(commit.sha) } }
            }
        }
        .padding(.top, 5)
    }
}

extension TimelineEvent.Kind {
    var symbol: String {
        switch self {
        case .merged: "arrow.triangle.merge"
        case .closed(let notPlanned): notPlanned ? "slash.circle" : "xmark"
        case .reopened: "arrow.uturn.backward"
        case .reviewRequested: "eye.fill"
        case .forcePushed: "arrow.up"
        case .readyForReview: "checkmark.bubble"
        case .convertedToDraft: "pencil"
        case .labeled: "tag.fill"
        case .assigned: "person.fill"
        case .renamed: "character.cursor.ibeam"
        case .referenced: "link"
        }
    }

    var color: Color {
        switch self {
        case .merged: .purple
        case .closed(let notPlanned): notPlanned ? .gray : .red
        case .reopened, .readyForReview: .green
        case .reviewRequested: .blue
        case .forcePushed: .orange
        case .convertedToDraft, .labeled, .assigned, .renamed, .referenced: .gray
        }
    }
}

private struct EventLine: View {
    let event: TimelineEvent

    private var action: String {
        switch event.kind {
        case .merged(let base, let sha): "merged this into \(base)\(sha.map { " (\($0))" } ?? "")"
        case .closed(let notPlanned): notPlanned ? "closed this as not planned" : "closed this"
        case .reopened: "reopened this"
        case .reviewRequested(let who): "requested a review from \(who)"
        case .forcePushed(let from, let to):
            if let from, let to { "force-pushed the branch from \(from) to \(to)" } else { "force-pushed the branch" }
        case .readyForReview: "marked this ready for review"
        case .convertedToDraft: "converted this to a draft"
        case .labeled(_, let added): added ? "added the label" : "removed the label"
        case .assigned(let who, let added):
            if who == event.actor.login {
                added ? "self-assigned this" : "removed their assignment"
            } else {
                added ? "assigned \(who)" : "unassigned \(who)"
            }
        case .renamed(_, let title): "renamed this to “\(title)”"
        case .referenced: "mentioned this in"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("\(Text(event.actor.login).fontWeight(.semibold)) \(Text(action).foregroundStyle(.secondary))")
                if case .labeled(let label, _) = event.kind { LabelChips(labels: [label]) }
                Timestamp(date: event.date)
            }
            if case .referenced(let reference, let title, let url) = event.kind {
                HStack(spacing: 6) {
                    if let url {
                        Link(title, destination: url)
                    } else {
                        Text(title)
                    }
                    Text(reference).foregroundStyle(.secondary)
                }
                .lineLimit(1)
            }
            if case .renamed(let previous, _) = event.kind {
                Text(previous).strikethrough().foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .font(.callout)
        .padding(.top, 6)
    }
}

// MARK: - Summary cards

/// Who is involved, one compact line per role.
private struct PeopleCard: View {
    let detail: ItemDetail
    let editing: ListEditing

    private var management: PRManagement { detail.management }
    private var showsReviewers: Bool { !detail.reviewers.isEmpty || management.canRequestReviews }
    private var showsAssignees: Bool { !detail.assignees.isEmpty || management.canAssign }
    /// Issues show their labels in the header only, as there is nothing to edit here.
    private var showsLabels: Bool {
        detail.item.kind == .pullRequest && (!detail.item.labels.isEmpty || management.canLabel)
    }

    var body: some View {
        if showsReviewers || showsAssignees || showsLabels || !detail.participants.isEmpty
            || detail.milestone != nil {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 9) {
                if showsReviewers {
                    line("reviewers", edit: management.canRequestReviews ? .reviewers : nil) {
                        if detail.reviewers.isEmpty { none } else { reviewerRow }
                    }
                }
                if showsAssignees {
                    line("assignees", edit: management.canAssign ? .assignees : nil) {
                        if detail.assignees.isEmpty { none } else { PeopleRow(people: detail.assignees, showsNames: true) }
                    }
                }
                if showsLabels {
                    line("labels", edit: management.canLabel ? .labels : nil) {
                        if detail.item.labels.isEmpty {
                            none
                        } else {
                            ScrollView(.horizontal) {
                                HStack(spacing: 6) { LabelChips(labels: detail.item.labels, limit: nil) }
                            }
                            .scrollIndicators(.never)
                        }
                    }
                }
                if !detail.participants.isEmpty {
                    line("participants") { PeopleRow(people: detail.participants) }
                }
                if let milestone = detail.milestone {
                    line("milestone") { Label(milestone, systemImage: "flag") }
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 12)
        }
    }

    private var reviewerRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 14) {
                ForEach(detail.reviewers) { reviewer in
                    let verdict = Verdict(reviewer.state)
                    HStack(spacing: 6) {
                        Avatar(url: reviewer.person.avatar, login: reviewer.person.login, size: 20)
                        Text(reviewer.person.login)
                        if let verdict {
                            Image(systemName: "\(verdict.symbol).circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, verdict.color)
                        }
                    }
                    .help(verdict.map { "\(reviewer.person.login): \($0.text)" } ?? reviewer.person.login)
                }
            }
        }
        .scrollIndicators(.never)
    }

    private var none: some View {
        Text("None yet").foregroundStyle(.secondary)
    }

    private func line(_ label: String, edit list: ManagedList? = nil,
                      @ViewBuilder content: () -> some View) -> some View {
        GridRow(alignment: .center) {
            Text(label).font(.system(size: 12)).foregroundStyle(Theme.fieldLabel).gridColumnAlignment(.leading)
            HStack(spacing: 8) {
                content().frame(maxWidth: .infinity, alignment: .leading)
                if let list { ListEditButton(list: list, detail: detail, editing: editing) }
            }
        }
    }
}

/// A row of avatars, optionally with names.
struct PeopleRow: View {
    let people: [Person]
    var showsNames = false

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: showsNames ? 14 : 5) {
                ForEach(people) { person in
                    HStack(spacing: 6) {
                        Avatar(url: person.avatar, login: person.login, size: 22)
                        if showsNames { Text(person.login) }
                    }
                    .help(person.login)
                }
            }
        }
        .scrollIndicators(.never)
    }
}

private struct ChecksCard: View {
    let checks: [Check]
    /// Checks GitHub has beyond those fetched.
    let unloaded: Int
    let url: URL?
    @State private var expanded: Bool

    init(checks: [Check], unloaded: Int, url: URL?) {
        self.checks = checks
        self.unloaded = unloaded
        self.url = url
        _expanded = State(initialValue: checks.contains { $0.status == .failure })
    }

    private var failed: Int { checks.count { $0.status == .failure } }
    private var running: Int { checks.count { $0.status == .pending } }

    private var headline: String {
        if unloaded > 0 {
            let state = failed > 0 ? "\(failed) failed" : running > 0 ? "\(running) still running" : "all passed"
            return "\(checks.count) of \(checks.count + unloaded) checks loaded: \(state)"
        }
        if failed > 0 { return "\(failed) of \(checks.count) checks failed" }
        if running > 0 { return "\(running) of \(checks.count) checks still running" }
        return checks.count == 1 ? "1 check passed" : "All \(checks.count) checks passed"
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(spacing: 7) {
                ForEach(checks) { check in
                    HStack(spacing: 8) {
                        CIIndicator(status: check.status)
                        Text(check.name).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(check.outcome).foregroundStyle(.secondary)
                        if let url = check.url {
                            Link(destination: url) { Image(systemName: "arrow.up.right.square") }
                                .help("Open check")
                        }
                    }
                    .font(.callout)
                }
                if unloaded > 0 {
                    MoreNotice(message: "\(counted(unloaded, "more check")) not shown.",
                               url: url?.appending(path: "checks"))
                }
            }
            .padding(.top, 10)
        } label: {
            HStack(spacing: 8) {
                CIIndicator(status: failed > 0 ? .failure : running > 0 ? .pending : .success)
                Text(headline).fontWeight(.medium)
                Spacer()
            }
            .contentShape(.rect)
            .onTapGesture { expanded.toggle() }
        }
        .card(padding: 12)
    }
}
