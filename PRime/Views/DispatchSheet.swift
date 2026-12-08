import SwiftUI

/// Starts a workflow by hand: asks for what the workflow asks for, then follows the run it creates.
struct DispatchSheet: View {
    let repo: String
    let store: AppStore

    @Environment(\.dismiss) private var dismiss
    @State private var workflows: [Workflow]
    @State private var workflowID: Int?
    @State private var branch: String
    @State private var inputs: [DispatchInput] = []
    @State private var values: [String: String] = [:]
    @State private var canStart = true
    @State private var isReadingInputs = false
    @State private var isSending = false
    @State private var progress: String?
    @State private var error: String?

    /// `workflow` skips the choice; without it the sheet lists the repository's workflows.
    init(repo: String, branch: String, workflow: Workflow? = nil, store: AppStore) {
        self.repo = repo
        self.store = store
        _workflows = State(initialValue: workflow.map { [$0] } ?? [])
        _workflowID = State(initialValue: workflow?.id)
        _branch = State(initialValue: branch)
    }

    private var workflow: Workflow? { workflows.first { $0.id == workflowID } }

    private var missing: Bool {
        inputs.contains { $0.isRequired && (values[$0.name] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                IconTile(symbol: "play.fill", color: Color(hex: "1F8F45"), size: 32)
                VStack(alignment: .leading, spacing: 0) {
                    Text(workflow?.name ?? "Run a workflow").font(.title3.bold())
                    Text(repo).font(.caption).foregroundStyle(.secondary)
                }
            }
            if workflows.count != 1 {
                Picker("Workflow", selection: $workflowID) {
                    Text("Choose a workflow…").tag(Int?.none)
                    ForEach(workflows) { Text($0.name).tag(Int?.some($0.id)) }
                }
            }
            TextField("Branch or tag", text: $branch).textFieldStyle(.roundedBorder)
            if isReadingInputs {
                ProgressView("Reading the workflow…").controlSize(.small)
            } else if !canStart {
                Label("This workflow has no workflow_dispatch trigger, so it can't be started by hand.",
                      systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            } else if workflow != nil {
                form
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                if let progress {
                    Text(progress).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(action: send) {
                    LoadingLabel("Run Workflow", working: "Starting Workflow…", isWorking: isSending, systemImage: "play.fill")
                }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(workflow == nil || !canStart || isReadingInputs || branch.isEmpty || missing
                              || isSending || store.isDemo)
            }
            if store.isDemo {
                Text("Actions are turned off while showing demo data.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(width: 500)
        .task {
            guard workflows.count != 1 else { return }
            #if DEBUG
            if store.isDemo { workflows = DemoData.workflows; return }
            #endif
            do {
                workflows = try await store.service.workflows(in: repo).filter { $0.state == "active" }
            } catch {
                self.error = error.localizedDescription
            }
        }
        .task(id: workflowID) { await readInputs() }
    }

    @ViewBuilder
    private var form: some View {
        if inputs.isEmpty {
            Text("This workflow takes no inputs.").font(.callout).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(inputs) { input in
                    VStack(alignment: .leading, spacing: 3) {
                        field(for: input)
                        if !input.description.isEmpty {
                            Text(input.description).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func field(for input: DispatchInput) -> some View {
        let label = input.isRequired ? "\(input.name) *" : input.name
        let binding = Binding(get: { values[input.name] ?? "" }, set: { values[input.name] = $0 })
        switch input.type {
        case "boolean":
            Toggle(label, isOn: Binding(get: { binding.wrappedValue == "true" },
                                        set: { binding.wrappedValue = $0 ? "true" : "false" }))
        case "choice":
            Picker(label, selection: binding) { ForEach(input.options, id: \.self) { Text($0).tag($0) } }
        default:
            LabeledContent(label) { TextField("", text: binding).textFieldStyle(.roundedBorder) }
        }
    }

    private func readInputs() async {
        inputs = []
        values = [:]
        error = nil
        canStart = true
        guard let workflow else { return }
        isReadingInputs = true
        defer { isReadingInputs = false }
        var found: [DispatchInput]?
        #if DEBUG
        if store.isDemo {
            found = DemoData.dispatchInputs(for: workflow)
        } else { found = await read(workflow) }
        #else
        found = await read(workflow)
        #endif
        guard !Task.isCancelled else { return }
        canStart = found != nil
        inputs = found ?? []
        values = Dictionary(uniqueKeysWithValues: inputs.map { ($0.name, $0.defaultValue) })
    }

    /// Reads the file; when it can't be read, offers a bare start rather than blocking the user.
    private func read(_ workflow: Workflow) async -> [DispatchInput]? {
        do {
            return DispatchSpec.inputs(in: try await store.service.source(of: workflow, in: repo, ref: branch))
        } catch {
            if !Task.isCancelled { self.error = "Couldn't read the workflow's inputs. \(error.localizedDescription)" }
            return []
        }
    }

    private func send() {
        guard !isSending, let workflow else { return }
        let sent = values.filter { !$0.value.isEmpty }
        let start = Date.now
        isSending = true
        error = nil
        progress = "Starting…"
        Task {
            do {
                try await store.service.dispatch(workflow, in: repo, ref: branch, inputs: sent)
            } catch {
                self.error = error.localizedDescription
                progress = nil
                isSending = false
                return
            }
            progress = "Waiting for GitHub to create the run…"
            let run = await store.service.startedRun(of: workflow, in: repo, since: start)
            dismiss()
            if let run {
                store.open(.run(run))
            }
            await store.refresh(everything: false)
        }
    }
}
