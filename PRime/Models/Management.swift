import Foundation

/// A merge GitHub will make on its own once the pull request's requirements are met.
nonisolated struct AutoMerge: Hashable, Sendable {
    let method: MergeMethod
    var enabledBy: String?
}

/// What the viewer may change about a pull request. Everything is off until GitHub says otherwise.
nonisolated struct PRManagement: Hashable, Sendable {
    var canEditTitle = false
    var canRequestReviews = false
    var canAssign = false
    var canLabel = false
    var canMarkReady = false
    var canConvertToDraft = false
    var canUpdateBranch = false
    var canEnableAutoMerge = false
    var canDisableAutoMerge = false
    var autoMerge: AutoMerge?
}

/// The lists of a pull request that can be edited.
nonisolated enum ManagedList: String, Sendable {
    case reviewers, assignees, labels
}

/// Someone or something that can be put on one of those lists.
nonisolated struct ListChoice: Identifiable, Hashable, Sendable {
    /// What GitHub is sent: a login, "team/slug" or a label name.
    let id: String
    let title: String
    var avatar: URL?
    /// Set for labels.
    var color: String?

    static let teamPrefix = "team/"
    var isTeam: Bool { id.hasPrefix(Self.teamPrefix) }
}

nonisolated struct ListChange: Sendable {
    var added: [String] = []
    var removed: [String] = []
    var isEmpty: Bool { added.isEmpty && removed.isEmpty }
}
