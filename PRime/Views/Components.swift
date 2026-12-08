import SwiftUI

extension Color {
    /// Accepts "d73a4a" or "#d73a4a".
    init(hex: String) {
        let value = UInt64(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x888888
        self.init(red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }

    /// Colour names used by GitHub Projects status options.
    init(projectColor: String) {
        self = switch projectColor {
        case "BLUE": .blue
        case "GREEN": .green
        case "YELLOW": .yellow
        case "ORANGE": .orange
        case "RED": .red
        case "PINK": .pink
        case "PURPLE": .purple
        default: .gray
        }
    }
}

extension View {
    func card(padding: CGFloat = 14) -> some View {
        self.padding(padding)
            .background(Theme.surface, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line))
    }
}

struct Avatar: View {
    let url: URL?
    let login: String
    var size: CGFloat = 20

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Circle()
                .fill(.tint.opacity(0.2))
                .overlay(Text(login.prefix(1).uppercased()).font(.system(size: size * 0.5, weight: .semibold)))
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
    }
}

struct Pill: View {
    let text: String
    var icon: String?
    let color: Color

    var body: some View {
        HStack(spacing: 3) {
            if let icon { Image(systemName: icon) }
            Text(text)
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(color)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(color.opacity(0.14), in: .capsule)
        .fixedSize()
    }
}

struct LabelChips: View {
    let labels: [IssueLabel]
    /// Nil shows them all.
    var limit: Int? = 3

    var body: some View {
        ForEach(labels.prefix(limit ?? labels.count)) { label in
            HStack(spacing: 4) {
                Circle().fill(Color(hex: label.color)).frame(width: 7, height: 7)
                Text(label.name)
            }
            .font(.caption2)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color(hex: label.color).opacity(0.14), in: .capsule)
            .lineLimit(1)
        }
    }
}

extension WorkItem {
    var symbol: String {
        switch kind {
        case .pullRequest: state == .merged ? "arrow.triangle.merge" : "arrow.triangle.pull"
        case .issue: state == .closed ? "checkmark.circle" : "smallcircle.filled.circle"
        case .draft: "square.and.pencil"
        }
    }

    var tint: Color {
        if kind == .draft || isDraftPR { return .gray }
        return switch state {
        case .open: .green
        case .merged: .purple
        case .closed: kind == .issue ? .purple : .red
        }
    }

    var reference: String {
        kind == .draft ? "Draft" : "\(repo) #\(number)"
    }
}

struct CIIndicator: View {
    let status: CIStatus

    var body: some View {
        switch status {
        case .success: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("Checks passed")
        case .failure: Image(systemName: "xmark.circle.fill").foregroundStyle(.red).help("Checks failed")
        case .pending: Image(systemName: "clock.fill").foregroundStyle(.orange).help("Checks running")
        case .none: EmptyView()
        }
    }
}

struct ReviewBadge: View {
    let status: ReviewStatus

    var body: some View {
        switch status {
        case .approved: Pill(text: "Approved", icon: "checkmark.seal.fill", color: .green)
        case .changesRequested: Pill(text: "Changes requested", icon: "exclamationmark.triangle.fill", color: .orange)
        case .reviewRequired: Pill(text: "Review required", icon: "eye.fill", color: .blue)
        case .none: EmptyView()
        }
    }
}


/// Says that something isn't shown, with a way to load it and, where that helps, to see it on GitHub.
/// Keeps the action identifiable while its request is in flight.
struct LoadingLabel: View {
    let title: String
    let workingTitle: String
    let isWorking: Bool
    var systemImage: String? = nil

    init(_ title: String, working: String, isWorking: Bool, systemImage: String? = nil) {
        self.title = title
        self.workingTitle = working
        self.isWorking = isWorking
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(spacing: 6) {
            if isWorking {
                ProgressView().controlSize(.mini).accessibilityHidden(true)
            } else if let systemImage {
                Image(systemName: systemImage)
            }
            Text(isWorking ? workingTitle : title)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isWorking ? workingTitle : title)
    }
}

struct MoreNotice: View {
    let message: String
    var action: String?
    var isLoading = false
    var load: () -> Void = {}
    var url: URL?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
            Text(message).fixedSize(horizontal: false, vertical: true)
            if let action {
                Button(action: load) {
                    LoadingLabel(action, working: "Loading…", isWorking: isLoading)
                }
                .buttonStyle(.link)
                .disabled(isLoading)
            }
            if let url { Link("Open on GitHub", destination: url) }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}
