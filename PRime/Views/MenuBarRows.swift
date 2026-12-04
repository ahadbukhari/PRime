import SwiftUI

/// One of the three switch cards: icon tile, count and name. Solid blue when selected.
struct MenuSectionCard: View {
    let section: MenuSection
    let count: Int
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    private var color: Color {
        switch section {
        case .review: Color(hex: "E8912D")
        case .mine: Color(hex: "3FA45B")
        case .assigned: Color(hex: "8E57C9")
        }
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 0) {
                    IconTile(symbol: section.filter.icon, color: color, size: 28)
                    Spacer(minLength: 4)
                    Text("\(count)")
                        .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                }
                Text(section.title)
                    .font(.system(size: 12, weight: .medium))
                    .opacity(isSelected ? 0.9 : 0.65)
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? .white : .primary)
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(isSelected ? Theme.blue : Theme.surface.opacity(hovering ? 1 : 0.7),
                        in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(isSelected ? .clear : Theme.line))
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("\(section.title), \(count)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Appears only when something is broken; toggles a list of just those pull requests.
struct FailingChecksBar: View {
    let count: Int
    let isActive: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                Image(systemName: "xmark.octagon.fill")
                    .foregroundStyle(isActive ? .white : .red)
                Text(count == 1 ? "1 pull request has failing checks" : "\(count) pull requests have failing checks")
                    .fontWeight(.medium)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(isActive ? "Show all" : "Show")
                    .fontWeight(.semibold)
                    .opacity(0.8)
            }
            .font(.system(size: 12))
            .foregroundStyle(isActive ? .white : .primary)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(isActive ? Color.red.mix(with: .black, by: 0.12) : .red.opacity(0.13),
                        in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.red.opacity(0.35)))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Show failing checks (⌘4)")
    }
}

struct MenuRepoHeader: View {
    let repo: String
    let count: Int

    private var owner: String { String(repo.prefix { $0 != "/" }) }
    private var name: String { String(repo.drop { $0 != "/" }.dropFirst()) }

    var body: some View {
        HStack(spacing: 7) {
            IconTile(letter: name, color: .forRepo(repo), size: 18)
            Text("\(Text(owner + "/").foregroundStyle(.secondary))\(Text(name).fontWeight(.semibold))")
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            Text("\(count)")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A pull request. The highlighted row (under the pointer or the keyboard cursor) turns blue and offers quick actions.
struct MenuPullRequestRow: View {
    let item: WorkItem
    let isHighlighted: Bool
    let didCopy: Bool
    let open: () -> Void
    let openInBrowser: () -> Void
    let copyLink: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 11) {
                ItemTile(item: item, size: 32)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isHighlighted ? .white : .primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 5) {
                        Text(verbatim: "\(item.repo.drop { $0 != "/" }.dropFirst()) #\(item.number)")
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("·")
                        Avatar(url: item.authorAvatar, login: item.author, size: 14)
                            // The placeholder circle is tinted, which would vanish on the blue highlight.
                            .tint(isHighlighted ? .white : Theme.blue)
                        // A long repository name gives way before the author does.
                        Text(item.author).lineLimit(1).layoutPriority(1)
                        Spacer(minLength: 4)
                        Text(item.updatedAt, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                            .monospacedDigit()
                            .fixedSize()
                            .help("Last updated")
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(isHighlighted ? .white.opacity(0.85) : .secondary)
                    // The quick actions share this line, so the chips shrink to icons rather than run under them.
                    ViewThatFits(in: .horizontal) {
                        statusChips(compact: false)
                        statusChips(compact: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 20)
                    .padding(.trailing, isHighlighted ? 60 : 0)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .background(isHighlighted ? Theme.blue : .clear)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottomTrailing) {
            if isHighlighted {
                HStack(spacing: 4) {
                    quickAction(didCopy ? "checkmark" : "link", didCopy ? "Copied" : "Copy link (⌘C)", copyLink)
                    quickAction("safari", "Open in browser (⌘↩)", openInBrowser)
                }
                .padding(.trailing, 9)
                .padding(.bottom, 8)
            }
        }
        .accessibilityAction(named: "Open in Browser", openInBrowser)
        .accessibilityAction(named: "Copy Link", copyLink)
        .contextMenu {
            Button("Open in PRime", action: open)
            Button("Open in Browser", action: openInBrowser)
            Button("Copy Link", action: copyLink)
        }
    }

    private func statusChips(compact: Bool) -> some View {
        HStack(spacing: 5) {
            if item.isDraftPR { chip("Draft", "pencil", .gray) }
            switch item.ciStatus {
            case .success: chip("Passed", "checkmark.circle.fill", .green, help: "Checks passed")
            case .failure: chip("Failing", "xmark.circle.fill", .red, help: "Checks failed")
            case .pending: chip("Running", "clock.fill", .orange, help: "Checks running")
            case .none: EmptyView()
            }
            switch item.reviewStatus {
            case .approved: chip("Approved", "checkmark.seal.fill", .green, iconOnly: compact)
            case .changesRequested: chip("Changes requested", "exclamationmark.triangle.fill", .orange, iconOnly: compact)
            case .reviewRequired: chip("Review required", "eye.fill", .blue, iconOnly: compact)
            case .none: EmptyView()
            }
        }
    }

    @ViewBuilder
    private func chip(_ text: String, _ symbol: String, _ color: Color, help: String? = nil,
                      iconOnly: Bool = false) -> some View {
        MenuChip(text: text, symbol: symbol, color: color, isInverted: isHighlighted, iconOnly: iconOnly)
            .help(help ?? text)
    }

    private func quickAction(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.blue)
                .frame(width: 26, height: 22)
                .background(.white, in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Status pill with coloured icon and plain text, so it stays legible on cards and on the blue highlight.
private struct MenuChip: View {
    let text: String
    let symbol: String
    let color: Color
    let isInverted: Bool
    let iconOnly: Bool

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).foregroundStyle(isInverted ? .white : color)
            if !iconOnly { Text(text).foregroundStyle(isInverted ? .white : .primary) }
        }
        .font(.system(size: 10.5, weight: .medium))
        .padding(.horizontal, 6)
        .frame(height: 18)
        .background(isInverted ? .white.opacity(0.18) : color.opacity(0.14), in: .capsule)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}
