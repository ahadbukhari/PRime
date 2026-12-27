//! A small tokenizer for colouring code.

use std::ops::Range;

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Token {
    Comment,
    Str,
    Number,
    Keyword,
    Type,
}

#[derive(Clone, Copy, PartialEq)]
pub struct Delimiters {
    open: &'static str,
    close: &'static str,
    token: Token,
    spans_lines: bool,
    escapes: bool,
}

const fn delimiters(
    open: &'static str,
    close: &'static str,
    token: Token,
    spans_lines: bool,
    escapes: bool,
) -> Delimiters {
    Delimiters {
        open,
        close,
        token,
        spans_lines,
        escapes,
    }
}

const DOUBLE: Delimiters = delimiters("\"", "\"", Token::Str, false, true);
const SINGLE: Delimiters = delimiters("'", "'", Token::Str, false, true);
const BLOCK: Delimiters = delimiters("/*", "*/", Token::Comment, true, false);
const TRIPLE_DOUBLE: Delimiters = delimiters("\"\"\"", "\"\"\"", Token::Str, true, true);
const TRIPLE_SINGLE: Delimiters = delimiters("'''", "'''", Token::Str, true, true);
const BACK: Delimiters = delimiters("`", "`", Token::Str, true, true);
const RAW_BACK: Delimiters = delimiters("`", "`", Token::Str, true, false);
const PLAIN_SINGLE: Delimiters = delimiters("'", "'", Token::Str, false, false);
const HTML_COMMENT: Delimiters = delimiters("<!--", "-->", Token::Comment, true, false);

#[derive(Clone, Copy)]
pub struct Language {
    line_comments: &'static [&'static str],
    delimiters: &'static [Delimiters],
    keywords: &'static str,
    ignores_case: bool,
    capitalised_types: bool,
    key_marker: Option<char>,
    comment_needs_space: bool,
    short_quotes: bool,
    markup: bool,
}

const PLAIN: Language = Language {
    line_comments: &[],
    delimiters: &[],
    keywords: "",
    ignores_case: false,
    capitalised_types: false,
    key_marker: None,
    comment_needs_space: false,
    short_quotes: false,
    markup: false,
};

const fn curly(keywords: &'static str, delimiters: &'static [Delimiters]) -> Language {
    Language {
        line_comments: &["//"],
        delimiters,
        keywords,
        capitalised_types: true,
        ..PLAIN
    }
}

const STRINGS: &[Delimiters] = &[BLOCK, DOUBLE, SINGLE];
const WITH_TRIPLE: &[Delimiters] = &[BLOCK, TRIPLE_DOUBLE, DOUBLE, SINGLE];
const HASH_STRINGS: &[Delimiters] = &[DOUBLE, SINGLE];
const TRIPLES: &[Delimiters] = &[TRIPLE_DOUBLE, TRIPLE_SINGLE, DOUBLE, SINGLE];

pub fn language(path: &str) -> Option<Language> {
    let name = path.rsplit('/').next().unwrap_or("").to_lowercase();
    let extension = name.rsplit_once('.').map_or("", |p| p.1);
    let hash = |keywords| Language {
        line_comments: &["#"],
        delimiters: HASH_STRINGS,
        keywords,
        ..PLAIN
    };
    let shell = Language {
        delimiters: &[DOUBLE, PLAIN_SINGLE],
        comment_needs_space: true,
        ..hash("if then else elif fi for while until do done case esac in function select return exit local export \
                readonly declare unset shift source set eval exec trap cd echo FROM RUN COPY ADD CMD ENTRYPOINT ENV \
                ARG WORKDIR EXPOSE")
    };
    let ruby = Language {
        capitalised_types: true,
        ..hash("alias and attr_accessor attr_reader begin break case class def defined do else elsif end ensure false \
                for if in module next nil not or redo require require_relative rescue retry return self super then \
                true undef unless until when while yield")
    };
    if name == "dockerfile" || name == "makefile" {
        return Some(shell);
    }
    if ["gemfile", "rakefile", "podfile"].contains(&name.as_str()) {
        return Some(ruby);
    }
    Some(match extension {
        "swift" => curly(
            "actor any as associatedtype async await break case catch class continue default defer deinit do else enum \
             extension fallthrough false fileprivate final for func guard if import in indirect init inout internal is \
             lazy let mutating nil nonisolated open operator override private protocol public repeat required rethrows \
             return self Self some static struct subscript super switch throw throws true try typealias unowned var \
             weak where while @MainActor @State @Binding @Observable @ViewBuilder @escaping @Sendable",
            &[BLOCK, TRIPLE_DOUBLE, DOUBLE],
        ),
        "js" | "jsx" | "mjs" | "cjs" | "ts" | "tsx" | "mts" | "cts" => curly(
            "abstract any as async await boolean break case catch class const continue debugger declare default delete \
             do else enum export extends false finally for from function get if implements import in instanceof \
             interface is keyof let namespace never new null number of private protected public readonly return set \
             static string super switch this throw true try type typeof undefined unknown var void while with yield",
            &[BLOCK, BACK, DOUBLE, SINGLE],
        ),
        "go" => curly(
            "break case chan const continue default defer else fallthrough false for func go goto if import interface \
             iota map nil package range return select struct switch true type var any bool byte error float32 float64 \
             int int32 int64 rune string uint uint32 uint64",
            &[BLOCK, RAW_BACK, DOUBLE, SINGLE],
        ),
        "rs" => Language {
            short_quotes: true,
            ..curly(
                "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match \
                 mod move mut pub ref return self Self static struct super trait true type unsafe use where while bool \
                 char f32 f64 i8 i16 i32 i64 isize str u8 u16 u32 u64 usize",
                STRINGS,
            )
        },
        "java" => curly(
            "abstract assert boolean break byte case catch char class const continue default do double else enum \
             extends false final finally float for if implements import instanceof int interface long native new null \
             package private protected public record return short static super switch synchronized this throw throws \
             transient true try var void volatile while yield",
            WITH_TRIPLE,
        ),
        "kt" | "kts" => curly(
            "abstract actual as break by catch class companion const constructor continue data do else enum expect \
             false final finally for fun if import in init inline interface internal is lateinit null object open \
             override package private protected public return sealed super suspend this throw true try typealias val \
             var when where while",
            WITH_TRIPLE,
        ),
        "c" | "h" | "cc" | "cpp" | "cxx" | "hpp" | "hh" | "m" | "mm" => curly(
            "auto bool break case catch char class const constexpr continue default delete do double else enum explicit \
             extern false float for friend goto if inline int long namespace new nil noexcept nullptr operator override \
             private protected public register return self short signed sizeof static struct super switch template this \
             throw true try typedef typename union unsigned using virtual void volatile while NULL YES NO id \
             @interface @implementation @end @property @selector @protocol @import",
            STRINGS,
        ),
        "cs" => curly(
            "abstract as async await base bool break byte case catch char class const continue decimal default delegate \
             do double else enum event explicit extern false finally fixed float for foreach get if implicit in int \
             interface internal is lock long namespace new null object operator out override params private protected \
             public readonly record ref return sealed set short static string struct switch this throw true try typeof \
             uint ulong using var virtual void volatile while yield",
            STRINGS,
        ),
        "php" => Language {
            line_comments: &["//", "#"],
            ..curly(
                "abstract and array as break case catch class clone const continue declare default do echo else elseif \
                 empty enum extends false final finally fn for foreach function global if implements include instanceof \
                 interface isset match namespace new null or print private protected public readonly require return \
                 static switch throw trait true try unset use var while yield",
                STRINGS,
            )
        },
        "py" | "pyi" => Language {
            delimiters: TRIPLES,
            capitalised_types: true,
            ..hash("and as assert async await break case class continue def del elif else except False finally for from \
                    global if import in is lambda match None nonlocal not or pass raise return self True try while with \
                    yield")
        },
        "rb" | "gemspec" => ruby,
        "sh" | "bash" | "zsh" | "fish" | "env" => shell,
        "json" | "json5" | "jsonc" | "resolved" => Language {
            line_comments: &["//"],
            delimiters: &[BLOCK, DOUBLE],
            keywords: "true false null",
            key_marker: Some(':'),
            ..PLAIN
        },
        "yml" | "yaml" => Language {
            key_marker: Some(':'),
            comment_needs_space: true,
            ..hash("true false null yes no on off")
        },
        "toml" | "ini" | "cfg" => Language {
            delimiters: TRIPLES,
            key_marker: Some('='),
            comment_needs_space: true,
            ..hash("true false")
        },
        "html" | "htm" | "xml" | "plist" | "svg" | "vue" | "xib" | "storyboard" | "entitlements" => {
            Language { delimiters: &[HTML_COMMENT, DOUBLE, SINGLE], markup: true, ..PLAIN }
        }
        "css" | "scss" | "less" => Language {
            delimiters: STRINGS,
            keywords: "@media @import @keyframes @font-face @supports @mixin @include @use important inherit initial",
            key_marker: Some(':'),
            ..PLAIN
        },
        "sql" => Language {
            line_comments: &["--"],
            delimiters: &[BLOCK, PLAIN_SINGLE, DOUBLE],
            keywords: "add all alter and as asc begin between by case check column commit constraint create cross \
                       default delete desc distinct drop else end exists foreign from full group having if in index \
                       inner insert into is join key left like limit not null offset on or order outer primary \
                       references returning right rollback select set table then union unique update values view when \
                       where with int integer bigint text varchar boolean timestamp",
            ignores_case: true,
            ..PLAIN
        },
        _ => return None,
    })
}

const LONGEST_LINE: usize = 1500;

/// The coloured byte ranges of one line. `open` carries a comment or string on to the next.
pub fn scan(
    line: &str,
    language: &Language,
    open: &mut Option<Delimiters>,
) -> Vec<(Range<usize>, Token)> {
    let mut spans: Vec<(Range<usize>, Token)> = Vec::new();
    if line.len() > LONGEST_LINE {
        return spans;
    }
    let end_of = |d: &Delimiters, mut at: usize| {
        let bytes = line.as_bytes();
        while at < bytes.len() {
            if d.escapes && bytes[at] == b'\\' {
                at += 2;
                continue;
            }
            if bytes[at..].starts_with(d.close.as_bytes()) {
                return Some(at + d.close.len());
            }
            at += 1;
        }
        None
    };
    let is_key = |after: usize| {
        language
            .key_marker
            .is_some_and(|marker| line[after..].trim_start().starts_with(marker))
    };
    let mut add = |range: Range<usize>, token| {
        if !range.is_empty() {
            spans.push((range, token));
        }
    };
    let mut index = 0;
    let mut in_tag = false;
    if let Some(d) = *open {
        match end_of(&d, 0) {
            Some(stop) => {
                add(0..stop, d.token);
                index = stop;
                *open = None;
            }
            None => {
                add(0..line.len(), d.token);
                return spans;
            }
        }
    }
    'scan: while index < line.len() {
        let rest = &line[index..];
        let Some(c) = rest.chars().next() else { break };
        for d in language.delimiters {
            if !rest.starts_with(d.open) || (language.markup && d.token == Token::Str && !in_tag) {
                continue;
            }
            // A lifetime in Rust opens no character literal.
            if language.short_quotes && d.open == "'" {
                let mut after = rest.chars().skip(1);
                let (first, second) = (after.next(), after.next());
                let closes = second == Some('\'')
                    || (first == Some('\\') && rest.chars().skip(2).take(8).any(|c| c == '\''));
                if !closes {
                    continue;
                }
            }
            match end_of(d, index + d.open.len()) {
                Some(stop) => {
                    let token = if d.token == Token::Str && is_key(stop) {
                        Token::Type
                    } else {
                        d.token
                    };
                    add(index..stop, token);
                    index = stop;
                }
                None => {
                    add(index..line.len(), d.token);
                    if d.spans_lines {
                        *open = Some(*d);
                    }
                    index = line.len();
                }
            }
            continue 'scan;
        }
        if language.line_comments.iter().any(|l| rest.starts_with(l))
            && (!language.comment_needs_space
                || line[..index]
                    .chars()
                    .next_back()
                    .is_none_or(char::is_whitespace))
        {
            add(index..line.len(), Token::Comment);
            break;
        }
        // Where the run of characters that pass `test`, starting after this one, ends.
        let run = |from: usize, test: &dyn Fn(char) -> bool| {
            line[from..]
                .find(|c| !test(c))
                .map_or(line.len(), |at| from + at)
        };
        if language.markup {
            if c == '<' {
                in_tag = true;
                let mut start = index + 1;
                if line[start..].starts_with(['/', '!']) {
                    start += 1;
                }
                let stop = run(start, &|c| c.is_alphanumeric() || "-:_.".contains(c));
                add(start..stop, Token::Keyword);
                index = stop.max(index + 1);
                continue;
            }
            if c == '>' {
                in_tag = false;
            }
        }
        if c.is_ascii_digit() {
            let stop = run(index + 1, &|c| {
                c.is_ascii_hexdigit() || "._xXoObB".contains(c)
            });
            add(index..stop, Token::Number);
            index = stop;
            continue;
        }
        if c.is_alphabetic() || "_@$".contains(c) {
            let dashes = language.key_marker.is_some();
            let stop = run(index + c.len_utf8(), &|c| {
                c.is_alphanumeric() || c == '_' || (dashes && c == '-')
            });
            let word = &line[index..stop];
            let sought = if language.ignores_case {
                word.to_lowercase()
            } else {
                word.to_string()
            };
            if language.keywords.split_whitespace().any(|k| k == sought) {
                add(index..stop, Token::Keyword);
            } else if is_key(stop)
                || (language.capitalised_types
                    && c.is_uppercase()
                    && word.chars().any(char::is_lowercase))
            {
                add(index..stop, Token::Type);
            }
            index = stop;
            continue;
        }
        index += c.len_utf8();
    }
    spans
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn colours_rust_without_taking_lifetimes_for_strings() {
        let language = language("a.rs").unwrap();
        let spans = scan("fn f<'a>(x: &'a str) // hi", &language, &mut None);
        assert!(spans.iter().all(|s| s.1 != Token::Str));
        assert_eq!(spans.last().unwrap().1, Token::Comment);
    }

    #[test]
    fn carries_block_comments_over() {
        let language = language("a.ts").unwrap();
        let mut open = None;
        scan("/* start", &language, &mut open);
        assert_eq!(
            scan("end */ let", &language, &mut open)[0],
            (0..6, Token::Comment)
        );
    }
}
