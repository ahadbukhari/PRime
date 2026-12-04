import SwiftUI

/// GitHub-style split button: the main part merges with the chosen method, the arrow picks the method.
struct MergeButton: View {
    let methods: [MergeMethod]
    let commits: Int?
    @Binding var preferred: MergeMethod
    let canMerge: Bool
    let merge: (MergeMethod) -> Void

    @State private var showMethods = false

    private static let green = Color(hex: "1F8F45")

    /// The remembered choice, unless this repository doesn't allow it.
    private var method: MergeMethod {
        methods.contains(preferred) ? preferred : methods.first ?? preferred
    }

    var body: some View {
        HStack(spacing: 1) {
            Button(method.buttonTitle, systemImage: "arrow.triangle.merge") { merge(method) }
                .buttonStyle(ActionStyle(color: Self.green, prominent: true))
                .disabled(!canMerge)

            Button("Choose merge method", systemImage: "chevron.down") { showMethods.toggle() }
                .labelStyle(.iconOnly)
                .buttonStyle(ActionStyle(color: Self.green, prominent: canMerge))
                .disabled(methods.isEmpty)
                .popover(isPresented: $showMethods, arrowEdge: .bottom) { methodList }
                .help("Choose merge method")
        }
        .fixedSize()
    }

    private var methodList: some View {
        VStack(spacing: 0) {
            ForEach(methods) { option in
                MethodRow(method: option, commits: commits, isSelected: option == method) {
                    preferred = option
                    showMethods = false
                }
                if option != methods.last { Divider().padding(.leading, 40).padding(.trailing, 12) }
            }
        }
        .padding(6)
        .frame(width: 340)
    }
}

private struct MethodRow: View {
    let method: MergeMethod
    let commits: Int?
    let isSelected: Bool
    let select: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .semibold))
                    .opacity(isSelected ? 1 : 0)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 4) {
                    Text(method.label).font(.system(size: 14, weight: .semibold))
                    Text(method.explanation(commits: commits))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(hovering ? Color.primary.opacity(0.08) : isSelected ? Color.primary.opacity(0.04) : .clear,
                        in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
