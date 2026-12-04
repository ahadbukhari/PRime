import Foundation

extension AppStore {
    private static let minimumActivityWait = 60
    /// After a failure, such as a token that can't read notifications. The regular refresh carries on.
    private static let activityRetryWait = 300

    /// GitHub can't push to a desktop app, so ask cheaply and often whether anything happened,
    /// and reload only when it has.
    func watchActivity() async {
        let session = generation
        var watch = ActivityWatch()
        while !Task.isCancelled, session == generation {
            var wait = Self.activityRetryWait
            do {
                let poll = try await service.pollActivity(since: watch.lastModified)
                guard session == generation else { return }
                wait = max(poll.interval, Self.minimumActivityWait)
                if watch.observe(poll) {
                    // A refresh already under way may have read the lists before this activity.
                    while isLoading, !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) }
                    guard session == generation, !Task.isCancelled else { return }
                    await refresh(everything: false)
                }
            } catch GitHubError.unauthorized {
                return
            } catch {}
            try? await Task.sleep(for: .seconds(wait))
        }
    }
}
