import Foundation

// A small tokenizer that colours code in diffs. It knows comments, strings, numbers, keywords
// and type names; it doesn't parse.

nonisolated enum SyntaxKind: Sendable {
    case comment, string, number, keyword, type
}

/// A coloured stretch of a line, counted in characters from its start.
nonisolated struct SyntaxSpan: Hashable, Sendable {
    let start: Int
    let length: Int
    let kind: SyntaxKind
}

/// How one family of languages writes the things worth colouring.
nonisolated struct SyntaxLanguage: Sendable {
    nonisolated struct Delimiters: Sendable {
        let open: [Character]
        let close: [Character]
        let kind: SyntaxKind
        var spansLines = true
        var escapes = false

        init(_ open: String, _ close: String, _ kind: SyntaxKind, spansLines: Bool = true, escapes: Bool = false) {
            self.open = Array(open)
            self.close = Array(close)
            self.kind = kind
            self.spansLines = spansLines
            self.escapes = escapes
        }
    }

    var lineComments: [[Character]] = []
    /// Longest openings first.
    var delimiters: [Delimiters] = []
    var keywords: Set<String> = []
    var ignoresCase = false
    /// Capitalised words are taken to be types.
    var capitalisedTypes = false
    /// A word or string just before one of these is a key.
    var keyMarker: Character?
    /// "#" only starts a comment at the start of a word, as in shells.
    var commentNeedsSpace = false
    /// "'" only opens a string when it closes a character or two later, as Rust's lifetimes don't.
    var shortQuotes = false
    /// Names after "<" are tags.
    var isMarkup = false
}

nonisolated enum SyntaxHighlighter {
    /// Longer lines are left plain: they are usually minified and slow to colour.
    static let longestLine = 1500

    /// Colours both versions of the file. Each hunk starts afresh, since the lines before it are unknown.
    static func colors(for lines: [DiffLine], path: String) -> [DiffLine.ID: [SyntaxSpan]] {
        guard let language = language(for: path) else { return [:] }
        var result: [DiffLine.ID: [SyntaxSpan]] = [:]
        var old: SyntaxLanguage.Delimiters?
        var new: SyntaxLanguage.Delimiters?
        for line in lines {
            if line.kind == .hunk {
                (old, new) = (nil, nil)
                continue
            }
            if line.kind == .note { continue }
            let code = line.text.dropFirst()
            guard code.count <= longestLine else { continue }
            let characters = Array(code)
            let spans: [SyntaxSpan]
            switch line.kind {
            case .deletion:
                spans = scan(characters, language, open: &old)
            case .addition:
                spans = scan(characters, language, open: &new)
            default:
                _ = scan(characters, language, open: &old)
                spans = scan(characters, language, open: &new)
            }
            if !spans.isEmpty { result[line.id] = spans }
        }
        return result
    }

    /// Colours a whole file, a list of spans for each of its lines.
    static func colors(forFile lines: [String], path: String) -> [[SyntaxSpan]] {
        guard let language = language(for: path) else { return [] }
        var open: SyntaxLanguage.Delimiters?
        return lines.map { line in
            guard line.count <= longestLine else { return [] }
            return scan(Array(line), language, open: &open)
        }
    }

    /// Colours one line. `open` carries a comment or string that runs on from one line to the next.
    static func scan(_ line: [Character], _ language: SyntaxLanguage,
                     open: inout SyntaxLanguage.Delimiters?) -> [SyntaxSpan] {
        var spans: [SyntaxSpan] = []
        var index = 0
        var inTag = false

        func matches(_ token: [Character], at position: Int) -> Bool {
            position + token.count <= line.count && line[position..<position + token.count].elementsEqual(token)
        }
        func add(_ start: Int, _ end: Int, _ kind: SyntaxKind) {
            if end > start { spans.append(SyntaxSpan(start: start, length: end - start, kind: kind)) }
        }
        /// Where the stretch opened by `delimiters` ends, looking from `position`. Nil if not on this line.
        func end(of delimiters: SyntaxLanguage.Delimiters, from position: Int) -> Int? {
            var position = position
            while position < line.count {
                if delimiters.escapes && line[position] == "\\" {
                    position += 2
                    continue
                }
                if matches(delimiters.close, at: position) { return position + delimiters.close.count }
                position += 1
            }
            return nil
        }
        func isKey(after position: Int) -> Bool {
            guard let marker = language.keyMarker else { return false }
            return line[position...].first { !$0.isWhitespace } == marker
        }

        if let delimiters = open {
            guard let stop = end(of: delimiters, from: 0) else {
                add(0, line.count, delimiters.kind)
                return spans
            }
            add(0, stop, delimiters.kind)
            index = stop
            open = nil
        }

        scanning: while index < line.count {
            let character = line[index]

            for delimiters in language.delimiters where matches(delimiters.open, at: index) {
                // Quotes in running text of a page are only apostrophes.
                if language.isMarkup && delimiters.kind == .string && !inTag { continue }
                if language.shortQuotes && delimiters.open == ["'"] {
                    let closes = index + 2 < line.count
                        && (line[index + 2] == "'" || (line[index + 1] == "\\" && line[(index + 2)...].prefix(8).contains("'")))
                    if !closes { continue }
                }
                if let stop = end(of: delimiters, from: index + delimiters.open.count) {
                    add(index, stop, delimiters.kind == .string && isKey(after: stop) ? .type : delimiters.kind)
                    index = stop
                } else {
                    add(index, line.count, delimiters.kind)
                    if delimiters.spansLines { open = delimiters }
                    index = line.count
                }
                continue scanning
            }

            if language.lineComments.contains(where: { matches($0, at: index) })
                && (!language.commentNeedsSpace || index == 0 || line[index - 1].isWhitespace) {
                add(index, line.count, .comment)
                break
            }

            if language.isMarkup {
                if character == "<" {
                    inTag = true
                    var stop = index + 1
                    if stop < line.count && (line[stop] == "/" || line[stop] == "!") { stop += 1 }
                    let start = stop
                    while stop < line.count && (line[stop].isLetter || line[stop].isNumber || "-:_.".contains(line[stop])) {
                        stop += 1
                    }
                    add(start, stop, .keyword)
                    index = max(stop, index + 1)
                    continue
                }
                if character == ">" { inTag = false }
            }

            if character.isNumber {
                var stop = index + 1
                while stop < line.count && (line[stop].isHexDigit || "._xXoObB".contains(line[stop])) { stop += 1 }
                add(index, stop, .number)
                index = stop
                continue
            }

            if character.isLetter || character == "_" || character == "@" || character == "$" {
                var stop = index + 1
                while stop < line.count && (line[stop].isLetter || line[stop].isNumber || line[stop] == "_"
                                            || (language.keyMarker != nil && line[stop] == "-")) {
                    stop += 1
                }
                let word = String(line[index..<stop])
                if language.keywords.contains(language.ignoresCase ? word.lowercased() : word) {
                    add(index, stop, .keyword)
                } else if isKey(after: stop) {
                    add(index, stop, .type)
                } else if language.capitalisedTypes && character.isUppercase && word.contains(where: \.isLowercase) {
                    add(index, stop, .type)
                }
                index = stop
                continue
            }

            index += 1
        }
        return spans
    }

    // MARK: - Languages

    static func language(for path: String) -> SyntaxLanguage? {
        let name = (path as NSString).lastPathComponent.lowercased()
        if name == "dockerfile" || name == "makefile" { return shell }
        if name == "gemfile" || name == "rakefile" || name == "podfile" { return ruby }
        return switch (name as NSString).pathExtension {
        case "swift": swift
        case "js", "jsx", "mjs", "cjs", "ts", "tsx", "mts", "cts": javaScript
        case "py", "pyi": python
        case "go": go
        case "rs": rust
        case "rb", "gemspec": ruby
        case "java": java
        case "kt", "kts": kotlin
        case "c", "h", "cc", "cpp", "cxx", "hpp", "hh", "m", "mm": cFamily
        case "cs": cSharp
        case "php": php
        case "sh", "bash", "zsh", "fish", "env": shell
        case "json", "json5", "jsonc", "xcproj", "resolved": json
        case "yml", "yaml": yaml
        case "toml", "ini", "cfg": toml
        case "html", "htm", "xml", "plist", "svg", "vue", "xib", "storyboard", "entitlements": markup
        case "css", "scss", "less": css
        case "sql": sql
        default: nil
        }
    }

    private static func words(_ list: String) -> Set<String> {
        Set(list.split(whereSeparator: \.isWhitespace).map(String.init))
    }

    private static let doubleQuoted = SyntaxLanguage.Delimiters("\"", "\"", .string, spansLines: false, escapes: true)
    private static let singleQuoted = SyntaxLanguage.Delimiters("'", "'", .string, spansLines: false, escapes: true)
    private static let blockComment = SyntaxLanguage.Delimiters("/*", "*/", .comment)
    private static let tripleDouble = SyntaxLanguage.Delimiters("\"\"\"", "\"\"\"", .string, escapes: true)
    private static let tripleSingle = SyntaxLanguage.Delimiters("'''", "'''", .string, escapes: true)
    private static let backQuoted = SyntaxLanguage.Delimiters("`", "`", .string, escapes: true)

    /// A language that comments the way C does.
    private static func curly(_ keywords: String, strings: [SyntaxLanguage.Delimiters] = [doubleQuoted, singleQuoted],
                              types: Bool = true) -> SyntaxLanguage {
        SyntaxLanguage(lineComments: [Array("//")], delimiters: [blockComment] + strings,
                       keywords: words(keywords), capitalisedTypes: types)
    }

    private static let swift = curly("""
        actor any as associatedtype async await break case catch class continue default defer deinit do else enum \
        extension fallthrough false fileprivate final for func guard if import in indirect init inout internal is \
        lazy let mutating nil nonisolated open operator override private protocol public repeat required rethrows \
        return self Self some static struct subscript super switch throw throws true try typealias unowned var weak \
        where while @MainActor @State @Binding @Observable @ViewBuilder @escaping @Sendable @concurrent @discardableResult
        """, strings: [tripleDouble, doubleQuoted])

    private static let javaScript = curly("""
        abstract any as async await boolean break case catch class const continue debugger declare default delete do \
        else enum export extends false finally for from function get if implements import in instanceof interface is \
        keyof let namespace never new null number of private protected public readonly return set static string super \
        switch this throw true try type typeof undefined unknown var void while with yield
        """, strings: [backQuoted, doubleQuoted, singleQuoted])

    private static let go = curly("""
        break case chan const continue default defer else fallthrough false for func go goto if import interface iota \
        map nil package range return select struct switch true type var any bool byte error float32 float64 int int32 \
        int64 rune string uint uint32 uint64
        """, strings: [SyntaxLanguage.Delimiters("`", "`", .string), doubleQuoted, singleQuoted])

    private static let rust: SyntaxLanguage = {
        var language = curly("""
            as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod \
            move mut pub ref return self Self static struct super trait true type unsafe use where while bool char f32 \
            f64 i8 i16 i32 i64 isize str u8 u16 u32 u64 usize
            """)
        language.shortQuotes = true
        return language
    }()

    private static let java = curly("""
        abstract assert boolean break byte case catch char class const continue default do double else enum extends \
        false final finally float for if implements import instanceof int interface long native new null package \
        private protected public record return short static super switch synchronized this throw throws transient \
        true try var void volatile while yield
        """, strings: [tripleDouble, doubleQuoted, singleQuoted])

    private static let kotlin = curly("""
        abstract actual as break by catch class companion const constructor continue data do else enum expect false \
        final finally for fun if import in init inline interface internal is lateinit null object open override \
        package private protected public return sealed super suspend this throw true try typealias val var when \
        where while
        """, strings: [tripleDouble, doubleQuoted, singleQuoted])

    private static let cFamily = curly("""
        auto bool break case catch char class const constexpr continue default delete do double else enum explicit \
        extern false float for friend goto if inline int long namespace new nil noexcept nullptr operator override \
        private protected public register return self short signed sizeof static struct super switch template this \
        throw true try typedef typename union unsigned using virtual void volatile while NULL YES NO id \
        @interface @implementation @end @property @selector @protocol @import
        """)

    private static let cSharp = curly("""
        abstract as async await base bool break byte case catch char class const continue decimal default delegate do \
        double else enum event explicit extern false finally fixed float for foreach get if implicit in int interface \
        internal is lock long namespace new null object operator out override params private protected public readonly \
        record ref return sealed set short static string struct switch this throw true try typeof uint ulong using var \
        virtual void volatile while yield
        """)

    private static let php: SyntaxLanguage = {
        var language = curly("""
            abstract and array as break case catch class clone const continue declare default do echo else elseif empty \
            enum extends false final finally fn for foreach function global if implements include instanceof interface \
            isset match namespace new null or print private protected public readonly require return static switch \
            throw trait true try unset use var while yield
            """)
        language.lineComments.append(["#"])
        return language
    }()

    private static let python = SyntaxLanguage(
        lineComments: [["#"]], delimiters: [tripleDouble, tripleSingle, doubleQuoted, singleQuoted],
        keywords: words("""
            and as assert async await break case class continue def del elif else except False finally for from global \
            if import in is lambda match None nonlocal not or pass raise return self True try while with yield
            """), capitalisedTypes: true)

    private static let ruby = SyntaxLanguage(
        lineComments: [["#"]], delimiters: [doubleQuoted, singleQuoted],
        keywords: words("""
            alias and attr_accessor attr_reader begin break case class def defined do else elsif end ensure false for \
            if in module next nil not or redo require require_relative rescue retry return self super then true undef \
            unless until when while yield
            """), capitalisedTypes: true)

    private static let shell = SyntaxLanguage(
        lineComments: [["#"]], delimiters: [doubleQuoted, SyntaxLanguage.Delimiters("'", "'", .string, spansLines: false)],
        keywords: words("""
            if then else elif fi for while until do done case esac in function select return exit local export readonly \
            declare unset shift source set eval exec trap cd echo FROM RUN COPY ADD CMD ENTRYPOINT ENV ARG WORKDIR EXPOSE
            """), commentNeedsSpace: true)

    private static let json = SyntaxLanguage(
        lineComments: [Array("//")], delimiters: [blockComment, doubleQuoted],
        keywords: words("true false null"), keyMarker: ":")

    private static let yaml = SyntaxLanguage(
        lineComments: [["#"]], delimiters: [doubleQuoted, singleQuoted],
        keywords: words("true false null yes no on off"), keyMarker: ":", commentNeedsSpace: true)

    private static let toml = SyntaxLanguage(
        lineComments: [["#"]], delimiters: [tripleDouble, tripleSingle, doubleQuoted, singleQuoted],
        keywords: words("true false"), keyMarker: "=", commentNeedsSpace: true)

    private static let markup = SyntaxLanguage(
        delimiters: [SyntaxLanguage.Delimiters("<!--", "-->", .comment), doubleQuoted, singleQuoted], isMarkup: true)

    private static let css = SyntaxLanguage(
        delimiters: [blockComment, doubleQuoted, singleQuoted],
        keywords: words("@media @import @keyframes @font-face @supports @mixin @include @use important inherit initial"),
        keyMarker: ":")

    private static let sql = SyntaxLanguage(
        lineComments: [Array("--")],
        delimiters: [blockComment, SyntaxLanguage.Delimiters("'", "'", .string, spansLines: false), doubleQuoted],
        keywords: words("""
            add all alter and as asc begin between by case check column commit constraint create cross default delete \
            desc distinct drop else end exists foreign from full group having if in index inner insert into is join key \
            left like limit not null offset on or order outer primary references returning right rollback select set \
            table then union unique update values view when where with int integer bigint text varchar boolean timestamp
            """), ignoresCase: true)
}
