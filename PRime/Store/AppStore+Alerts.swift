import AppKit

extension AppStore {
    /// Shows what a clicked macOS alert is about, falling back to github.com when PRime can't.
    func openAlert(_ target: AlertTarget?) async {
        alertClick += 1
        let click = alertClick
        // The click may have launched the app: wait until it is known whether there is a session.
        await start()
        while isStarting { try? await Task.sleep(for: .milliseconds(100)) }
        guard click == alertClick else { return }
        guard isSignedIn else {
            openOnGitHub(target)
            return
        }
        switch target {
        case .pullRequest(let repo, let number, let filter):
            await showPullRequest(number, in: repo, filter: filter, click: click)
        case .thread(let alerted):
            showThread(alerted)
        case nil:
            selection = .notifications
        }
    }

    /// In the Inbox, whose detail pane loads the subject and offers GitHub if it can't.
    private func showThread(_ alerted: InboxNotification) {
        // The list may hold a newer copy. Right after a launch it may hold an older one from disk, or none.
        let listed = inbox.items.first { $0.id == alerted.id && $0.updatedAt >= alerted.updatedAt }
        let thread = listed ?? alerted
        selection = .notifications
        search = ""
        collapsedRepos.remove(thread.repo)
        openNotification(thread)
        // As when picked in the list: other subjects have no in-app view.
        if thread.itemKind == nil && !isDemo { openOnGitHub(.thread(thread)) }
    }

    private func showPullRequest(_ number: Int, in repo: String, filter: PRFilter, click: Int) async {
        // The list it was announced from first, then the others.
        for candidate in [filter] + PRFilter.allCases {
            if let item = pullRequests[candidate]?.first(where: { $0.repo == repo && $0.number == number }) {
                reveal(item, in: candidate)
                return
            }
        }
        // Not listed: merged or closed since, or the lists haven't loaded yet.
        let target = AlertTarget.pullRequest(repo: repo, number: number, filter: filter)
        guard !isDemo else {
            openOnGitHub(target)
            return
        }
        let session = generation
        do {
            let item = try await service.item(.pullRequest, number: number, in: repo)
            guard session == generation, click == alertClick else { return }
            reveal(item, in: filter)
        } catch {
            guard session == generation, click == alertClick else { return }
            errorMessage = "Couldn't open \(repo) #\(number): \(error.localizedDescription)"
            openOnGitHub(target)
        }
    }

    private func openOnGitHub(_ target: AlertTarget?) {
        if let url = target?.webURL { NSWorkspace.shared.open(url) }
    }
}
