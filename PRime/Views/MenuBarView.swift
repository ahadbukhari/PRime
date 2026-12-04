import SwiftUI

struct MenuBarView: View {
    let store: AppStore
    @Environment(\.openWindow) private var openWindow

    private var items: [WorkItem] {
        let review = store.pullRequests[.reviewRequested] ?? []
        let others = (store.pullRequests[.involved] ?? []).filter { pr in !review.contains { $0.id == pr.id } }
        return Array((review + others).prefix(8))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Pull Requests").font(.headline)
                Spacer()
                Button("Open PRime") { showWindow() }.buttonStyle(.link)
            }
            Divider()

            if items.isEmpty {
                Text(store.isSignedIn ? "No open pull requests" : "Open PRime to connect your account")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ForEach(items.groupedByRepo(\.repo)) { group in
                    Text(group.repo)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                    ForEach(group.items) { item in
                        Button {
                            store.path = [.item(item)]
                            showWindow()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: item.symbol).foregroundStyle(item.tint)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.title).lineLimit(1)
                                    Text("#\(item.number) · \(item.author)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                CIIndicator(status: item.ciStatus)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()
            HStack {
                if let updated = store.lastUpdated {
                    Text("Updated \(updated, format: .dateTime.hour().minute())")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Refresh") { Task { await store.refresh() } }
                    .disabled(store.isLoading || !store.isSignedIn)
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(12)
        .frame(width: 360)
    }

    private func showWindow() {
        openWindow(id: "main")
        NSApp.activate()
    }
}
