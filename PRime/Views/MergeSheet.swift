import SwiftUI

/// The confirmation before merging, laid out like the one on github.com: the commit message and
/// description GitHub would use, ready to edit.
struct MergeSheet: View {
    let item: WorkItem
    let method: MergeMethod
    /// Whether this arranges for GitHub to merge later instead of merging now.
    var isAutoMerge = false
    let store: AppStore
    /// Nil leaves the wording to GitHub.
    let confirm: (MergeMessage?) -> Void

    @State private var headline = ""
    @State private var description = ""
    @State private var isLoading = true
    @State private var loaded = false
    @State private var error: String?
    @FocusState private var focus: Field?
    @Environment(\.dismiss) private var dismiss

    private enum Field { case headline, description }

    /// Rebasing replays the existing commits, so there is no new message to write.
    private var writesMessage: Bool { method != .rebase }

    private var title: String {
        if isAutoMerge {
            return switch method {
            case .merge: "Enable auto-merge"
            case .squash: "Enable auto-merge (squash)"
            case .rebase: "Enable auto-merge (rebase)"
            }
        }
        return switch method {
        case .merge: "Confirm merge"
        case .squash: "Confirm squash and merge"
        case .rebase: "Confirm rebase and merge"
        }
    }

    private var canConfirm: Bool {
        !writesMessage || (!isLoading && (!loaded || !headline.trimmingCharacters(in: .whitespaces).isEmpty))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            titleBar
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                if writesMessage {
                    fields
                } else {
                    Text(method.explanation(commits: item.commitCount))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if isAutoMerge {
                    Text("GitHub will merge this pull request once all of its requirements are met.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                note
                buttons
            }
            .padding(20)
        }
        .frame(width: 580)
        .task {
            await load()
            // As on github.com, the cursor starts in the description, not over the selected message.
            if writesMessage { focus = .description }
        }
    }

    private var titleBar: some View {
        HStack {
            Text(title).font(.system(size: 15, weight: .semibold))
            Spacer()
            Button("Close", systemImage: "xmark") { dismiss() }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 15)
    }

    @ViewBuilder
    private var fields: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Commit message").font(.system(size: 13, weight: .semibold))
            TextField("Commit message", text: $headline)
                .textFieldStyle(.plain)
                .focused($focus, equals: .headline)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .modifier(FieldBorder(isFocused: focus == .headline))
        }
        VStack(alignment: .leading, spacing: 6) {
            Text("Extended description").font(.system(size: 13, weight: .semibold))
            TextEditor(text: $description)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .focused($focus, equals: .description)
                .padding(.horizontal, 7)
                .padding(.vertical, 8)
                .frame(height: 150)
                .modifier(FieldBorder(isFocused: focus == .description))
                .accessibilityLabel("Extended description")
        }
    }

    @ViewBuilder
    private var note: some View {
        if let error {
            Label("\(error) GitHub's default wording will be used if you leave this empty.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        // GitHub doesn't tell apps which address it will pick, so this names the account instead.
        let author = store.viewer.map { "@\($0.login)" } ?? "your account"
        Text("This commit will be authored by \(author), with the commit email chosen in your [GitHub email settings](https://github.com/settings/emails).")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button(title) {
                confirm(message)
                dismiss()
            }
            .buttonStyle(ActionStyle(color: Color(hex: "1F8F45"), prominent: true))
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!canConfirm)
            Button("Cancel") { dismiss() }
                .buttonStyle(ActionStyle(color: .primary))
                .keyboardShortcut(.cancelAction)
            if isLoading && writesMessage {
                ProgressView().controlSize(.small)
            }
        }
    }

    /// What was typed, unless there is nothing of ours to send.
    private var message: MergeMessage? {
        guard writesMessage, loaded || !headline.isEmpty || !description.isEmpty else { return nil }
        return MergeMessage(headline: headline.trimmingCharacters(in: .whitespacesAndNewlines),
                            body: description)
    }

    private func load() async {
        guard writesMessage else { return }
        defer { isLoading = false }
        #if DEBUG
        if store.isDemo {
            headline = "Merge pull request #\(item.number) from \(item.headBranch ?? "branch")"
            description = item.title
            loaded = true
            return
        }
        #endif
        do {
            let defaults = try await store.service.mergeMessage(for: item, method: method)
            headline = defaults.headline
            description = defaults.body
            loaded = true
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct FieldBorder: ViewModifier {
    let isFocused: Bool

    func body(content: Content) -> some View {
        content
            .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(isFocused ? Theme.blue : Color.primary.opacity(0.18),
                                  lineWidth: isFocused ? 2 : 1)
            }
    }
}
