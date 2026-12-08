import SwiftUI

/// The Actions tab of a repository: its workflows, each with a button that starts it, and its recent runs.
struct RepoActionsSection: View {
    let repo: Repo
    let runs: [WorkflowRun]
    let error: String?
    let store: AppStore
    var isLoadingRuns = false

    private enum Startable { case checking, yes, no }

    @State private var workflows: [Workflow] = []
    @State private var startable: [Int: Startable] = [:]
    @State private var loadError: String?
    @State private var isLoading = true
    @State private var starting: Workflow?
    @State private var onlyWorkflow: Int?
    @State private var onlyFailed = false

    private var canAct: Bool { !store.isDemo && !repo.isArchived }

    private var shownRuns: [WorkflowRun] {
        runs.filter { run in
            (onlyWorkflow == nil || run.workflow_id == onlyWorkflow || workflow(of: run)?.id == onlyWorkflow)
                && (!onlyFailed || run.state == .failure)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let message = error ?? loadError {
                Text(message).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Text("Workflows").font(.title3.bold())
                Spacer()
                Button("Run Workflow…", systemImage: "play.fill") { starting = Workflow(id: 0, name: "", path: "", state: "") }
                    .buttonStyle(ActionStyle(color: Color(hex: "1F8F45")))
                    .disabled(!canAct)
            }
            workflowList
            HStack {
                Text("Runs").font(.title3.bold())
                Spacer()
                Toggle("Failed only", isOn: $onlyFailed).toggleStyle(.checkbox)
                if workflows.count > 1 {
                    Picker("Workflow", selection: $onlyWorkflow) {
                        Text("All workflows").tag(Int?.none)
                        ForEach(workflows) { Text($0.name).tag(Int?.some($0.id)) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            VStack(spacing: 2) {
                if isLoadingRuns {
                    ProgressView().frame(maxWidth: .infinity).padding(10)
                } else if shownRuns.isEmpty {
                    Text(runs.isEmpty ? "No workflow runs" : "No runs match")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                ForEach(shownRuns) { run in
                    Button { store.open(.run(run)) } label: { RunRow(run: run) }
                        .buttonStyle(.plain)
                }
            }
            .card(padding: 6)
        }
        .sheet(item: $starting) { chosen in
            DispatchSheet(repo: repo.fullName, branch: repo.defaultBranch ?? "main",
                          workflow: chosen.id == 0 ? nil : chosen, store: store)
        }
        .task(id: store.lastUpdated) { await load() }
    }

    @ViewBuilder
    private var workflowList: some View {
        VStack(spacing: 0) {
            if workflows.isEmpty {
                Group {
                    if isLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("No workflows").foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            ForEach(workflows) { workflow in
                if workflow.id != workflows.first?.id { Rectangle().fill(Theme.line).frame(height: 1) }
                row(workflow)
            }
        }
        .card(padding: 0)
    }

    private func row(_ workflow: Workflow) -> some View {
        let latest = runs.first { $0.workflow_id == workflow.id } ?? runs.first { $0.name == workflow.name }
        return HStack(spacing: 10) {
            Button {
                if let latest { store.open(.run(latest)) }
            } label: {
                HStack(spacing: 10) {
                    IconTile(symbol: latest?.state.symbol ?? "play.fill", color: latest?.state.color ?? .gray, size: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(workflow.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        Group {
                            if let latest {
                                Text("#\(latest.run_number) · \(latest.head_branch ?? "—") · \(latest.created_at.formatted(.relative(presentation: .named)))")
                            } else {
                                Text(workflow.path)
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if let latest { Pill(text: latest.state.label, color: latest.state.color) }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(latest == nil)
            switch startable[workflow.id] ?? .checking {
            case .checking:
                ProgressView().controlSize(.small).frame(width: 64)
            case .yes:
                Button("Run", systemImage: "play.fill") { starting = workflow }
                    .controlSize(.small)
                    .disabled(!canAct)
                    .help("Start \(workflow.name) now")
            case .no:
                Text("Automatic").font(.caption).foregroundStyle(.secondary).frame(width: 64)
                    .help("This workflow has no workflow_dispatch trigger, so only events start it.")
            }
        }
        .padding(12)
    }

    private func workflow(of run: WorkflowRun) -> Workflow? { workflows.first { $0.name == run.name } }

    private func load() async {
        #if DEBUG
        if store.isDemo {
            workflows = DemoData.workflows
            for workflow in workflows { startable[workflow.id] = DemoData.dispatchInputs(for: workflow) == nil ? .no : .yes }
            isLoading = false
            return
        }
        #endif
        do {
            workflows = try await store.service.workflows(in: repo.fullName).filter { $0.state == "active" }
            loadError = nil
        } catch {
            if !Task.isCancelled { loadError = error.localizedDescription }
            isLoading = false
            return
        }
        isLoading = false
        let ref = repo.defaultBranch ?? "main"
        await withTaskGroup(of: (Int, Startable).self) { group in
            for workflow in workflows where startable[workflow.id] != .yes && startable[workflow.id] != .no {
                group.addTask { [service = store.service] in
                    let text = try? await service.source(of: workflow, in: repo.fullName, ref: ref)
                    // A file that can't be read is offered anyway: GitHub will say if it can't be started.
                    return (workflow.id, text.map { DispatchSpec.inputs(in: $0) == nil ? .no : .yes } ?? .yes)
                }
            }
            for await (id, result) in group { startable[id] = result }
        }
    }
}
