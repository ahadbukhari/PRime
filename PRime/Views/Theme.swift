import SwiftUI

enum Theme {
    static let blue = Color(hex: "0A6CE8")
    static let fieldLabel = Color(light: "4B3FD1", dark: "A79BFF")
    /// Cards and panes sit one step above the canvas in both themes.
    static let surface = Color(light: "FFFFFF", dark: "232326")
    static let canvas = Color(light: "F6F6F8", dark: "19191B")
    static let line = Color.primary.opacity(0.09)
}

extension Color {
    /// The same repository always gets the same tile colour, across launches.
    static func forRepo(_ name: String) -> Color {
        let palette = ["E4573D", "E8912D", "C9A227", "3FA45B", "1F9E9A", "2F86D6", "5B63D3", "8E57C9", "C94F93", "8A6D5A"]
        let hash = name.unicodeScalars.reduce(UInt32(2166136261)) { ($0 ^ $1.value) &* 16777619 }
        return Color(hex: palette[Int(hash % UInt32(palette.count))])
    }

    init(light: String, dark: String) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(Color(hex: isDark ? dark : light))
        })
    }
}

/// A rounded, gradient icon tile — the visual anchor of every row and header.
struct IconTile: View {
    var symbol: String?
    var letter: String?
    let color: Color
    var size: CGFloat = 40
    var badge: Badge?

    struct Badge {
        let symbol: String
        let color: Color
    }

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24)
            .fill(color.gradient)
            .frame(width: size, height: size)
            .overlay {
                Group {
                    if let symbol {
                        Image(systemName: symbol)
                    } else {
                        Text((letter ?? "?").prefix(1).uppercased())
                    }
                }
                .font(.system(size: size * 0.46, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
            }
            .overlay(alignment: .bottomTrailing) {
                if let badge {
                    Circle()
                        .fill(badge.color)
                        .frame(width: size * 0.46, height: size * 0.46)
                        .overlay(Image(systemName: badge.symbol)
                            .font(.system(size: size * 0.24, weight: .bold))
                            .foregroundStyle(.white))
                        .overlay(Circle().strokeBorder(Theme.surface, lineWidth: 1.5))
                        .offset(x: 5, y: 5)
                }
            }
    }
}

/// Row used in the list column: tile, title, subtitle, solid blue when selected.
struct TileRow<Tile: View, Trailing: View>: View {
    let title: String
    let subtitle: String
    var isSelected = false
    var author: (avatar: URL?, login: String)?
    @ViewBuilder let tile: Tile
    @ViewBuilder let trailing: Trailing
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            tile
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isSelected ? .white : .primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 5) {
                    Text(subtitle).lineLimit(1).truncationMode(.middle)
                    if let author {
                        Avatar(url: author.avatar, login: author.login, size: 14)
                        Text(author.login).lineLimit(1)
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(isSelected ? .white.opacity(0.8) : .secondary)
            }
            Spacer(minLength: 6)
            trailing
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(isSelected ? Theme.blue : hovering ? Color.primary.opacity(0.05) : .clear,
                    in: .rect(cornerRadius: 10))
        .contentShape(.rect)
        .onHover { hovering = $0 }
    }
}

/// A bordered group of labelled fields separated by hairlines.
struct FieldGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { subviews in
                ForEach(subviews) { subview in
                    subview
                    if subview.id != subviews.last?.id {
                        Rectangle().fill(Theme.line).frame(height: 1)
                    }
                }
            }
        }
        .background(Theme.surface, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line))
    }
}

struct Field<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 12)).foregroundStyle(Theme.fieldLabel)
            content.font(.system(size: 14))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
    }
}

struct EmptyState: View {
    let title: String
    let symbol: String
    var message = ""

    var body: some View {
        VStack(spacing: 12) {
            IconTile(symbol: symbol, color: .gray.opacity(0.7), size: 56)
            Text(title).font(.title3.weight(.semibold))
            if !message.isEmpty {
                Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Buttons that read clearly in both states: solid or tinted when usable, flat grey and dashed when not.
struct ActionStyle: ButtonStyle {
    var color = Theme.blue
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration, color: color, prominent: prominent)
    }

    private struct Chrome: View {
        let configuration: Configuration
        let color: Color
        let prominent: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var colorScheme

        /// Tinted buttons need a lighter label to stay legible on dark backgrounds.
        private var tintedLabel: Color {
            colorScheme == .dark ? color.mix(with: .white, by: 0.4) : color
        }

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(!isEnabled ? Color.secondary : prominent ? .white : tintedLabel)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(!isEnabled ? Color.primary.opacity(0.05) : prominent ? color : color.opacity(0.13),
                            in: .rect(cornerRadius: 8))
                .overlay {
                    if !isEnabled {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.primary.opacity(0.22), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                }
                .brightness(configuration.isPressed ? -0.08 : 0)
                .contentShape(.rect)
        }
    }
}

/// Draggable divider between the list column and the detail pane.
struct ResizeHandle: View {
    @Binding var width: Double
    let range: ClosedRange<Double>
    @State private var startWidth: Double?

    var body: some View {
        Rectangle()
            .fill(startWidth == nil ? Theme.line : Theme.blue)
            .frame(width: 1)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(.rect)
                    .pointerStyle(.columnResize)
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let start = startWidth ?? min(max(width, range.lowerBound), range.upperBound)
                                startWidth = start
                                width = min(max(start + value.translation.width, range.lowerBound), range.upperBound)
                            }
                            .onEnded { _ in startWidth = nil }
                    )
            }
            .zIndex(1)
    }
}

extension View {
    /// The system segmented control, large and rounded. `fill` stretches it across the space it has.
    @ViewBuilder
    func segmentedStyle(fill: Bool = false) -> some View {
        let styled = pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.large)
            .buttonBorderShape(.capsule)
        if fill {
            styled.buttonSizing(.flexible)
        } else {
            styled.fixedSize()
        }
    }

    /// A round glass button for the icons in list and detail headers.
    func headerButtonStyle() -> some View {
        menuStyle(.button)
            .menuIndicator(.hidden)
            .labelStyle(HeaderIconStyle())
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
    }
}

extension View {
    /// A bare icon button or menu, for use inside a shared glass capsule.
    func capsuleItemStyle() -> some View {
        menuStyle(.button)
            .menuIndicator(.hidden)
            .labelStyle(CapsuleIconStyle())
            .buttonStyle(.plain)
    }
}

private struct CapsuleIconStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.icon
            .font(.system(size: 14, weight: .semibold))
            .frame(width: 32, height: 26)
            .contentShape(.rect)
    }
}

/// Gives every header icon the same footprint, so the round buttons match in size.
private struct HeaderIconStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.icon.frame(width: 16, height: 16)
    }
}
