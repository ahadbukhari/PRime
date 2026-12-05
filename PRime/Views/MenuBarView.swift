import SwiftUI

struct MenuBarView: View {
    let store: AppStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        MenuPanel(snapshot: snapshot, actions: .init(
            refresh: { Task { await store.refresh() } },
            reveal: { item, filter in
                store.reveal(item, in: filter)
                showWindow()
            },
            openApp: showWindow,
            openSettings: {
                dismiss()
                openSettings()
                NSApp.activate()
            },
            close: { dismiss() }
        ))
        .task { await store.start() }
    }

    private var snapshot: MenuSnapshot {
        #if DEBUG
        MenuBarDebug.override(store.menuSnapshot)
        #else
        store.menuSnapshot
        #endif
    }

    private func showWindow() {
        dismiss()
        showMainWindow(openWindow)
    }
}

struct MenuPanelActions {
    var refresh: () -> Void
    var reveal: (WorkItem, PRFilter) -> Void
    var openApp: () -> Void
    var openSettings: () -> Void
    var close: () -> Void
}

struct MenuPanel: View {
    let snapshot: MenuSnapshot
    let actions: MenuPanelActions

    @State private var section = MenuSection.review
    @State private var failingOnly = false
    @State private var highlighted: String?
    @State private var copied: String?
    @State private var pointer = CGPoint.zero
    @State private var listHeight: CGFloat = 220
    @FocusState private var focused: Bool

    private var showsFailing: Bool { failingOnly && !snapshot.failing.isEmpty }

    private var groups: [RepoGroup<WorkItem>] {
        (showsFailing ? snapshot.failing : snapshot.items(in: section)).groupedByRepo(\.repo)
    }

    /// Rows in the order they appear on screen, for the keyboard cursor.
    private var rows: [WorkItem] { groups.flatMap(\.items) }

    private var highlightedItem: WorkItem? { rows.first { $0.id == highlighted } }

    private var maxListHeight: CGFloat {
        min(460, max(240, (NSScreen.main?.visibleFrame.height ?? 800) - 300))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !snapshot.isSignedIn {
                signedOut
            } else if !snapshot.hasData {
                if let limit = snapshot.rateLimit {
                    rateLimited(limit)
                } else if let error = snapshot.error, !snapshot.isLoading {
                    failure(error)
                } else {
                    loading
                }
            } else {
                switcher
                if let limit = snapshot.rateLimit {
                    rateLimitBanner(limit)
                } else if let error = snapshot.error {
                    errorBanner(error)
                }
                list
            }
            footer
        }
        .frame(width: 400)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(phases: [.down, .repeat], action: handle)
        .onAppear { focused = true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            focused = true
            copied = nil
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            if snapshot.isSignedIn {
                Avatar(url: snapshot.viewer?.avatarURL, login: snapshot.viewer?.login ?? "?", size: 32)
            } else {
                Image(.appMark)
                    .resizable()
                    .frame(width: 32, height: 32)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(snapshot.isSignedIn ? snapshot.viewer?.name ?? snapshot.viewer?.login ?? "Connecting…" : "PRime")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text(status(at: context.date))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if snapshot.isSignedIn {
                Button(action: actions.refresh) {
                    Group {
                        if snapshot.isLoading {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .semibold))
                        }
                    }
                    .frame(width: 28, height: 28)
                    .background(Color.primary.opacity(0.07), in: .rect(cornerRadius: 8))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(snapshot.isLoading)
                .keyboardShortcut("r", modifiers: .command)
                .help("Refresh (⌘R)")
                .accessibilityLabel("Refresh")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func status(at now: Date) -> String {
        guard snapshot.isSignedIn else { return "Not connected" }
        var parts: [String] = []
        if let login = snapshot.viewer?.login { parts.append("@\(login)") }
        if snapshot.isDemo { parts.append("demo") }
        if let updated = snapshot.lastUpdated {
            parts.append(now.timeIntervalSince(updated) < 60
                         ? "updated just now"
                         : "updated \(updated.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))")
        } else if snapshot.isLoading {
            parts.append("updating…")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Summary and switch

    private var switcher: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(MenuSection.allCases) { candidate in
                    MenuSectionCard(section: candidate, count: snapshot.count(in: candidate),
                                    isSelected: !showsFailing && section == candidate) {
                        show(candidate)
                    }
                    .help("\(candidate.title) (⌘\(number(of: candidate)))")
                }
            }
            if !snapshot.failing.isEmpty {
                FailingChecksBar(count: snapshot.failing.count, isActive: showsFailing) { toggleFailing() }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private func number(of section: MenuSection) -> Int {
        (MenuSection.allCases.firstIndex(of: section) ?? 0) + 1
    }

    private func show(_ target: MenuSection) {
        section = target
        failingOnly = false
        highlighted = nil
    }

    private func toggleFailing() {
        guard !snapshot.failing.isEmpty else { return }
        failingOnly = !showsFailing
        highlighted = nil
    }

    // MARK: - List

    @ViewBuilder
    private var list: some View {
        if rows.isEmpty {
            placeholder(symbol: "checkmark", color: .green, title: section.emptyTitle, message: section.emptyMessage)
        } else {
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(groups) { group in
                            VStack(spacing: 5) {
                                MenuRepoHeader(repo: group.repo, count: group.items.count)
                                card(group.items)
                            }
                        }
                        let loaded = snapshot.items(in: section).count
                        if !showsFailing && snapshot.count(in: section) > loaded {
                            Text("\(loaded) of \(snapshot.count(in: section)) shown. Load more in PRime.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(listHeight, maxListHeight))
                .onChange(of: highlighted) { _, id in
                    if let id { scroller.scrollTo(id) }
                }
            }
            // A new list starts at the top.
            .id(showsFailing ? "failing" : section.title)
        }
    }

    private func card(_ items: [WorkItem]) -> some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                MenuPullRequestRow(item: item, isHighlighted: highlighted == item.id, didCopy: copied == item.id,
                                   open: { reveal(item) },
                                   openInBrowser: { openInBrowser(item) },
                                   copyLink: { copyLink(item) })
                    .id(item.id)
                    .onContinuousHover(coordinateSpace: .global) { phase in
                        hover(item, phase)
                    }
                if item.id != items.last?.id {
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
            }
        }
        .background(Theme.surface.opacity(0.7))
        .clipShape(.rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line))
    }

    private func hover(_ item: WorkItem, _ phase: HoverPhase) {
        switch phase {
        case .active:
            // Rows scrolling under a resting pointer must not steal the keyboard cursor.
            let location = NSEvent.mouseLocation
            guard location != pointer else { return }
            pointer = location
            highlighted = item.id
        case .ended:
            if highlighted == item.id, NSEvent.mouseLocation != pointer { highlighted = nil }
        }
    }

    // MARK: - States

    private var signedOut: some View {
        placeholder(symbol: "key.fill", color: Theme.blue, title: "Connect your GitHub account",
                    message: "Add a token in PRime to see your pull requests here.",
                    button: ("Open PRime", actions.openApp))
    }

    private var loading: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Loading pull requests…").font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 220)
    }

    private func failure(_ error: String) -> some View {
        placeholder(symbol: "wifi.exclamationmark", color: .orange, title: "Couldn’t load pull requests",
                    message: error, button: ("Try Again", actions.refresh))
    }

    private func rateLimited(_ limit: RateLimit) -> some View {
        placeholder(symbol: "hourglass", color: .orange, title: "GitHub rate limit reached",
                    message: "\(limit.reason) PRime will try again \(RateLimit.when(limit.until)).")
    }

    /// No Retry button: asking before GitHub's time only fails.
    private func rateLimitBanner(_ limit: RateLimit) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "hourglass").foregroundStyle(.orange)
            Text("Rate limit reached. Next try \(RateLimit.when(limit.until)).")
                .lineLimit(2)
                .help(limit.reason)
            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.13), in: .rect(cornerRadius: 10))
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private func errorBanner(_ error: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(error).lineLimit(2).help(error)
            Spacer(minLength: 6)
            Button("Retry", action: actions.refresh)
                .buttonStyle(.link)
                .disabled(snapshot.isLoading)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.13), in: .rect(cornerRadius: 10))
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private func placeholder(symbol: String, color: Color, title: String, message: String,
                             button: (title: String, action: () -> Void)? = nil) -> some View {
        VStack(spacing: 10) {
            IconTile(symbol: symbol, color: color, size: 48)
            Text(title).font(.system(size: 14, weight: .semibold))
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
            if let button {
                Button(button.title, action: button.action)
                    .buttonStyle(ActionStyle(prominent: true))
                    .padding(.top, 4)
            }
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity)
        .frame(minHeight: 220)
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(spacing: 4) {
                MenuFooterButton(title: "Open PRime", symbol: "macwindow", action: actions.openApp)
                    .keyboardShortcut("o", modifiers: .command)
                    .help("Open PRime (⌘O)")
                Spacer()
                MenuFooterButton(title: "Settings", symbol: "gearshape", action: actions.openSettings)
                    .keyboardShortcut(",", modifiers: .command)
                    .help("Settings (⌘,)")
                MenuFooterButton(title: "Quit", symbol: "power") { NSApp.terminate(nil) }
                    .keyboardShortcut("q", modifiers: .command)
                    .help("Quit PRime (⌘Q)")
            }
            .padding(8)
        }
    }

    // MARK: - Actions

    private func reveal(_ item: WorkItem) {
        let source = showsFailing
            ? MenuSection.allCases.first { candidate in snapshot.items(in: candidate).contains { $0.id == item.id } }
            : section
        actions.reveal(item, (source ?? section).filter)
    }

    private func openInBrowser(_ item: WorkItem) {
        guard let url = item.webURL else { return }
        NSWorkspace.shared.open(url)
        actions.close()
    }

    private func copyLink(_ item: WorkItem) {
        guard let url = item.webURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        copied = item.id
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copied == item.id { copied = nil }
        }
    }

    // MARK: - Keyboard

    /// ↑↓ move, ↩ opens in PRime, ⌘↩ in the browser, ⌘C copies, ←→ and ⌘1–4 switch lists, esc closes.
    private func handle(_ press: KeyPress) -> KeyPress.Result {
        let command = press.modifiers.contains(.command)
        switch press.key {
        case .upArrow: move(-1)
        case .downArrow: move(1)
        case .leftArrow: step(-1)
        case .rightArrow: step(1)
        case .escape: actions.close()
        case .return:
            guard let item = highlightedItem else { return .ignored }
            if command { openInBrowser(item) } else { reveal(item) }
        default:
            guard command else { return .ignored }
            switch press.characters {
            case "1": show(.review)
            case "2": show(.mine)
            case "3": show(.assigned)
            case "4": toggleFailing()
            case "c":
                guard let item = highlightedItem else { return .ignored }
                copyLink(item)
            default: return .ignored
            }
        }
        return .handled
    }

    private func move(_ offset: Int) {
        guard !rows.isEmpty else { return }
        pointer = NSEvent.mouseLocation
        let current = rows.firstIndex { $0.id == highlighted }
        let next = current.map { min(max($0 + offset, 0), rows.count - 1) } ?? (offset > 0 ? 0 : rows.count - 1)
        highlighted = rows[next].id
    }

    private func step(_ offset: Int) {
        let all = MenuSection.allCases
        let current = all.firstIndex(of: section) ?? 0
        show(all[(current + offset + all.count) % all.count])
    }
}

private struct MenuFooterButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background(Color.primary.opacity(hovering ? 0.08 : 0), in: .rect(cornerRadius: 7))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
