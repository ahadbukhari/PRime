import SwiftUI

/// Strip under the diff that counts the pending comments and leads to submitting them.
struct ReviewBar: View {
    let count: Int
    let discard: () -> Void
    let finish: () -> Void
    @State private var confirmDiscard = false

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(spacing: 10) {
                if count == 0 {
                    Text("Point at a line and press + to comment. Shift-click another to cover several lines.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Label("\(count) pending comment\(count == 1 ? "" : "s")", systemImage: "bubble.left.and.text.bubble.right")
                        .font(.callout.weight(.semibold))
                }
                Spacer(minLength: 8)
                if count > 0 {
                    Button("Discard") { confirmDiscard = true }
                        .buttonStyle(ActionStyle(color: .red))
                }
                Button("Finish Review…", action: finish)
                    .buttonStyle(ActionStyle(prominent: count > 0))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .confirmationDialog("Discard \(count) pending comment\(count == 1 ? "" : "s")?", isPresented: $confirmDiscard) {
            Button("Discard", role: .destructive, action: discard)
        }
    }
}

/// Gathers the summary and verdict and sends them with the pending comments.
struct ReviewSheet: View {
    let item: WorkItem
    let store: AppStore
    let composer: ReviewComposer
    @State var verdict: ReviewVerdict
    let submitted: (ReviewVerdict) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isSending = false
    @State private var error: String?
    @FocusState private var focused: Bool

    private var draft: ReviewDraft? { store.reviewDrafts[item.id] }
    private var comments: [DraftComment] { draft?.comments ?? [] }
    private var summary: String { composer.summary.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// GitHub takes no verdict on your own pull request, or once it is closed.
    private var verdicts: [ReviewVerdict] {
        item.author == store.viewer?.login || item.state != .open ? [.comment] : ReviewVerdict.allCases
    }

    private var isStale: Bool {
        guard !comments.isEmpty, let written = draft?.commit, let head = item.headSHA else { return false }
        return written != head
    }

    /// Why the review can't be sent yet.
    private var problem: String? {
        if store.isDemo { return "Actions are turned off while showing demo data." }
        if verdict == .requestChanges && summary.isEmpty { return "Say what needs to change in the summary." }
        if verdict == .comment && summary.isEmpty && comments.isEmpty { return "Write a summary or comment on a line." }
        return nil
    }

    var body: some View {
        @Bindable var composer = composer
        VStack(alignment: .leading, spacing: 14) {
            Text("Review \(item.reference)").font(.system(size: 15, weight: .semibold))
            TextField("Summary… Markdown is supported", text: $composer.summary, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(4...10)
                .focused($focused)
                .padding(10)
                .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
            if verdicts.count > 1 {
                Picker("Verdict", selection: $verdict) {
                    ForEach(verdicts, id: \.self) { Text($0.label).tag($0) }
                }
                .segmentedStyle(fill: true)
            }
            if !comments.isEmpty {
                Text("\(comments.count) line comment\(comments.count == 1 ? "" : "s")")
                    .font(.system(size: 13, weight: .semibold))
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(comments) { comment in
                            HStack(alignment: .top, spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(comment.range.path) · \(comment.range.label)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.head)
                                    Text(comment.body).font(.callout).lineLimit(3)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Button("Delete", systemImage: "trash") { store.removeDraft(comment.id, from: item) }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.borderless)
                            }
                            .card(padding: 10)
                        }
                    }
                }
                .frame(maxHeight: 220)
            }
            if isStale {
                note("New commits arrived after you started these comments. They stay on the commit you reviewed.",
                     color: .orange)
            }
            if let error { note(error, color: .red) }
            HStack(spacing: 10) {
                Button(action: send) {
                    LoadingLabel("Submit Review", working: "Submitting Review…", isWorking: isSending)
                }
                    .buttonStyle(ActionStyle(color: Color(hex: "1F8F45"), prominent: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(problem != nil || isSending)
                Button("Cancel") { dismiss() }
                    .buttonStyle(ActionStyle(color: .primary))
                    .keyboardShortcut(.cancelAction)
                if let problem {
                    Text(problem).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(20)
        .frame(width: 540)
        .onAppear {
            if !verdicts.contains(verdict) { verdict = .comment }
            focused = true
        }
    }

    private func note(_ text: String, color: Color) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func send() {
        guard !isSending, problem == nil else { return }
        isSending = true
        error = nil
        let (verdict, body, comments) = (verdict, summary, comments)
        let commit = comments.isEmpty ? nil : draft?.commit
        Task {
            defer { isSending = false }
            do {
                try await store.service.submitReview(item, verdict: verdict, body: body,
                                                     comments: comments, commit: commit)
                store.clearDrafts(of: item)
                composer.summary = ""
                composer.close()
                submitted(verdict)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
