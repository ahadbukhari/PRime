import SwiftUI

/// A small block-level Markdown renderer, enough for GitHub descriptions, comments and READMEs
/// without pulling in a web view or a third-party package.
struct MarkdownView: View {
    private let blocks: [Block]

    init(text: String) {
        blocks = Block.parse(text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            // Content is written by other people: never launch arbitrary URL schemes.
            ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
        })
    }

    @ViewBuilder
    private func view(for block: Block) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(inline(text))
                .font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                .padding(.top, 4)
        case .paragraph(let text):
            Text(inline(text))
        case .bullet(let marker, let indent, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).foregroundStyle(.secondary)
                Text(inline(text))
            }
            .padding(.leading, CGFloat(indent) * 8)
        case .quote(let text):
            Text(inline(text))
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Capsule().fill(.separator).frame(width: 3) }
        case .code(let text):
            ScrollView(.horizontal) {
                Text(text).font(.system(.callout, design: .monospaced)).padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
        case .rule:
            Divider()
        }
    }

    private func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    nonisolated enum Block {
        case heading(Int, String)
        case paragraph(String)
        case bullet(String, Int, String)
        case quote(String)
        case code(String)
        case rule

        static func parse(_ source: String) -> [Block] {
            let cleaned = source
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacing(/(?s)<!--.*?-->/, with: "")
            var blocks: [Block] = []
            var paragraph: [String] = []
            var code: [String]?

            func flush() {
                if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
                paragraph = []
            }

            for line in cleaned.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("```") {
                    if let lines = code {
                        blocks.append(.code(lines.joined(separator: "\n")))
                        code = nil
                    } else {
                        flush()
                        code = []
                    }
                } else if code != nil {
                    code?.append(line)
                } else if trimmed.isEmpty {
                    flush()
                } else if let match = trimmed.firstMatch(of: /^(#{1,6})\s+(.*)$/) {
                    flush()
                    blocks.append(.heading(match.1.count, String(match.2)))
                } else if trimmed == "---" || trimmed == "***" {
                    flush()
                    blocks.append(.rule)
                } else if let match = trimmed.firstMatch(of: /^(?:[-*+]|(\d+\.))\s+(.*)$/) {
                    flush()
                    var marker = match.1.map(String.init) ?? "•"
                    var text = String(match.2)
                    if let task = text.firstMatch(of: /^\[([ xX])\]\s+(.*)$/) {
                        marker = task.1 == " " ? "☐" : "☑"
                        text = String(task.2)
                    }
                    blocks.append(.bullet(marker, line.prefix { $0 == " " }.count, text))
                } else if trimmed.hasPrefix(">") {
                    flush()
                    blocks.append(.quote(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)))
                } else {
                    paragraph.append(trimmed)
                }
            }
            if let lines = code { blocks.append(.code(lines.joined(separator: "\n"))) }
            flush()
            return blocks
        }
    }
}
