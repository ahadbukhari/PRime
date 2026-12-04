import SwiftUI

/// The status item: pull request symbol, review requests waiting, and a crossed circle when checks are failing.
struct MenuBarLabel: View {
    let store: AppStore

    var body: some View {
        let snapshot = store.menuSnapshot
        Image(nsImage: Self.image(reviews: snapshot.reviewCount, failing: snapshot.failing.count))
            .accessibilityLabel(Self.describe(reviews: snapshot.reviewCount, failing: snapshot.failing.count))
            // The status item exists even when no window was restored, so start syncing from here too.
            .task {
                await store.start()
                #if DEBUG
                MenuBarDebug.run(store: store)
                #endif
            }
    }

    static func describe(reviews: Int, failing: Int) -> String {
        var text = "PRime"
        if reviews > 0 { text += ", \(reviews) to review" }
        if failing > 0 { text += ", \(failing) with failing checks" }
        return text
    }

    /// A status item shows only one image and one title, so both counts are drawn into a single template
    /// image. macOS then tints it correctly for light, dark and highlighted menu bars.
    static func image(reviews: Int, failing: Int) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        var pieces: [(image: NSImage?, text: NSAttributedString?, gap: CGFloat)] = []

        func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight, gap: CGFloat) {
            let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: size, weight: weight))
            pieces.append((image, nil, gap))
        }
        func number(_ value: Int) {
            let text = NSAttributedString(string: "\(value)",
                                          attributes: [.font: font, .foregroundColor: NSColor.black])
            pieces.append((nil, text, 3))
        }

        symbol("arrow.triangle.pull", size: 13.5, weight: .semibold, gap: 0)
        if reviews > 0 { number(reviews) }
        if failing > 0 {
            symbol("xmark.circle.fill", size: 12.5, weight: .semibold, gap: 7)
            number(failing)
        }

        func size(of piece: (image: NSImage?, text: NSAttributedString?, gap: CGFloat)) -> CGSize {
            piece.image?.size ?? piece.text?.size() ?? .zero
        }
        let width = pieces.reduce(0) { $0 + $1.gap + size(of: $1).width }
        let height: CGFloat = 18
        let result = NSImage(size: NSSize(width: ceil(width), height: height), flipped: false) { _ in
            var x: CGFloat = 0
            for piece in pieces {
                let extent = size(of: piece)
                x += piece.gap
                let frame = NSRect(x: x, y: (height - extent.height) / 2, width: extent.width, height: extent.height)
                piece.image?.draw(in: frame)
                piece.text?.draw(in: frame)
                x += extent.width
            }
            return true
        }
        result.isTemplate = true
        result.accessibilityDescription = describe(reviews: reviews, failing: failing)
        return result
    }
}
