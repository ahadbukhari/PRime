import SwiftUI

extension RunState {
    var symbol: String {
        switch self {
        case .success: "checkmark"
        case .failure: "xmark"
        case .running: "arrow.triangle.2.circlepath"
        case .queued: "clock"
        case .cancelled: "slash.circle"
        case .skipped: "forward.end"
        case .other: "minus"
        }
    }

    var color: Color {
        switch self {
        case .success: Color(hex: "2DA44E")
        case .failure: .red
        case .running: .orange
        case .queued: Color(hex: "C9A227")
        case .cancelled, .skipped, .other: .gray
        }
    }

    var label: String {
        switch self {
        case .success: "Success"
        case .failure: "Failed"
        case .running: "In progress"
        case .queued: "Queued"
        case .cancelled: "Cancelled"
        case .skipped: "Skipped"
        case .other: "Completed"
        }
    }
}

private func elapsed(from start: Date?, to end: Date?) -> String? {
    guard let start, let end, end >= start else { return nil }
    return Duration.seconds(end.timeIntervalSince(start)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow))
}

struct RunRow: View {
    let run: WorkflowRun
    var isSelected = false

    var body: some View {
        TileRow(title: run.display_title,
                subtitle: "\(run.workflowName) #\(run.run_number) · \(run.head_branch ?? "—")",
                isSelected: isSelected) {
            IconTile(symbol: run.state.symbol, color: run.state.color)
        } trailing: {
            Text(run.created_at, format: .relative(presentation: .numeric, unitsStyle: .narrow)).fixedSize()
        }
    }
}

private extension RunFilter {
    var symbol: String {
        switch self {
        case .all: "play.fill"
        case .active: "arrow.triangle.2.circlepath"
        case .failed: "xmark.circle.fill"
        }
    }
}

struct RunListColumn: View {
    let store: AppStore
    let filter: RunFilter

    private var visible: [WorkflowRun] {
        store.runs.filter { filter.includes($0) && $0.matches(store.search) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                GroupedRows(groups: visible.groupedByRepo(\.repo), store: store) { run in
                    Button {
                        store.selected = .run(run)
                        store.path = []
                    } label: {
                        RunRow(run: run, isSelected: isSelected(run))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(8)
        }
        .overlay {
            if visible.isEmpty {
                if store.isLoading && store.runs.isEmpty {
                    ProgressView("Loading workflow runs…")
                } else if let error = store.runsError {
                    EmptyState(title: "Can't load workflows", symbol: "exclamationmark.triangle", message: error)
                } else {
                    EmptyState(title: "No workflow runs", symbol: "play.circle",
                               message: "Runs from your most recently active repositories appear here.")
                }
            }
        }
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                ColumnHeader(title: "Workflows", subtitle: "\(filter.rawValue) · \(counted(visible.count, "run"))") {
                    ListMenu(store: store) {}
                }
                FilterChips(label: "Show",
                            chips: [RunFilter.all, .active, .failed].map { .init(value: $0, title: $0.rawValue, symbol: $0.symbol) },
                            selection: Binding(get: { filter }, set: { store.selection = .workflows($0) }))
            }
        }
        .task(id: visible.first?.id) {
            if store.selected == nil, let first = visible.groupedByRepo(\.repo).first?.items.first {
                store.selected = .run(first)
            }
        }
    }

    private func isSelected(_ run: WorkflowRun) -> Bool {
        if case .run(let selected) = store.selected { return selected.id == run.id }
        return false
    }
}

struct RunDetailView: View {
    let store: AppStore

    @State private var run: WorkflowRun
    @State private var jobs: [WorkflowJob] = []
    @State private var artifacts: [WorkflowArtifact] = []
    @State private var hasReadArtifacts = false
    @State private var isLoading = true
    @State private var isActing = false
    @State private var message: String?
    @State private var failed = false
    @State private var logJob: WorkflowJob?
    @State private var showDispatch = false
    @State private var reload = 0

    init(run: WorkflowRun, store: AppStore) {
        self.store = store
        _run = State(initialValue: run)
    }

    private var canAct: Bool { !isActing && !store.isDemo }

    var body: some View {
        VStack(spacing: 0) {
            DetailBar(store: store, url: run.html_url) {
                IconTile(letter: String(run.repo.drop { $0 != "/" }.dropFirst()), color: .forRepo(run.repo), size: 20)
                Text(run.repo).lineLimit(1)
            } actions: {
                if isActing { ProgressView().controlSize(.small) }
            }
            if let message {
                HStack {
                    Image(systemName: failed ? "xmark.octagon.fill" : "checkmark.circle.fill")
                        .foregroundStyle(failed ? .red : .green)
                    Text(message)
                    Spacer()
                    Button("Dismiss") { self.message = nil }
                }
                .padding(10)
                .background((failed ? Color.red : .green).opacity(0.1))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    actions
                    fields
                    Text("Jobs").font(.title3.bold())
                    ForEach(jobs) { job in
                        JobCard(job: job, startsExpanded: job.state == .failure || job.state == .running) {
                            logJob = job
                        }
                    }
                    if jobs.isEmpty {
                        if isLoading { ProgressView().frame(maxWidth: .infinity) } else { Text("No jobs").foregroundStyle(.secondary) }
                    }
                    if !artifacts.isEmpty {
                        Text("Artifacts").font(.title3.bold())
                        ArtifactList(artifacts: artifacts, repo: run.repo, store: store) { show($0, failed: true) }
                        if artifacts.count >= GitHubService.artifactLimit {
                            MoreNotice(message: "Only the first \(GitHubService.artifactLimit) artifacts are listed.",
                                       url: run.html_url)
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: 860)
                .frame(maxWidth: .infinity)
            }
        }
        .sheet(item: $logJob) { LogSheet(job: $0, repo: run.repo, store: store) }
        .sheet(isPresented: $showDispatch) {
            DispatchSheet(repo: run.repo, branch: run.head_branch ?? "main", store: store)
        }
        .task(id: reload) { await watch() }
    }

    private var header: some View {
        HStack(spacing: 18) {
            IconTile(symbol: run.state.symbol, color: run.state.color, size: 68)
            VStack(alignment: .leading, spacing: 6) {
                Text(run.display_title).font(.system(size: 22, weight: .bold)).textSelection(.enabled)
                HStack(spacing: 6) {
                    Pill(text: run.state.label, color: run.state.color)
                    Text("\(run.workflowName) #\(run.run_number)").foregroundStyle(.secondary)
                }
            }
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if run.state.isActive {
                    Button("Cancel Run", systemImage: "stop.fill") {
                        perform("Cancellation requested.") { [run] in try await store.service.cancel(run) }
                    }
                    .buttonStyle(ActionStyle(color: .red, prominent: true))
                } else {
                    Button("Re-run All Jobs", systemImage: "arrow.clockwise") {
                        perform("Re-run requested.") { [run] in try await store.service.rerun(run, failedOnly: false) }
                    }
                    .buttonStyle(ActionStyle(prominent: true))
                    if run.state == .failure || run.state == .cancelled {
                        Button("Re-run Failed Jobs", systemImage: "arrow.counterclockwise") {
                            perform("Re-run of failed jobs requested.") { [run] in try await store.service.rerun(run, failedOnly: true) }
                        }
                        .buttonStyle(ActionStyle(color: .red))
                    }
                }
                Button("Run Workflow…", systemImage: "play.fill") { showDispatch = true }
                    .buttonStyle(ActionStyle(color: Color(hex: "1F8F45")))
            }
            .disabled(!canAct)
            if store.isDemo {
                Label("Actions are turned off while showing demo data.", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var fields: some View {
        FieldGroup {
            Field(label: "triggered by") {
                HStack(spacing: 8) {
                    if let actor = run.actor {
                        Avatar(url: actor.avatar_url, login: actor.login, size: 20)
                        Text(actor.login)
                    }
                    Text("via \(run.event)").foregroundStyle(.secondary)
                }
            }
            Field(label: "branch and commit") {
                Text("\(run.head_branch ?? "—") · \(String(run.head_sha.prefix(7)))")
                    .font(.system(size: 13, design: .monospaced))
                    .textSelection(.enabled)
            }
            Field(label: "timing") {
                HStack {
                    Text(run.created_at.formatted(date: .abbreviated, time: .shortened))
                    Spacer()
                    if !run.state.isActive, let time = elapsed(from: run.run_started_at ?? run.created_at, to: run.updated_at) {
                        Text(time).foregroundStyle(.secondary)
                    }
                    if let attempt = run.run_attempt, attempt > 1 {
                        Pill(text: "Attempt \(attempt)", color: .gray)
                    }
                }
            }
        }
    }

    /// Loads the run, then keeps polling while it is still going.
    private func watch() async {
        #if DEBUG
        if store.isDemo {
            jobs = DemoData.jobs(for: run)
            artifacts = DemoData.artifacts(for: run)
            isLoading = false
            return
        }
        #endif
        var limitMessage: String?
        repeat {
            do {
                run = try await store.service.run(run.id, in: run.repo)
                jobs = try await store.service.jobs(for: run)
                store.update(run)
                // Read once while the run goes on, and again when it has finished.
                if !hasReadArtifacts || !run.state.isActive { try await readArtifacts() }
                if message == limitMessage { message = nil }
            } catch let limit as RateLimit {
                if Task.isCancelled { return }
                limitMessage = limit.localizedDescription
                show(limit.localizedDescription, failed: true)
            } catch {
                if Task.isCancelled { return }
                show(error.localizedDescription, failed: true)
                break
            }
            isLoading = false
            // After a limit the state shown may be old, or nothing may have been read yet: ask again.
            let isLimited = await store.service.rateStatus().limit(for: [.core]) != nil
            guard run.state.isActive || isLimited else { break }
            await store.pause(for: 10, using: [.core])
        } while !Task.isCancelled
        isLoading = false
    }

    /// The run is worth following even when its artifacts can't be listed.
    private func readArtifacts() async throws {
        do {
            artifacts = try await store.service.artifacts(of: run)
            hasReadArtifacts = true
        } catch let limit as RateLimit {
            throw limit
        } catch {
            if !Task.isCancelled { show("Couldn't list the artifacts. \(error.localizedDescription)", failed: true) }
        }
    }

    private func perform(_ success: String, _ action: @escaping () async throws -> Void) {
        guard !isActing else { return }
        isActing = true
        message = nil
        Task {
            do {
                try await action()
                show(success, failed: false)
                // GitHub takes a moment to reflect the change.
                try? await Task.sleep(for: .seconds(2))
                reload += 1
            } catch {
                show(error.localizedDescription, failed: true)
            }
            isActing = false
        }
    }

    private func show(_ text: String, failed: Bool) {
        message = text
        self.failed = failed
    }
}

private struct JobCard: View {
    let job: WorkflowJob
    let showLog: () -> Void
    @State private var expanded: Bool

    init(job: WorkflowJob, startsExpanded: Bool, showLog: @escaping () -> Void) {
        self.job = job
        self.showLog = showLog
        _expanded = State(initialValue: startsExpanded)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    expanded.toggle()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").frame(width: 12)
                        IconTile(symbol: job.state.symbol, color: job.state.color, size: 24)
                        Text(job.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        Spacer()
                        if let time = elapsed(from: job.started_at, to: job.completed_at) {
                            Text(time).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                Button("Log", systemImage: "text.alignleft", action: showLog)
                    .controlSize(.small)
                    .disabled(job.state == .queued || job.state == .skipped)
            }
            .padding(12)

            if expanded {
                ForEach(job.steps ?? []) { step in
                    Rectangle().fill(Theme.line).frame(height: 1)
                    HStack(spacing: 10) {
                        Image(systemName: step.state.symbol)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(step.state.color)
                            .frame(width: 16)
                        Text(step.name).font(.system(size: 13)).lineLimit(1)
                        Spacer()
                    }
                    .padding(.leading, 44)
                    .padding(.trailing, 12)
                    .padding(.vertical, 7)
                }
            }
        }
        .card(padding: 0)
    }
}

private struct ArtifactList: View {
    let artifacts: [WorkflowArtifact]
    let repo: String
    let store: AppStore
    let failed: (String) -> Void

    @State private var loading: Set<Int> = []
    @State private var saved: [Int: URL] = [:]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(artifacts) { artifact in
                if artifact.id != artifacts.first?.id { Rectangle().fill(Theme.line).frame(height: 1) }
                HStack(spacing: 10) {
                    IconTile(symbol: "shippingbox.fill", color: artifact.expired ? .gray : .blue, size: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(artifact.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Text(detail(of: artifact)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if loading.contains(artifact.id) {
                        ProgressView().controlSize(.small).accessibilityLabel("Downloading \(artifact.name)")
                    } else if let url = saved[artifact.id] {
                        Button("Show in Finder", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                        .controlSize(.small)
                    } else {
                        Button("Download", systemImage: "arrow.down.circle") { download(artifact) }
                            .controlSize(.small)
                            .disabled(artifact.expired || store.isDemo)
                            .help(artifact.expired ? "GitHub no longer keeps this artifact." : "Save to your Downloads folder")
                    }
                }
                .padding(12)
            }
        }
        .card(padding: 0)
    }

    private func detail(of artifact: WorkflowArtifact) -> String {
        let size = artifact.size_in_bytes.formatted(.byteCount(style: .file))
        if artifact.expired { return "\(size) · Expired" }
        return artifact.expires_at.map { "\(size) · Kept until \($0.formatted(date: .abbreviated, time: .omitted))" } ?? size
    }

    private func download(_ artifact: WorkflowArtifact) {
        guard loading.insert(artifact.id).inserted else { return }
        Task {
            do {
                saved[artifact.id] = try await store.service.download(artifact, in: repo, to: .downloadsDirectory)
            } catch {
                failed("Couldn't download \(artifact.name). \(error.localizedDescription)")
            }
            loading.remove(artifact.id)
        }
    }
}

private struct LogSheet: View {
    let job: WorkflowJob
    let repo: String
    let store: AppStore

    @Environment(\.dismiss) private var dismiss
    @State private var lines: [String]?
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                IconTile(symbol: job.state.symbol, color: job.state.color, size: 24)
                Text(job.name).font(.headline).lineLimit(1)
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString((lines ?? []).joined(separator: "\n"), forType: .string)
                }
                .disabled(lines == nil)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(14)
            Divider()
            if let lines {
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            Text(line.isEmpty ? " " : line)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(line.contains("##[error]") ? .red : .primary)
                                .fixedSize()
                        }
                    }
                    .textSelection(.enabled)
                    .padding(12)
                }
                .defaultScrollAnchor(.bottomLeading)
            } else if let error {
                EmptyState(title: "Can't load the log", symbol: "exclamationmark.triangle", message: error)
            } else {
                ProgressView("Loading log…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 860, height: 560)
        .task {
            #if DEBUG
            if store.isDemo {
                lines = ["Run swift build", "Compiling PRime…", "##[error]Tests failed: 1 of 42", "Process completed with exit code 1."]
                return
            }
            #endif
            do {
                let text = try await store.service.log(for: job, in: repo)
                // Strip the timestamp GitHub puts in front of every line, and terminal colour codes.
                lines = text.split(separator: "\n", omittingEmptySubsequences: false).map {
                    String($0).replacing(/^\d{4}-\d\d-\d\dT[\d:.]+Z\s/, with: "").replacing(/\u{1B}\[[0-9;]*m/, with: "")
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct DispatchSheet: View {
    let repo: String
    let store: AppStore

    @Environment(\.dismiss) private var dismiss
    @State private var workflows: [Workflow] = []
    @State private var workflowID: Int?
    @State private var branch: String
    @State private var inputs = ""
    @State private var isSending = false
    @State private var error: String?

    init(repo: String, branch: String, store: AppStore) {
        self.repo = repo
        self.store = store
        _branch = State(initialValue: branch)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Run a workflow in \(repo)").font(.title3.bold())
            Picker("Workflow", selection: $workflowID) {
                Text("Choose a workflow…").tag(Int?.none)
                ForEach(workflows) { Text($0.name).tag(Int?.some($0.id)) }
            }
            TextField("Branch or tag", text: $branch).textFieldStyle(.roundedBorder)
            Text("Inputs (optional, one name=value per line)").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $inputs)
                .font(.system(.body, design: .monospaced))
                .frame(height: 80)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
            Text("Only workflows with a workflow_dispatch trigger can be started manually.")
                .font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Run Workflow") { send() }
                    .buttonStyle(.borderedProminent)
                    .disabled(workflowID == nil || branch.isEmpty || isSending || store.isDemo)
            }
        }
        .padding(20)
        .frame(width: 480)
        .task {
            guard !store.isDemo else { return }
            do {
                workflows = try await store.service.workflows(in: repo).filter { $0.state == "active" }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func send() {
        guard let workflow = workflows.first(where: { $0.id == workflowID }) else { return }
        var values: [String: String] = [:]
        for line in inputs.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else {
                error = "Write each input as name=value."
                return
            }
            values[parts[0]] = parts[1]
        }
        isSending = true
        Task {
            do {
                try await store.service.dispatch(workflow, in: repo, ref: branch, inputs: values)
                dismiss()
                try? await Task.sleep(for: .seconds(3))
                await store.refresh(everything: false)
            } catch {
                self.error = error.localizedDescription
                isSending = false
            }
        }
    }
}
