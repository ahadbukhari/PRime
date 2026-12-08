import SwiftUI

extension InboxNotification {
    var symbol: String {
        switch subjectType {
        case "PullRequest": "arrow.triangle.pull"
        case "Issue": "smallcircle.filled.circle"
        case "Release": "tag.fill"
        case "Discussion": "bubble.left.and.bubble.right.fill"
        case "Commit": "point.topleft.down.to.point.bottomright.curvepath"
        case "CheckSuite", "WorkflowRun": "play.fill"
        case "RepositoryVulnerabilityAlert", "RepositoryDependabotAlertsThread": "exclamationmark.shield.fill"
        case "RepositoryInvitation": "envelope.fill"
        default: "bell.fill"
        }
    }

    var reasonColor: Color {
        switch reason {
        case "mention", "team_mention": .orange
        case "review_requested", "approval_requested": .blue
        case "assign": .purple
        case "ci_activity": .teal
        case "security_alert": .red
        default: .gray
        }
    }
}

/// Repository colour and initial, with the subject type in the corner.
private struct NotificationTile: View {
    let notification: InboxNotification
    var size: CGFloat = 40

    var body: some View {
        IconTile(letter: String(notification.repo.drop { $0 != "/" }.dropFirst()),
                 color: .forRepo(notification.repo), size: size,
                 badge: .init(symbol: notification.symbol, color: notification.reasonColor))
    }
}

private struct NotificationRow: View {
    let notification: InboxNotification
    var isSelected = false
    var showsRepo = true

    private var subtitle: String {
        let subject = notification.number.map { "#\($0)" } ?? notification.typeName
        return [showsRepo ? notification.repo : nil, subject, notification.reasonName]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        TileRow(title: notification.title, subtitle: subtitle, isSelected: isSelected) {
            NotificationTile(notification: notification)
                .opacity(notification.unread || isSelected ? 1 : 0.55)
        } trailing: {
            VStack(alignment: .trailing, spacing: 6) {
                Text(notification.updatedAt, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                Circle()
                    .fill(isSelected ? .white : Theme.blue)
                    .frame(width: 8, height: 8)
                    .opacity(notification.unread ? 1 : 0)
                    .accessibilityLabel("Unread")
                    .accessibilityHidden(!notification.unread)
            }
            .fixedSize()
        }
    }
}

struct NotificationListColumn: View {
    let store: AppStore
    @AppStorage("notificationsUnreadOnly") private var unreadOnly = true
    @State private var reason = ReasonFilter.all
    @State private var confirmMarkAll = false
    @AppStorage("groupByRepo") private var grouped = true

    private var selectedID: String? {
        if case .notification(let notification) = store.selected { return notification.id }
        return nil
    }

    private var visible: [InboxNotification] {
        store.inbox.items.filter {
            // The open thread stays listed after being read, so the selection doesn't jump.
            (!unreadOnly || $0.unread || $0.id == selectedID) && reason.matches($0.reason) && $0.matches(store.search)
        }
    }

    private var subtitle: String {
        let more = store.inbox.hasMoreUnread ? "+" : ""
        return "\(unreadOnly ? "Unread" : "All") · \(counted(visible.count, "notification")), "
            + "\(store.unreadNotificationCount)\(more) unread"
    }

    private var isFiltered: Bool { !store.search.isEmpty || reason != .all }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                if grouped {
                    GroupedRows(groups: visible.groupedByRepo(\.repo), store: store) { row($0) }
                } else {
                    ForEach(visible) { row($0) }
                }
                if !unreadOnly && store.canLoadOlderNotifications {
                    Button {
                        Task { await store.loadOlderNotifications() }
                    } label: {
                        LoadingLabel("Load Older", working: "Loading Older Notifications…", isWorking: store.inbox.isLoadingMore)
                    }
                    .buttonStyle(ActionStyle())
                    .disabled(store.inbox.isLoadingMore)
                    .padding(.top, 8)
                }
            }
            .padding(8)
        }
        .overlay {
            if visible.isEmpty { emptyState }
        }
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                ColumnHeader(title: reason == .all ? "Inbox" : reason.rawValue, subtitle: subtitle) {
                    if store.inbox.isMarkingAll { ProgressView().controlSize(.small).padding(.leading, 6) }
                    Menu {
                        Picker("Reason", selection: $reason) {
                            ForEach(ReasonFilter.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Label("Filter", systemImage: reason == .all ? "line.3.horizontal.decrease"
                              : "line.3.horizontal.decrease.circle.fill")
                    }
                    .help("Filter by reason")
                    ListMenu(store: store) {
                        Button("Mark All as Read…", systemImage: "checkmark.circle") { confirmMarkAll = true }
                            .disabled(store.isDemo || store.inbox.isMarkingAll || store.unreadNotificationCount == 0)
                        Toggle("Group by Repository", isOn: $grouped)
                        Divider()
                    }
                }
                FilterChips(label: "Show",
                            chips: [.init(value: true, title: "Unread", symbol: "envelope.badge.fill"),
                                    .init(value: false, title: "All", symbol: "tray.full.fill")],
                            selection: $unreadOnly)
                if let error = store.inbox.error, !store.inbox.items.isEmpty {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                }
            }
        }
        .confirmationDialog("Mark all notifications as read?", isPresented: $confirmMarkAll) {
            Button("Mark All as Read") { Task { await store.markAllNotificationsRead() } }
        } message: {
            Text("This applies to your whole GitHub inbox, including notifications hidden by the current filter. It can't be undone from PRime.")
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if let error = store.inbox.error, store.inbox.items.isEmpty {
            EmptyState(title: "Couldn't load notifications", symbol: "exclamationmark.triangle", message: error)
        } else if !store.inbox.isLoaded {
            ProgressView("Loading notifications…")
        } else if isFiltered {
            EmptyState(title: "No matches", symbol: "line.3.horizontal.decrease")
        } else {
            EmptyState(title: unreadOnly ? "All caught up" : "No notifications", symbol: "checkmark")
        }
    }

    private func row(_ notification: InboxNotification) -> some View {
        Button {
            store.openNotification(notification)
            // Anything that isn't a pull request or issue has no in-app view.
            if notification.itemKind == nil, let url = notification.webURL, !store.isDemo {
                NSWorkspace.shared.open(url)
            }
        } label: {
            NotificationRow(notification: notification, isSelected: notification.id == selectedID,
                            showsRepo: !grouped)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Mark as Read") { Task { await store.markRead(notification) } }
                .disabled(store.isDemo || !notification.unread)
            Button("Mark as Done") { Task { await store.markDone(notification) } }
                .disabled(store.isDemo)
            if let url = notification.webURL {
                Divider()
                Link("Open on GitHub", destination: url)
            }
        }
    }
}

struct NotificationDetailView: View {
    let notification: InboxNotification
    let store: AppStore
    @State private var item: WorkItem?
    @State private var error: String?
    private enum Action { case read, done }
    @State private var actionInProgress: Action?

    /// The latest copy, so the read state shown here follows the list.
    private var current: InboxNotification {
        store.inbox.items.first { $0.id == notification.id } ?? notification
    }

    var body: some View {
        VStack(spacing: 0) {
            actionBar
            if let item {
                ItemDetailView(item: item, store: store).id(item.id)
            } else if notification.itemKind != nil && error == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                summary
            }
        }
        .task { await load() }
    }

    private var actionBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Pill(text: current.reasonName, icon: "bell.fill", color: current.reasonColor)
                Text(current.updatedAt, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button { act(.read) { await store.markRead(current) } } label: {
                    LoadingLabel("Mark Read", working: "Marking Read…",
                                 isWorking: actionInProgress == .read, systemImage: "envelope.open")
                }
                .disabled(store.isDemo || actionInProgress != nil || !current.unread)
                Button { act(.done) { await store.markDone(current) } } label: {
                    LoadingLabel("Done", working: "Marking Done…",
                                 isWorking: actionInProgress == .done, systemImage: "checkmark")
                }
                .disabled(store.isDemo || actionInProgress != nil)
            }
            .buttonStyle(ActionStyle())
            .help(store.isDemo ? "Actions are turned off while showing demo data." : "")
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .background(Theme.canvas)
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }

    /// For subjects without an in-app view, or when loading one failed.
    private var summary: some View {
        VStack(spacing: 14) {
            NotificationTile(notification: notification, size: 64)
            Text(notification.title)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            Text("\(notification.typeName) · \(notification.reference)")
                .foregroundStyle(.secondary)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red).multilineTextAlignment(.center)
            }
            if let url = notification.webURL {
                Link(destination: url) { Label("Open on GitHub", systemImage: "safari") }
                    .buttonStyle(ActionStyle(prominent: true))
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func load() async {
        guard notification.itemKind != nil, item == nil else { return }
        #if DEBUG
        if store.isDemo {
            item = DemoData.subject(of: notification)
            if item == nil { error = "There is no sample content for this notification." }
            return
        }
        #endif
        do {
            item = try await store.service.subject(of: notification)
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func act(_ kind: Action, operation: @escaping () async -> Void) {
        guard actionInProgress == nil else { return }
        actionInProgress = kind
        Task {
            defer { actionInProgress = nil }
            await operation()
        }
    }
}
