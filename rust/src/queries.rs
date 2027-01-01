//! GitHub GraphQL operations.
#![allow(dead_code)]

pub const FOLDER: &str = r#"query($owner: String!, $name: String!, $ref: String!, $expression: String!, $path: String) {
  repository(owner: $owner, name: $name) {
    tree: object(expression: $expression) { ... on Tree { entries { name path type mode } } }
    head: object(expression: $ref) {
      ... on Commit { oid history(first: 1, path: $path) { totalCount nodes { oid messageHeadline committedDate author { name user { login avatarUrl } } } } }
    }
  }
}"#;
pub const FILE: &str = r#"query($owner: String!, $name: String!, $expression: String!) {
  repository(owner: $owner, name: $name) {
    object(expression: $expression) { ... on Blob { byteSize isBinary isTruncated text } }
  }
}"#;
pub const COMMIT_FIELDS: &str =
    r#"oid messageHeadline committedDate author { name user { login avatarUrl } }"#;
pub const REVIEWER_FIELDS: &str = r#"__typename
... on User { login avatarUrl } ... on Bot { login avatarUrl } ... on Mannequin { login avatarUrl }
... on Team { name slug }"#;
pub const ASSIGNEE_FIELDS: &str = r#"... on User { login } ... on Bot { login } ... on Mannequin { login } ... on Organization { login }"#;
pub const SHARED_TIMELINE: &str = r#"... on IssueComment { id body createdAt url authorAssociation author { login avatarUrl } reactionGroups { content viewerHasReacted reactors { totalCount } } }
... on ClosedEvent { id createdAt stateReason actor { login avatarUrl } }
... on ReopenedEvent { id createdAt actor { login avatarUrl } }
... on LabeledEvent { id createdAt actor { login avatarUrl } label { name color } }
... on UnlabeledEvent { id createdAt actor { login avatarUrl } label { name color } }
... on AssignedEvent { id createdAt actor { login avatarUrl } assignee { ... on User { login } ... on Bot { login } ... on Mannequin { login } ... on Organization { login } } }
... on UnassignedEvent { id createdAt actor { login avatarUrl } assignee { ... on User { login } ... on Bot { login } ... on Mannequin { login } ... on Organization { login } } }
... on RenamedTitleEvent { id createdAt actor { login avatarUrl } previousTitle currentTitle }
... on CrossReferencedEvent {
  id createdAt actor { login avatarUrl }
  source {
    ... on Issue { number title url repository { nameWithOwner } }
    ... on PullRequest { number title url repository { nameWithOwner } }
  }
}"#;
pub const SHARED_TYPES: &str = r#"ISSUE_COMMENT, CLOSED_EVENT, REOPENED_EVENT, LABELED_EVENT, UNLABELED_EVENT, ASSIGNED_EVENT,
UNASSIGNED_EVENT, RENAMED_TITLE_EVENT, CROSS_REFERENCED_EVENT"#;
pub const SHARED_DETAIL: &str = r#"id number title body url updatedAt createdAt authorAssociation reactionGroups { content viewerHasReacted reactors { totalCount } }
author { login avatarUrl }
labels(first: 100) { nodes { name color } }
comments { totalCount }
assignees(first: 10) { nodes { login avatarUrl } }
participants(first: 30) { nodes { login avatarUrl } }
milestone { title }"#;
pub const THREAD_COMMENT: &str = r#"id body createdAt url diffHunk authorAssociation author { login avatarUrl } reactionGroups { content viewerHasReacted reactors { totalCount } }
pullRequestReview { id }"#;
pub const EARLIER_TIMELINE: &str = r#"query($id: ID!, $before: String!) {
  node(id: $id) {
    ... on PullRequest { timelineItems(last: 100, before: $before, itemTypes: [ISSUE_COMMENT, CLOSED_EVENT, REOPENED_EVENT, LABELED_EVENT, UNLABELED_EVENT, ASSIGNED_EVENT,
UNASSIGNED_EVENT, RENAMED_TITLE_EVENT, CROSS_REFERENCED_EVENT, PULL_REQUEST_COMMIT, PULL_REQUEST_REVIEW,
              MERGED_EVENT, REVIEW_REQUESTED_EVENT, HEAD_REF_FORCE_PUSHED_EVENT,
              READY_FOR_REVIEW_EVENT, CONVERT_TO_DRAFT_EVENT]) {
  pageInfo { hasPreviousPage startCursor }
  nodes {
    __typename
    ... on IssueComment { id body createdAt url authorAssociation author { login avatarUrl } reactionGroups { content viewerHasReacted reactors { totalCount } } }
... on ClosedEvent { id createdAt stateReason actor { login avatarUrl } }
... on ReopenedEvent { id createdAt actor { login avatarUrl } }
... on LabeledEvent { id createdAt actor { login avatarUrl } label { name color } }
... on UnlabeledEvent { id createdAt actor { login avatarUrl } label { name color } }
... on AssignedEvent { id createdAt actor { login avatarUrl } assignee { ... on User { login } ... on Bot { login } ... on Mannequin { login } ... on Organization { login } } }
... on UnassignedEvent { id createdAt actor { login avatarUrl } assignee { ... on User { login } ... on Bot { login } ... on Mannequin { login } ... on Organization { login } } }
... on RenamedTitleEvent { id createdAt actor { login avatarUrl } previousTitle currentTitle }
... on CrossReferencedEvent {
  id createdAt actor { login avatarUrl }
  source {
    ... on Issue { number title url repository { nameWithOwner } }
    ... on PullRequest { number title url repository { nameWithOwner } }
  }
}
    ... on PullRequestReview { id body state createdAt url authorAssociation author { login avatarUrl } reactionGroups { content viewerHasReacted reactors { totalCount } } }
    ... on PullRequestCommit { id commit {
      abbreviatedOid messageHeadline committedDate url statusCheckRollup { state }
      author { name avatarUrl user { login avatarUrl } }
    } }
    ... on MergedEvent { id createdAt actor { login avatarUrl } mergeRefName mergeCommit: commit { abbreviatedOid } }
    ... on ReviewRequestedEvent { id createdAt actor { login avatarUrl } requestedReviewer { __typename
... on User { login avatarUrl } ... on Bot { login avatarUrl } ... on Mannequin { login avatarUrl }
... on Team { name slug } } }
    ... on HeadRefForcePushedEvent {
      id createdAt actor { login avatarUrl } beforeCommit { abbreviatedOid } afterCommit { abbreviatedOid }
    }
    ... on ReadyForReviewEvent { id createdAt actor { login avatarUrl } }
    ... on ConvertToDraftEvent { id createdAt actor { login avatarUrl } }
  }
} }
    ... on Issue { timelineItems(last: 100, before: $before, itemTypes: [ISSUE_COMMENT, CLOSED_EVENT, REOPENED_EVENT, LABELED_EVENT, UNLABELED_EVENT, ASSIGNED_EVENT,
UNASSIGNED_EVENT, RENAMED_TITLE_EVENT, CROSS_REFERENCED_EVENT]) {
  pageInfo { hasPreviousPage startCursor }
  nodes { __typename ... on IssueComment { id body createdAt url authorAssociation author { login avatarUrl } reactionGroups { content viewerHasReacted reactors { totalCount } } }
... on ClosedEvent { id createdAt stateReason actor { login avatarUrl } }
... on ReopenedEvent { id createdAt actor { login avatarUrl } }
... on LabeledEvent { id createdAt actor { login avatarUrl } label { name color } }
... on UnlabeledEvent { id createdAt actor { login avatarUrl } label { name color } }
... on AssignedEvent { id createdAt actor { login avatarUrl } assignee { ... on User { login } ... on Bot { login } ... on Mannequin { login } ... on Organization { login } } }
... on UnassignedEvent { id createdAt actor { login avatarUrl } assignee { ... on User { login } ... on Bot { login } ... on Mannequin { login } ... on Organization { login } } }
... on RenamedTitleEvent { id createdAt actor { login avatarUrl } previousTitle currentTitle }
... on CrossReferencedEvent {
  id createdAt actor { login avatarUrl }
  source {
    ... on Issue { number title url repository { nameWithOwner } }
    ... on PullRequest { number title url repository { nameWithOwner } }
  }
} }
} }
  }
}"#;
pub const EARLIER_THREADS: &str = r#"query($id: ID!, $before: String!) {
  node(id: $id) { ... on PullRequest { reviewThreads(last: 50, before: $before) { totalCount pageInfo { hasPreviousPage startCursor } nodes {
  id path line originalLine isResolved isOutdated diffSide
  viewerCanReply viewerCanResolve viewerCanUnresolve
  comments(first: 30) { pageInfo { hasNextPage endCursor } nodes { id body createdAt url diffHunk authorAssociation author { login avatarUrl } reactionGroups { content viewerHasReacted reactors { totalCount } }
pullRequestReview { id } } }
} } } }
}"#;
pub const LATER_REPLIES: &str = r#"query($id: ID!, $after: String!) {
  node(id: $id) {
    ... on PullRequestReviewThread { comments(first: 100, after: $after) {
      pageInfo { hasNextPage endCursor } nodes { id body createdAt url diffHunk authorAssociation author { login avatarUrl } reactionGroups { content viewerHasReacted reactors { totalCount } }
pullRequestReview { id } }
    } }
  }
}"#;
pub const ITEM_DETAIL: &str = r#"query($id: ID!) {
  node(id: $id) {
    __typename
    ... on PullRequest {
      id number title body url updatedAt createdAt authorAssociation reactionGroups { content viewerHasReacted reactors { totalCount } }
author { login avatarUrl }
labels(first: 100) { nodes { name color } }
comments { totalCount }
assignees(first: 10) { nodes { login avatarUrl } }
participants(first: 30) { nodes { login avatarUrl } }
milestone { title }
      state isDraft mergeable additions deletions reviewDecision headRefOid headRefName baseRefName
      repository {
        nameWithOwner mergeCommitAllowed squashMergeAllowed rebaseMergeAllowed
        autoMergeAllowed isArchived viewerPermission
      }
      viewerCanUpdate viewerCanAssign viewerCanLabel viewerCanUpdateBranch
      viewerCanEnableAutoMerge viewerCanDisableAutoMerge
      autoMergeRequest { mergeMethod enabledBy { login } }
      commits(last: 1) { totalCount nodes { commit { statusCheckRollup { state } } } }
      checkCommits: commits(last: 1) { nodes { commit { statusCheckRollup { contexts(first: 60) { totalCount nodes {
        ... on CheckRun { id name status conclusion detailsUrl }
        ... on StatusContext { id context state targetUrl }
      } } } } } }
      reviewRequests(first: 20) { nodes { requestedReviewer { __typename
... on User { login avatarUrl } ... on Bot { login avatarUrl } ... on Mannequin { login avatarUrl }
... on Team { name slug } } } }
      latestReviews(first: 30) { nodes { state author { __typename login avatarUrl } } }
      changedFiles
      reviewThreads(last: 50) { totalCount pageInfo { hasPreviousPage startCursor } nodes {
  id path line originalLine isResolved isOutdated diffSide
  viewerCanReply viewerCanResolve viewerCanUnresolve
  comments(first: 30) { pageInfo { hasNextPage endCursor } nodes { id body createdAt url diffHunk authorAssociation author { login avatarUrl } reactionGroups { content viewerHasReacted reactors { totalCount } }
pullRequestReview { id } } }
} }
      timelineItems(last: 100, itemTypes: [ISSUE_COMMENT, CLOSED_EVENT, REOPENED_EVENT, LABELED_EVENT, UNLABELED_EVENT, ASSIGNED_EVENT,
UNASSIGNED_EVENT, RENAMED_TITLE_EVENT, CROSS_REFERENCED_EVENT, PULL_REQUEST_COMMIT, PULL_REQUEST_REVIEW,
              MERGED_EVENT, REVIEW_REQUESTED_EVENT, HEAD_REF_FORCE_PUSHED_EVENT,
              READY_FOR_REVIEW_EVENT, CONVERT_TO_DRAFT_EVENT]) {
  pageInfo { hasPreviousPage startCursor }
  nodes {
    __typename
    ... on IssueComment { id body createdAt url authorAssociation author { login avatarUrl } reactionGroups { content viewerHasReacted reactors { totalCount } } }
... on ClosedEvent { id createdAt stateReason actor { login avatarUrl } }
... on ReopenedEvent { id createdAt actor { login avatarUrl } }
... on LabeledEvent { id createdAt actor { login avatarUrl } label { name color } }
... on UnlabeledEvent { id createdAt actor { login avatarUrl } label { name color } }
... on AssignedEvent { id createdAt actor { login avatarUrl } assignee { ... on User { login } ... on Bot { login } ... on Mannequin { login } ... on Organization { login } } }
... on UnassignedEvent { id createdAt actor { login avatarUrl } assignee { ... on User { login } ... on Bot { login } ... on Mannequin { login } ... on Organization { login } } }
... on RenamedTitleEvent { id createdAt actor { login avatarUrl } previousTitle currentTitle }
... on CrossReferencedEvent {
  id createdAt actor { login avatarUrl }
  source {
    ... on Issue { number title url repository { nameWithOwner } }
    ... on PullRequest { number title url repository { nameWithOwner } }
  }
}
    ... on PullRequestReview { id body state createdAt url authorAssociation author { login avatarUrl } reactionGroups { content viewerHasReacted reactors { totalCount } } }
    ... on PullRequestCommit { id commit {
      abbreviatedOid messageHeadline committedDate url statusCheckRollup { state }
      author { name avatarUrl user { login avatarUrl } }
    } }
    ... on MergedEvent { id createdAt actor { login avatarUrl } mergeRefName mergeCommit: commit { abbreviatedOid } }
    ... on ReviewRequestedEvent { id createdAt actor { login avatarUrl } requestedReviewer { __typename
... on User { login avatarUrl } ... on Bot { login avatarUrl } ... on Mannequin { login avatarUrl }
... on Team { name slug } } }
    ... on HeadRefForcePushedEvent {
      id createdAt actor { login avatarUrl } beforeCommit { abbreviatedOid } afterCommit { abbreviatedOid }
    }
    ... on ReadyForReviewEvent { id createdAt actor { login avatarUrl } }
    ... on ConvertToDraftEvent { id createdAt actor { login avatarUrl } }
  }
}
    }
    ... on Issue {
      id number title body url updatedAt createdAt authorAssociation reactionGroups { content viewerHasReacted reactors { totalCount } }
author { login avatarUrl }
labels(first: 100) { nodes { name color } }
comments { totalCount }
assignees(first: 10) { nodes { login avatarUrl } }
participants(first: 30) { nodes { login avatarUrl } }
milestone { title }
      issueState: state
      repository { nameWithOwner }
      timelineItems(last: 100, itemTypes: [ISSUE_COMMENT, CLOSED_EVENT, REOPENED_EVENT, LABELED_EVENT, UNLABELED_EVENT, ASSIGNED_EVENT,
UNASSIGNED_EVENT, RENAMED_TITLE_EVENT, CROSS_REFERENCED_EVENT]) {
  pageInfo { hasPreviousPage startCursor }
  nodes { __typename ... on IssueComment { id body createdAt url authorAssociation author { login avatarUrl } reactionGroups { content viewerHasReacted reactors { totalCount } } }
... on ClosedEvent { id createdAt stateReason actor { login avatarUrl } }
... on ReopenedEvent { id createdAt actor { login avatarUrl } }
... on LabeledEvent { id createdAt actor { login avatarUrl } label { name color } }
... on UnlabeledEvent { id createdAt actor { login avatarUrl } label { name color } }
... on AssignedEvent { id createdAt actor { login avatarUrl } assignee { ... on User { login } ... on Bot { login } ... on Mannequin { login } ... on Organization { login } } }
... on UnassignedEvent { id createdAt actor { login avatarUrl } assignee { ... on User { login } ... on Bot { login } ... on Mannequin { login } ... on Organization { login } } }
... on RenamedTitleEvent { id createdAt actor { login avatarUrl } previousTitle currentTitle }
... on CrossReferencedEvent {
  id createdAt actor { login avatarUrl }
  source {
    ... on Issue { number title url repository { nameWithOwner } }
    ... on PullRequest { number title url repository { nameWithOwner } }
  }
} }
}
    }
  }
}"#;
pub const ADD_REACTION: &str = r#"mutation($subject: ID!, $content: ReactionContent!) {
  addReaction(input: {subjectId: $subject, content: $content}) { reaction { content } }
}"#;
pub const REMOVE_REACTION: &str = r#"mutation($subject: ID!, $content: ReactionContent!) {
  removeReaction(input: {subjectId: $subject, content: $content}) { reaction { content } }
}"#;
pub const PROJECT_INFO: &str = r#"query($id: ID!) {
  node(id: $id) {
    ... on ProjectV2 {
      readme public createdAt
      creator { login avatarUrl }
      repositories(first: 30) { nodes { nameWithOwner } }
    }
  }
}"#;
pub const REACTIONS: &str =
    r#"reactionGroups { content viewerHasReacted reactors { totalCount } }"#;
pub const ACTOR: &str = r#"login avatarUrl"#;
pub const VIEWED_FILES: &str = r#"query($id: ID!, $cursor: String) {
  node(id: $id) { ... on PullRequest { files(first: 100, after: $cursor) {
    pageInfo { hasNextPage endCursor }
    nodes { path viewerViewedState }
  } } }
}"#;
pub const MARK_VIEWED: &str = r#"mutation($id: ID!, $path: String!) {
  markFileAsViewed(input: {pullRequestId: $id, path: $path}) { clientMutationId }
}"#;
pub const UNMARK_VIEWED: &str = r#"mutation($id: ID!, $path: String!) {
  unmarkFileAsViewed(input: {pullRequestId: $id, path: $path}) { clientMutationId }
}"#;
pub const ASSIGNABLE_USERS: &str = r#"query($owner: String!, $name: String!, $search: String) {
  repository(owner: $owner, name: $name) {
    assignableUsers(first: 50, query: $search) { nodes { login avatarUrl } }
  }
}"#;
pub const REPO_LABELS: &str = r#"query($owner: String!, $name: String!, $search: String) {
  repository(owner: $owner, name: $name) {
    labels(first: 100, query: $search, orderBy: {field: NAME, direction: ASC}) { nodes { name color } }
  }
}"#;
pub const MARK_READY: &str = r#"mutation($id: ID!) {
  markPullRequestReadyForReview(input: {pullRequestId: $id}) { pullRequest { id } }
}"#;
pub const CONVERT_TO_DRAFT: &str = r#"mutation($id: ID!) {
  convertPullRequestToDraft(input: {pullRequestId: $id}) { pullRequest { id } }
}"#;
pub const UPDATE_BRANCH: &str = r#"mutation($id: ID!, $head: GitObjectID) {
  updatePullRequestBranch(input: {pullRequestId: $id, expectedHeadOid: $head}) { pullRequest { id } }
}"#;
pub const ENABLE_AUTO_MERGE: &str = r#"mutation($id: ID!, $method: PullRequestMergeMethod!, $head: GitObjectID, $headline: String, $body: String) {
  enablePullRequestAutoMerge(input: {pullRequestId: $id, mergeMethod: $method, expectedHeadOid: $head,
                                     commitHeadline: $headline, commitBody: $body}) { pullRequest { id } }
}"#;
pub const DISABLE_AUTO_MERGE: &str = r#"mutation($id: ID!) {
  disablePullRequestAutoMerge(input: {pullRequestId: $id}) { pullRequest { id } }
}"#;
pub const PATH: &str = r#"/repos/\(item.repo)/pulls/\(item.number)/requested_reviewers"#;
pub const BRANCHES: &str = r#"query($owner: String!, $name: String!, $cursor: String) {
  repository(owner: $owner, name: $name) {
    refs(refPrefix: "refs/heads/", first: 100, after: $cursor) {
      pageInfo { hasNextPage endCursor }
      nodes { name target { ... on Commit { committedDate } } }
    }
  }
}"#;
pub const REPLY_TO_THREAD: &str = r#"mutation($thread: ID!, $body: String!) {
  addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: $thread, body: $body}) { comment { id } }
}"#;
pub const RESOLVE_THREAD: &str = r#"mutation($thread: ID!) { resolveReviewThread(input: {threadId: $thread}) { thread { id } } }"#;
pub const UNRESOLVE_THREAD: &str = r#"mutation($thread: ID!) { unresolveReviewThread(input: {threadId: $thread}) { thread { id } } }"#;
pub const QUERY: &str = r#""#;
pub const API_BASE: &str = r#"https://api.github.com"#;
pub const PULL_REQUEST_FIELDS: &str = r#"__typename id number title url state updatedAt isDraft mergeable additions deletions reviewDecision
headRefOid headRefName baseRefName
repository { nameWithOwner }
author { login avatarUrl }
comments { totalCount }
labels(first: 8) { nodes { name color } }
commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }"#;
pub const ISSUE_FIELDS: &str = r#"__typename id number title url issueState: state updatedAt
assignees(first: 10) { nodes { login avatarUrl } }
repository { nameWithOwner }
author { login avatarUrl }
comments { totalCount }
labels(first: 8) { nodes { name color } }"#;
pub const ITEM_FIELDS: &str = r#"... on PullRequest { __typename id number title url state updatedAt isDraft mergeable additions deletions reviewDecision
headRefOid headRefName baseRefName
repository { nameWithOwner }
author { login avatarUrl }
comments { totalCount }
labels(first: 8) { nodes { name color } }
commits(last: 1) { nodes { commit { statusCheckRollup { state } } } } }
... on Issue { __typename id number title url issueState: state updatedAt
assignees(first: 10) { nodes { login avatarUrl } }
repository { nameWithOwner }
author { login avatarUrl }
comments { totalCount }
labels(first: 8) { nodes { name color } } }"#;
pub const MERGE_MESSAGE: &str = r#"query($id: ID!, $method: PullRequestMergeMethod!) {
  node(id: $id) {
    ... on PullRequest { viewerMergeHeadlineText(mergeType: $method) viewerMergeBodyText(mergeType: $method) }
  }
}"#;
pub const SEARCH: &str = r#"query($q: String!, $after: String) {
  search(query: $q, type: ISSUE, first: 50, after: $after) {
    totalCount: issueCount
    pageInfo { hasNextPage endCursor }
    nodes { ... on PullRequest { __typename id number title url state updatedAt isDraft mergeable additions deletions reviewDecision
headRefOid headRefName baseRefName
repository { nameWithOwner }
author { login avatarUrl }
comments { totalCount }
labels(first: 8) { nodes { name color } }
commits(last: 1) { nodes { commit { statusCheckRollup { state } } } } }
... on Issue { __typename id number title url issueState: state updatedAt
assignees(first: 10) { nodes { login avatarUrl } }
repository { nameWithOwner }
author { login avatarUrl }
comments { totalCount }
labels(first: 8) { nodes { name color } } } }
  }
}"#;
pub const REPO_FIELDS: &str = r#"id nameWithOwner description url isPrivate isFork isArchived stargazerCount forkCount pushedAt viewerPermission viewerCanCreateIssues
pullRequests(states: OPEN) { totalCount }
issues(states: OPEN) { totalCount }
primaryLanguage { name color }
defaultBranchRef { name }"#;
pub const REPOSITORIES: &str = r#"query($cursor: String) {
  viewer {
    login
    repositories(first: 50, after: $cursor,
                 affiliations: [OWNER, COLLABORATOR, ORGANIZATION_MEMBER],
                 ownerAffiliations: [OWNER, COLLABORATOR, ORGANIZATION_MEMBER],
                 orderBy: {field: PUSHED_AT, direction: DESC}) {
      pageInfo { hasNextPage endCursor }
      nodes { id nameWithOwner description url isPrivate isFork isArchived stargazerCount forkCount pushedAt viewerPermission viewerCanCreateIssues
pullRequests(states: OPEN) { totalCount }
issues(states: OPEN) { totalCount }
primaryLanguage { name color }
defaultBranchRef { name } }
    }
  }
}"#;
pub const OPEN_REPO_PULL_REQUEST_FIELDS: &str = r#"pullRequests(first: 50, after: $prs, states: OPEN, orderBy: {field: UPDATED_AT, direction: DESC}) {
  totalCount pageInfo { hasNextPage endCursor } nodes { __typename id number title url state updatedAt isDraft mergeable additions deletions reviewDecision
headRefOid headRefName baseRefName
repository { nameWithOwner }
author { login avatarUrl }
comments { totalCount }
labels(first: 8) { nodes { name color } }
commits(last: 1) { nodes { commit { statusCheckRollup { state } } } } }
}"#;
pub const REPO_OPEN_PULL_REQUESTS: &str = r#"query($owner: String!, $name: String!, $prs: String) {
  repository(owner: $owner, name: $name) { pullRequests(first: 50, after: $prs, states: OPEN, orderBy: {field: UPDATED_AT, direction: DESC}) {
  totalCount pageInfo { hasNextPage endCursor } nodes { __typename id number title url state updatedAt isDraft mergeable additions deletions reviewDecision
headRefOid headRefName baseRefName
repository { nameWithOwner }
author { login avatarUrl }
comments { totalCount }
labels(first: 8) { nodes { name color } }
commits(last: 1) { nodes { commit { statusCheckRollup { state } } } } }
} }
}"#;
pub const REPO_ITEMS: &str = r#"query($owner: String!, $name: String!, $prs: String, $issues: String) {
  repository(owner: $owner, name: $name) {
    pullRequests(first: 50, after: $prs, states: OPEN, orderBy: {field: UPDATED_AT, direction: DESC}) {
  totalCount pageInfo { hasNextPage endCursor } nodes { __typename id number title url state updatedAt isDraft mergeable additions deletions reviewDecision
headRefOid headRefName baseRefName
repository { nameWithOwner }
author { login avatarUrl }
comments { totalCount }
labels(first: 8) { nodes { name color } }
commits(last: 1) { nodes { commit { statusCheckRollup { state } } } } }
}
    issues(first: 50, after: $issues, states: OPEN, orderBy: {field: UPDATED_AT, direction: DESC}) {
      totalCount pageInfo { hasNextPage endCursor } nodes { __typename id number title url issueState: state updatedAt
assignees(first: 10) { nodes { login avatarUrl } }
repository { nameWithOwner }
author { login avatarUrl }
comments { totalCount }
labels(first: 8) { nodes { name color } } }
    }
  }
}"#;
pub const PROJECT_FIELDS: &str = r#"id number title shortDescription url closed updatedAt
owner { ... on User { login } ... on Organization { login } }
items { totalCount }"#;
pub const USER_PROJECTS: &str = r#"query {
  viewer { projectsV2(first: 50, orderBy: {field: UPDATED_AT, direction: DESC}) { nodes { id number title shortDescription url closed updatedAt
owner { ... on User { login } ... on Organization { login } }
items { totalCount } } } }
}"#;
pub const ORG_PROJECTS: &str = r#"query {
  viewer {
    organizations(first: 30) {
      nodes { projectsV2(first: 30, orderBy: {field: UPDATED_AT, direction: DESC}) { nodes { id number title shortDescription url closed updatedAt
owner { ... on User { login } ... on Organization { login } }
items { totalCount } } } }
    }
  }
}"#;
pub const BOARD: &str = r#"query($id: ID!, $cursor: String) {
  node(id: $id) {
    ... on ProjectV2 {
      field(name: "Status") { ... on ProjectV2SingleSelectField { id options { id name color } } }
      items(first: 100, after: $cursor) {
        pageInfo { hasNextPage endCursor }
        nodes {
          id
          fieldValueByName(name: "Status") { ... on ProjectV2ItemFieldSingleSelectValue { optionId } }
          content {
            ... on PullRequest { __typename id number title url state updatedAt isDraft mergeable additions deletions reviewDecision
headRefOid headRefName baseRefName
repository { nameWithOwner }
author { login avatarUrl }
comments { totalCount }
labels(first: 8) { nodes { name color } }
commits(last: 1) { nodes { commit { statusCheckRollup { state } } } } }
... on Issue { __typename id number title url issueState: state updatedAt
assignees(first: 10) { nodes { login avatarUrl } }
repository { nameWithOwner }
author { login avatarUrl }
comments { totalCount }
labels(first: 8) { nodes { name color } } }
            ... on DraftIssue { __typename id title body updatedAt }
          }
        }
      }
    }
  }
}"#;
pub const MOVE_CARD: &str = r#"mutation($project: ID!, $item: ID!, $field: ID!, $option: String!) {
  updateProjectV2ItemFieldValue(input: {projectId: $project, itemId: $item, fieldId: $field,
                                        value: {singleSelectOptionId: $option}}) {
    projectV2Item { id }
  }
}"#;
pub const CLEAR_CARD_STATUS: &str = r#"mutation($project: ID!, $item: ID!, $field: ID!) {
  clearProjectV2ItemFieldValue(input: {projectId: $project, itemId: $item, fieldId: $field}) {
    projectV2Item { id }
  }
}"#;
pub const VIEWER: &str = r#"query { viewer { login name avatarUrl } }"#;
