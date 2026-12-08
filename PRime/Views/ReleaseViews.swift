import SwiftUI

/// The Releases tab of a repository.
struct ReleaseList: View {
    let repo: Repo
    let releases: [RepoRelease]
    /// Workflow runs of this repository, used to show how each release's build went.
    let runs: [WorkflowRun]
    let error: String?
    let store: AppStore
    let reload: () async -> Void

    @State private var showNew = false
    @State private var publishing: RepoRelease?
    @State private var publishError: String?
    @State private var publishingID: RepoRelease.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button("Make Release…", systemImage: "tag.fill") { showNew = true }
                .buttonStyle(ActionStyle(color: Color(hex: "1F8F45")))
                .disabled(repo.isArchived)
            if let message = publishError ?? error {
                Text(message).font(.callout).foregroundStyle(.red)
            }
            if releases.isEmpty {
                Text("No releases yet").foregroundStyle(.secondary)
            }
            ForEach(releases) { release in
                ReleaseCard(release: release,
                            build: runs.first { $0.event == "release" && $0.head_branch == release.tag_name },
                            canPublish: !store.isDemo && !repo.isArchived && publishingID == nil,
                            isPublishing: publishingID == release.id,
                            openRun: { store.open(.run($0)) },
                            publish: { publishing = release })
            }
        }
        .sheet(isPresented: $showNew) {
            NewReleaseSheet(repo: repo, existing: releases, store: store, created: reload)
        }
        .confirmationDialog("Publish \(publishing?.title ?? "this release")?",
                            isPresented: Binding(get: { publishing != nil }, set: { if !$0 { publishing = nil } }),
                            presenting: publishing) { release in
            Button("Publish Release") {
                guard publishingID == nil else { return }
                publishingID = release.id
                publishError = nil
                Task {
                    defer { publishingID = nil }
                    do {
                        try await store.service.publish(release, in: repo.fullName)
                        publishError = nil
                        await reload()
                    } catch {
                        publishError = error.localizedDescription
                    }
                }
            }
        } message: { _ in
            Text(publishWarning(repo))
        }
    }
}

private func publishWarning(_ repo: Repo) -> String {
    (repo.isPrivate ? "Everyone with access to the repository will see it." : "It will be visible to everyone.")
        + " Watchers may be notified, and workflows that run on releases will start."
}

private struct ReleaseCard: View {
    let release: RepoRelease
    let build: WorkflowRun?
    let canPublish: Bool
    let isPublishing: Bool
    let openRun: (WorkflowRun) -> Void
    let publish: () -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(release.title).font(.headline).textSelection(.enabled)
                if release.draft { Pill(text: "Draft", color: .orange) }
                if release.prerelease { Pill(text: "Pre-release", color: .purple) }
                Spacer()
                if release.draft {
                    Button(action: publish) {
                        LoadingLabel("Publish…", working: "Publishing…", isWorking: isPublishing)
                    }
                        .buttonStyle(ActionStyle(color: Color(hex: "1F8F45"), prominent: true))
                        .disabled(!canPublish)
                }
                Link(destination: release.html_url) { Image(systemName: "safari") }
                    .help("Open on GitHub")
            }
            HStack(spacing: 8) {
                Label(release.tag_name, systemImage: "tag")
                    .font(.system(size: 12, design: .monospaced))
                if let author = release.author {
                    Avatar(url: author.avatar_url, login: author.login, size: 14)
                    Text(author.login)
                }
                Text(release.published_at ?? release.created_at, format: .dateTime.day().month().year())
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if let build {
                Button { openRun(build) } label: {
                    Label(buildLabel(build.state), systemImage: build.state.symbol)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(build.state.color)
                }
                .buttonStyle(.plain)
                .help("Show the workflow run")
            }
            ForEach(release.assets) { asset in
                Link(destination: asset.browser_download_url) {
                    HStack {
                        Label(asset.name, systemImage: "shippingbox")
                        Spacer()
                        Text("\(asset.size.formatted(.byteCount(style: .file))) · \(asset.download_count) downloads")
                            .foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
            }
            if let body = release.body, !body.isEmpty {
                DisclosureGroup("Release notes", isExpanded: $expanded) {
                    MarkdownView(text: body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                }
                .font(.callout)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func buildLabel(_ state: RunState) -> String {
        switch state {
        case .success: "Build succeeded"
        case .failure: "Build failed"
        case .running: "Building…"
        case .queued: "Build queued"
        case .cancelled: "Build cancelled"
        case .skipped, .other: "Build finished"
        }
    }
}

struct NewReleaseSheet: View {
    let repo: Repo
    let existing: [RepoRelease]
    let store: AppStore
    let created: () async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var tag: String
    @State private var target: String
    @State private var title = ""
    @State private var notes = ""
    @State private var prerelease = false
    @State private var latest = true
    private enum Operation { case notes, draft, publish }
    @State private var operation: Operation?
    private var isWorking: Bool { operation != nil }
    @State private var confirming = false
    @State private var error: String?

    init(repo: Repo, existing: [RepoRelease], store: AppStore, created: @escaping () async -> Void) {
        self.repo = repo
        self.existing = existing
        self.store = store
        self.created = created
        let previous = existing.first { !$0.draft }?.tag_name
        _tag = State(initialValue: previous.map { RepoRelease.tag(after: $0) ?? "" } ?? "v1.0.0")
        _target = State(initialValue: repo.defaultBranch ?? "main")
    }

    private var tagProblem: String? {
        if tag.isEmpty { return nil }
        if !RepoRelease.isValidTag(tag) { return "A tag cannot contain spaces or any of ~ ^ : ? * [ \\" }
        if existing.contains(where: { $0.tag_name == tag }) { return "A release already uses the tag \(tag)." }
        return nil
    }

    private var canSend: Bool {
        RepoRelease.isValidTag(tag) && tagProblem == nil && !target.isEmpty && !isWorking && !store.isDemo
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Make a release of \(repo.fullName)").font(.title3.bold())
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Tag")
                    TextField("v1.2.3", text: $tag).font(.system(.body, design: .monospaced))
                }
                GridRow {
                    Text("Target")
                    TextField("Branch or commit", text: $target).font(.system(.body, design: .monospaced))
                }
                GridRow {
                    Text("Title")
                    TextField(tag.isEmpty ? "Release title" : tag, text: $title)
                }
            }
            .textFieldStyle(.roundedBorder)
            if let tagProblem {
                Text(tagProblem).font(.caption).foregroundStyle(.red)
            } else if let previous = existing.first(where: { !$0.draft }) {
                Text("Previous release: \(previous.tag_name). The tag is made from \(target), so merge the release pull request first. Making the release builds the app and attaches the disk image.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text("Release notes")
                Spacer()
                Button(action: generate) {
                    LoadingLabel("Generate Notes", working: "Generating Notes…",
                                 isWorking: operation == .notes, systemImage: "wand.and.stars")
                }
                    .disabled(!RepoRelease.isValidTag(tag) || target.isEmpty || isWorking || store.isDemo)
                    .help("List the pull requests merged since the previous release")
            }
            TextEditor(text: $notes)
                .font(.body)
                .frame(height: 170)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
            Text("Leave this empty and the build writes the notes: the CHANGELOG entry for the version, then the merged pull requests.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("This is a pre-release", isOn: $prerelease)
            Toggle("Set as the latest release", isOn: $latest).disabled(prerelease)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            HStack {
                if store.isDemo { Text("Disabled with demo data").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button { send(draft: true) } label: {
                    LoadingLabel("Save Draft", working: "Saving Draft…", isWorking: operation == .draft)
                }
                .disabled(!canSend)
                Button { confirming = true } label: {
                    LoadingLabel("Make Release…", working: "Publishing Release…", isWorking: operation == .publish)
                }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSend)
            }
        }
        .padding(20)
        .frame(width: 560)
        .confirmationDialog("Publish \(tag)?", isPresented: $confirming) {
            Button("Make Release") { send(draft: false) }
        } message: {
            Text(publishWarning(repo))
        }
    }

    private func generate() {
        guard !isWorking else { return }
        operation = .notes
        error = nil
        Task {
            defer { operation = nil }
            do {
                let generated = try await store.service.releaseNotes(in: repo.fullName, tag: tag, target: target)
                // Keep anything already typed above the generated list.
                notes = notes.isEmpty ? generated.body : notes + "\n\n" + generated.body
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func send(draft: Bool) {
        guard canSend else { return }
        let release = NewRelease(tag_name: tag, target_commitish: target, name: title.isEmpty ? tag : title,
                                 body: notes, draft: draft, prerelease: prerelease,
                                 make_latest: latest && !prerelease ? "true" : "false")
        operation = draft ? .draft : .publish
        error = nil
        Task {
            defer { operation = nil }
            do {
                try await store.service.createRelease(release, in: repo.fullName)
                dismiss()
                await created()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
