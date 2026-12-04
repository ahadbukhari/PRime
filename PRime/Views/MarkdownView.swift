import SwiftUI

/// A block-level Markdown renderer for GitHub descriptions, comments and READMEs,
/// without pulling in a web view or a third-party package.
struct MarkdownView: View {
    private let blocks: [Block]

    init(text: String) {
        blocks = Block.parse(text)
    }

    fileprivate init(blocks: [Block]) {
        self.blocks = blocks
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
            VStack(alignment: .leading, spacing: 5) {
                Text(inline(text))
                    .font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                if level <= 2 { Divider() }
            }
            .padding(.top, 4)
        case .paragraph(let text):
            Text(inline(text)).lineSpacing(2)
        case .bullet(let marker, let indent, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                switch marker {
                case "☐": Image(systemName: "square").foregroundStyle(.secondary)
                case "☑": Image(systemName: "checkmark.square.fill").foregroundStyle(Theme.blue)
                default: Text(marker).foregroundStyle(.secondary).monospacedDigit()
                }
                Text(inline(text))
            }
            .padding(.leading, 4 + CGFloat(indent) * 8)
        case .quote(let text):
            Text(inline(text))
                .foregroundStyle(.secondary)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Capsule().fill(.separator).frame(width: 3) }
        case .code(let language, let text):
            CodeBlock(language: language, code: text)
        case .table(let header, let rows):
            table(header, rows)
        case .details(let summary, let content):
            Details(summary: inline(summary), content: content)
        case .rule:
            Divider()
        }
    }

    private func table(_ header: [String], _ rows: [[String]]) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(header.indices, id: \.self) { column in
                        cell(header[column]).fontWeight(.semibold).background(Color.primary.opacity(0.06))
                    }
                }
                ForEach(rows.indices, id: \.self) { row in
                    Divider().gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        ForEach(header.indices, id: \.self) { column in
                            cell(column < rows[row].count ? rows[row][column] : "")
                        }
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
        }
    }

    private func cell(_ text: String) -> some View {
        Text(inline(text))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    nonisolated enum Block: Equatable {
        case heading(Int, String)
        case paragraph(String)
        case bullet(String, Int, String)
        case quote(String)
        case code(String, String)
        case table([String], [[String]])
        case details(String, [Block])
        case rule

        static func parse(_ source: String) -> [Block] {
            let cleaned = source
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacing(/(?s)<!--.*?-->/, with: "")
            return parse(lines: cleaned.split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
        }

        private static func parse(lines: [String]) -> [Block] {
            var blocks: [Block] = []
            var paragraph: [String] = []
            var code: (language: String, lines: [String])?
            var index = 0

            func flush() {
                if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
                paragraph = []
            }

            while index < lines.count {
                let line = lines[index]
                index += 1
                var trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("```") {
                    if let open = code {
                        blocks.append(.code(open.language, open.lines.joined(separator: "\n")))
                        code = nil
                    } else {
                        flush()
                        code = (String(trimmed.drop { $0 == "`" }).trimmingCharacters(in: .whitespaces), [])
                    }
                    continue
                }
                if code != nil {
                    code?.lines.append(line)
                    continue
                }
                if trimmed.lowercased().hasPrefix("<details") {
                    flush()
                    // Collect up to the matching close tag, counting nested ones.
                    var inner: [String] = []
                    var depth = 1
                    var rest = trimmed.replacing(/(?i)^<details[^>]*>/, with: "")
                    while true {
                        let lower = rest.lowercased()
                        depth += lower.components(separatedBy: "<details").count - 1
                        depth -= lower.components(separatedBy: "</details>").count - 1
                        if depth <= 0 {
                            inner.append(rest.replacing(/(?i)<\/details>\s*$/, with: ""))
                            break
                        }
                        inner.append(rest)
                        guard index < lines.count else { break }
                        rest = lines[index]
                        index += 1
                    }
                    var body = inner.joined(separator: "\n")
                    var summary = "Details"
                    if let match = body.firstMatch(of: /(?is)<summary[^>]*>(.*?)<\/summary>/) {
                        summary = plain(String(match.1)).trimmingCharacters(in: .whitespacesAndNewlines)
                        body.removeSubrange(match.range)
                    }
                    blocks.append(.details(summary, parse(lines: body.components(separatedBy: "\n"))))
                    continue
                }
                trimmed = plain(trimmed)
                if trimmed.isEmpty {
                    flush()
                } else if trimmed.hasPrefix("|"), index < lines.count, isDivider(lines[index]) {
                    flush()
                    let header = cells(trimmed)
                    index += 1
                    var rows: [[String]] = []
                    while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                        rows.append(cells(plain(lines[index].trimmingCharacters(in: .whitespaces))))
                        index += 1
                    }
                    blocks.append(.table(header, rows))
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
                    let text = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                    if case .quote(let earlier) = blocks.last, index >= 2,
                       lines[index - 2].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                        blocks[blocks.count - 1] = .quote(earlier + "\n" + text)
                    } else {
                        blocks.append(.quote(text))
                    }
                } else {
                    paragraph.append(trimmed)
                }
            }
            if let open = code { blocks.append(.code(open.language, open.lines.joined(separator: "\n"))) }
            flush()
            return blocks
        }

        /// Images become links rather than being fetched from wherever the author points,
        /// and the HTML that GitHub comments often carry is reduced to its text.
        private static func plain(_ line: String) -> String {
            line.replacing(/!\[([^\]]*)\]\(([^)\s]+)[^)]*\)/) { match in
                "[🖼 \(match.1.isEmpty ? "image" : match.1)](\(match.2))"
            }
            .replacing(/(?i)<img\b[^>]*?\bsrc="([^"]+)"[^>]*>/) { match in "[🖼 image](\(match.1))" }
            .replacing(/(?i)<a\b[^>]*?\bhref="([^"]+)"[^>]*>(.*?)<\/a>/) { match in "[\(match.2)](\(match.1))" }
            .replacing(/(?i)<br\s*\/?>/, with: " ")
            .replacing(/(?i)<\/?(?:p|div|sub|sup|b|i|em|strong|kbd|picture|source|span|h[1-6]|ul|ol|li|summary|details|table|tbody|thead|tr|td|th|a|img)\b[^>]*>/, with: "")
            .trimmingCharacters(in: .whitespaces)
        }

        private static func isDivider(_ line: String) -> Bool {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return trimmed.contains("-") && trimmed.allSatisfy { "|-: ".contains($0) }
        }

        private static func cells(_ line: String) -> [String] {
            var inner = Substring(line.replacingOccurrences(of: "\\|", with: "\u{1}"))
            if inner.hasPrefix("|") { inner = inner.dropFirst() }
            if inner.hasSuffix("|") { inner = inner.dropLast() }
            return inner.split(separator: "|", omittingEmptySubsequences: false).map {
                $0.replacingOccurrences(of: "\u{1}", with: "|").trimmingCharacters(in: .whitespaces)
            }
        }
    }
}

private struct CodeBlock: View {
    let language: String
    let code: String
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !language.isEmpty {
                Text(language)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.top, 7)
            }
            ScrollView(.horizontal) {
                Text(code).font(.system(.callout, design: .monospaced)).padding(10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
        .overlay(alignment: .topTrailing) {
            if hovering {
                Button("Copy Code", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    Pasteboard.copy(code)
                    copied = true
                }
                .labelStyle(.iconOnly)
                .controlSize(.small)
                .padding(5)
            }
        }
        .onHover {
            hovering = $0
            if !$0 { copied = false }
        }
    }
}

private struct Details: View {
    let summary: AttributedString
    let content: [MarkdownView.Block]
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            MarkdownView(blocks: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
        } label: {
            Text(summary).fontWeight(.medium).onTapGesture { expanded.toggle() }
        }
    }
}
