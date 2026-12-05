import Foundation

/// Unsent line comments, kept across launches so that a half-finished review isn't lost.
extension AppStore {
    private static let draftsKey = "reviewDrafts"

    static func loadReviewDrafts() -> [String: ReviewDraft] {
        UserDefaults.standard.data(forKey: draftsKey)
            .flatMap { try? JSONDecoder().decode([String: ReviewDraft].self, from: $0) } ?? [:]
    }

    func saveReviewDrafts() {
        // Sample data must not replace what was written about real pull requests.
        guard !isDemo else { return }
        UserDefaults.standard.set(try? JSONEncoder().encode(reviewDrafts), forKey: Self.draftsKey)
    }

    func addDraft(_ comment: DraftComment, to item: WorkItem) {
        var draft = reviewDrafts[item.id] ?? ReviewDraft(commit: item.headSHA)
        draft.comments.append(comment)
        reviewDrafts[item.id] = draft
        saveReviewDrafts()
    }

    func updateDraft(_ comment: DraftComment, of item: WorkItem) {
        guard let index = reviewDrafts[item.id]?.comments.firstIndex(where: { $0.id == comment.id }) else { return }
        reviewDrafts[item.id]?.comments[index] = comment
        saveReviewDrafts()
    }

    func removeDraft(_ id: DraftComment.ID, from item: WorkItem) {
        reviewDrafts[item.id]?.comments.removeAll { $0.id == id }
        if reviewDrafts[item.id]?.comments.isEmpty == true { reviewDrafts[item.id] = nil }
        saveReviewDrafts()
    }

    /// Removes the comments that went out, or that were thrown away.
    func clearDrafts(of item: WorkItem) {
        reviewDrafts[item.id] = nil
        saveReviewDrafts()
    }

    func forgetReviewDrafts() {
        reviewDrafts = [:]
        UserDefaults.standard.removeObject(forKey: Self.draftsKey)
    }
}
