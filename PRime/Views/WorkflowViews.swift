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
            if store.selected == nil, store.path.isEmpty, let first = visible.groupedByRepo(\.repo).first?.items.first {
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
    private enum Operation { case cancelRun, rerunAll, rerunFailed, rerunJob }
    @State private var operation: Operation?
    @State private var message: String?
    @State private var failed = false
    @State private var logJob: WorkflowJob?
    @State private var showDispatch = false
    @State private var reload = 0

    init(run: WorkflowRun, store: AppStore) {
        self.store = store
        _run = State(initialValue: run)
    }

    private var canAct: Bool { operation == nil && !store.isDemo }

    var body: some View {
        VStack(spacing: 0) {
            DetailBar(store: store, url: run.html_url) {
                IconTile(letter: String(run.repo.drop { $0 != "/" }.dropFirst()), color: .forRepo(run.repo), size: 20)
                Text(run.repo).lineLimit(1)
            } actions: {
                if operation == .rerunJob {
                    ProgressView().controlSize(.small).accessibilityLabel("Requesting job re-run")
                }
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
                    LiveStatus(run: run, jobs: jobs)
                    actions
                    fields
                    Text("Jobs").font(.title3.bold())
                    ForEach(jobs) { job in
                        JobCard(job: job, startsExpanded: job.state == .failure || job.state == .running,
                                showLog: { logJob = job },
                                rerun: job.state == .failure && !run.state.isActive ? {
                                    perform("Re-run of \(job.name) requested.") { [run] in
                                        try await store.service.rerun(job: job, in: run.repo)
                                    }
                                } : nil)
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
        .sheet(item: $logJob) { shown in
            LogSheet(job: jobs.first { $0.id == shown.id } ?? shown, repo: run.repo, store: store)
        }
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
                    Button {
                        perform("Cancellation requested.", kind: .cancelRun) { [run] in try await store.service.cancel(run) }
                    } label: {
                        LoadingLabel("Cancel Run", working: "Canceling Run…",
                                     isWorking: operation == .cancelRun, systemImage: "stop.fill")
                    }
                    .buttonStyle(ActionStyle(color: .red, prominent: true))
                } else {
                    Button {
                        perform("Re-run requested.", kind: .rerunAll) { [run] in try await store.service.rerun(run, failedOnly: false) }
                    } label: {
                        LoadingLabel("Re-run All Jobs", working: "Requesting Re-run…",
                                     isWorking: operation == .rerunAll, systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(ActionStyle(prominent: true))
                    if run.state == .failure || run.state == .cancelled {
                        Button {
                            perform("Re-run of failed jobs requested.", kind: .rerunFailed) { [run] in try await store.service.rerun(run, failedOnly: true) }
                        } label: {
                            LoadingLabel("Re-run Failed Jobs", working: "Requesting Re-run…",
                                         isWorking: operation == .rerunFailed, systemImage: "arrow.counterclockwise")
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
            await store.pause(for: 5, using: [.core])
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

    private func perform(_ success: String, kind: Operation = .rerunJob, _ action: @escaping () async throws -> Void) {
        guard canAct else { return }
        operation = kind
        message = nil
        Task {
            defer { operation = nil }
            do {
                try await action()
                show(success, failed: false)
                // GitHub takes a moment to reflect the change.
                try? await Task.sleep(for: .seconds(2))
                reload += 1
            } catch {
                show(error.localizedDescription, failed: true)
            }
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
    let rerun: (() -> Void)?
    @State private var expanded: Bool

    init(job: WorkflowJob, startsExpanded: Bool, showLog: @escaping () -> Void, rerun: (() -> Void)?) {
        self.job = job
        self.showLog = showLog
        self.rerun = rerun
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
                        Elapsed(from: job.started_at, to: job.completed_at, isLive: job.state.isActive)
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                if let rerun {
                    Button("Re-run", systemImage: "arrow.counterclockwise", action: rerun).controlSize(.small)
                }
                Button("Log", systemImage: "text.alignleft", action: showLog)
                    .controlSize(.small)
                    .disabled(job.state == .queued || job.state == .skipped)
            }
            .padding(12)

            if expanded {
                ForEach(job.steps ?? []) { step in
                    Rectangle().fill(Theme.line).frame(height: 1)
                    HStack(spacing: 10) {
                        Group {
                            if step.state == .running {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: step.state.symbol)
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(step.state.color)
                            }
                        }
                        .frame(width: 16)
                        Text(step.name)
                            .font(.system(size: 13, weight: step.state == .running ? .semibold : .regular))
                            .lineLimit(1)
                        Spacer()
                        if step.state != .queued && step.state != .skipped {
                            Elapsed(from: step.started_at, to: step.completed_at, isLive: step.state.isActive)
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.leading, 44)
                    .padding(.trailing, 12)
                    .padding(.vertical, 7)
                    .background(step.state == .running ? RunState.running.color.opacity(0.08) : .clear)
                }
            }
        }
        .card(padding: 0)
        // A job that starts or fails while the page is open should open itself.
        .onChange(of: job.state) { _, state in
            if state == .running || state == .failure { withAnimation { expanded = true } }
        }
    }
}

/// A time span that counts up each second while `isLive`.
private struct Elapsed: View {
    let from: Date?
    let to: Date?
    let isLive: Bool

    var body: some View {
        if isLive, let from {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(elapsed(from: from, to: context.date) ?? "")
            }
        } else if let text = elapsed(from: from, to: to) {
            Text(text)
        }
    }
}

/// Where a run stands: a live clock and how many jobs and steps are done.
private struct LiveStatus: View {
    let run: WorkflowRun
    let jobs: [WorkflowJob]

    private var steps: [WorkflowJob.Step] { jobs.flatMap { $0.steps ?? [] } }
    private var doneSteps: Int { steps.count { !$0.state.isActive } }
    private var doneJobs: Int { jobs.count { !$0.state.isActive } }
    private var current: String? {
        jobs.first { $0.state == .running }.flatMap { job in
            job.steps?.first { $0.state == .running }.map { "\(job.name) › \($0.name)" } ?? job.name
        }
    }

    var body: some View {
        if run.state.isActive {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    PulsingDot(color: run.state.color)
                    Text(run.state == .queued ? "Waiting for a runner" : "Running").font(.headline)
                    Spacer()
                    Elapsed(from: run.run_started_at ?? run.created_at, to: nil, isLive: true)
                        .font(.system(size: 15, weight: .semibold).monospacedDigit())
                }
                if !steps.isEmpty {
                    ProgressView(value: Double(doneSteps), total: Double(steps.count))
                        .tint(run.state.color)
                }
                HStack {
                    Text(jobs.isEmpty ? "Waiting for jobs…" : "\(doneJobs) of \(jobs.count) jobs done · \(doneSteps) of \(steps.count) steps")
                    Spacer()
                    if let current { Text(current).lineLimit(1) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .card()
            .accessibilityElement(children: .combine)
        } else if !jobs.isEmpty {
            HStack(spacing: 14) {
                summary("\(jobs.count { $0.state == .success })", "passed", .success)
                summary("\(jobs.count { $0.state == .failure })", "failed", .failure)
                summary("\(jobs.count { $0.state == .cancelled || $0.state == .skipped })", "skipped", .skipped)
                Spacer()
                if let time = elapsed(from: run.run_started_at ?? run.created_at, to: run.updated_at) {
                    Label(time, systemImage: "timer").foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .card()
        }
    }

    private func summary(_ count: String, _ label: String, _ state: RunState) -> some View {
        HStack(spacing: 5) {
            Circle().fill(state.color).frame(width: 8, height: 8)
            Text("\(count) \(label)")
        }
    }
}

private struct PulsingDot: View {
    let color: Color
    @State private var dim = false

    var body: some View {
        Circle().fill(color).frame(width: 10, height: 10)
            .opacity(dim ? 0.3 : 1)
            .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: dim)
            .onAppear { dim = true }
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
                if job.state.isActive { Pill(text: "Live", color: job.state.color) }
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
        // Again when the job finishes, so the last lines are not missed.
        .task(id: job.state.isActive) {
            #if DEBUG
            if store.isDemo {
                lines = ["Run swift build", "Compiling PRime…", "##[error]Tests failed: 1 of 42", "Process completed with exit code 1."]
                return
            }
            #endif
            repeat {
                do {
                    let text = try await store.service.log(for: job, in: repo)
                    // Strip the timestamp GitHub puts in front of every line, and terminal colour codes.
                    lines = text.split(separator: "\n", omittingEmptySubsequences: false).map {
                        String($0).replacing(/^\d{4}-\d\d-\d\dT[\d:.]+Z\s/, with: "").replacing(/\u{1B}\[[0-9;]*m/, with: "")
                    }
                    error = nil
                } catch {
                    // A job that has only just begun has no log yet.
                    if lines == nil { self.error = error.localizedDescription }
                }
                guard job.state.isActive else { break }
                try? await Task.sleep(for: .seconds(3))
            } while !Task.isCancelled
        }
    }
}

