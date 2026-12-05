import Foundation

/// State of the notification inbox. Kept together so a new session can drop it in one assignment.
struct NotificationInbox {
    var items: [InboxNotification] = []
    var error: String?
    var isLoaded = false
    var isLoadingMore = false
    var isMarkingAll = false
    /// Pages of already-read history requested; grows with "Load older".
    var historyPages = 1
    var hasOlder = false
    /// True when there are more unread threads than are fetched.
    var hasMoreUnread = false
    /// When the newest successful fetch started; "mark all read" stops here.
    var fetchedAt: Date?
    /// Identifies the latest fetch, so a slower earlier one cannot overwrite it.
    var request = 0
    /// Local record of writes, keyed by thread with the activity date they covered. GitHub applies them
    /// with a delay, and its history can still list finished threads. Newer activity overrides both.
    var readThrough: [String: Date] = [:]
    var doneThrough: [String: Date] = [:]
    /// Unread mentions and review requests at the last fetch; nil until the first one.
    var alertKeys: Set<String>?

    func applyingLocalChanges(to fetched: [InboxNotification]) -> [InboxNotification] {
        fetched.compactMap { item in
            if let date = doneThrough[item.id], item.updatedAt <= date { return nil }
            var item = item
            if let date = readThrough[item.id], item.updatedAt <= date { item.unread = false }
            return item
        }
    }
}

extension AppStore {
    /// Unread pages fetched on every refresh.
    private static let unreadPageLimit = 4
    private static let historyPageLimit = 10

    var unreadNotificationCount: Int { inbox.items.count { $0.unread } }

    var canLoadOlderNotifications: Bool { inbox.hasOlder && inbox.historyPages < Self.historyPageLimit }

    func refreshNotifications(session: Int) async {
        inbox.request += 1
        let request = inbox.request
        let pages = inbox.historyPages
        let started = Date.now
        do {
            async let unread = service.notifications(all: false, maxPages: Self.unreadPageLimit)
            async let history = service.notifications(all: true, maxPages: pages)
            let (new, old) = try await (unread, history)
            guard session == generation, request == inbox.request else { return }
            var byID: [String: InboxNotification] = [:]
            for item in old.items + new.items { byID[item.id] = item }
            inbox.items = inbox.applyingLocalChanges(to: Array(byID.values))
                .sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
            inbox.hasMoreUnread = new.hasMore
            inbox.hasOlder = old.hasMore
            inbox.fetchedAt = started
            inbox.isLoaded = true
            inbox.error = nil
            notifyAboutNewNotifications()
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            if session == generation, request == inbox.request { inbox.error = error.localizedDescription }
        }
    }

    func loadOlderNotifications() async {
        guard !isDemo, !inbox.isLoadingMore, canLoadOlderNotifications else { return }
        let session = generation
        inbox.isLoadingMore = true
        inbox.historyPages += 1
        await refreshNotifications(session: session)
        if session == generation { inbox.isLoadingMore = false }
    }

    /// Shows a notification in the detail pane and, like GitHub, counts that as reading it.
    func openNotification(_ notification: InboxNotification) {
        selected = .notification(notification)
        path = []
        if notification.unread { Task { await markRead(notification) } }
    }

    func markRead(_ notification: InboxNotification) async {
        guard !isDemo else { return }
        let session = generation
        do {
            try await service.markNotificationRead(notification.id)
            guard session == generation else { return }
            inbox.readThrough[notification.id] = notification.updatedAt
            inbox.items = inbox.applyingLocalChanges(to: inbox.items)
            saveSnapshot()
        } catch {
            if session == generation { errorMessage = error.localizedDescription }
        }
    }

    func markDone(_ notification: InboxNotification) async {
        guard !isDemo else { return }
        let session = generation
        do {
            try await service.markNotificationDone(notification.id)
            guard session == generation else { return }
            inbox.doneThrough[notification.id] = notification.updatedAt
            inbox.items = inbox.applyingLocalChanges(to: inbox.items)
            if case .notification(let current) = selected, current.id == notification.id { selected = nil }
            saveSnapshot()
        } catch {
            if session == generation { errorMessage = error.localizedDescription }
        }
    }

    func markAllNotificationsRead() async {
        guard !isDemo, !inbox.isMarkingAll, let cutoff = inbox.fetchedAt else { return }
        let session = generation
        inbox.isMarkingAll = true
        defer { if session == generation { inbox.isMarkingAll = false } }
        do {
            try await service.markAllNotificationsRead(upTo: cutoff)
            guard session == generation else { return }
            for item in inbox.items where item.updatedAt <= cutoff {
                inbox.readThrough[item.id] = item.updatedAt
            }
            inbox.items = inbox.applyingLocalChanges(to: inbox.items)
            inbox.hasMoreUnread = false
            saveSnapshot()
        } catch {
            if session == generation { errorMessage = error.localizedDescription }
        }
    }

    /// Alerts once per thread and reason while it stays unread; the first fetch only sets the baseline.
    private func notifyAboutNewNotifications() {
        let current = inbox.items.filter { $0.unread && $0.isAlertable }
        let key = { (item: InboxNotification) in "\(item.id)|\(item.reason)" }
        if let known = inbox.alertKeys, notificationsEnabled {
            let fresh = current.filter { item in
                !known.contains(key(item))
                    // A review request on a pull request that was just announced as new says nothing more.
                    && !(item.reason == "review_requested" && wasRecentlyAnnounced(item.reference))
            }
            for item in fresh.prefix(3) {
                NotificationManager.notify(item)
                if item.reason == "review_requested" { recordAnnouncement(item.reference) }
            }
        }
        inbox.alertKeys = Set(current.map(key))
    }
}
