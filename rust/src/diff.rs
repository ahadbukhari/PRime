//! Patches taken apart: lines, whitespace, changed words, side by side rows and the file tree.

use crate::model::{ChangedFile, LineRange, Side};
use std::collections::{BTreeMap, HashSet};
use std::ops::Range;

#[derive(Clone, Copy, PartialEq, Debug)]
pub enum LineKind {
    Hunk,
    Context,
    Addition,
    Deletion,
    Note,
}

#[derive(Clone, Debug)]
pub struct Line {
    pub id: usize,
    pub kind: LineKind,
    pub text: String,
    pub old: Option<i64>,
    pub new: Option<i64>,
    pub hunk: usize,
}

impl Line {
    /// The text without its `+`, `-` or space.
    pub fn code(&self) -> &str {
        match self.kind {
            LineKind::Hunk | LineKind::Note => &self.text,
            _ => self.text.get(1..).unwrap_or(""),
        }
    }

    pub fn anchor(&self) -> Option<(Side, i64)> {
        if self.kind == LineKind::Deletion {
            return self.old.map(|n| (Side::Left, n));
        }
        self.new.map(|n| (Side::Right, n))
    }

    pub fn is_at(&self, side: Side, line: i64) -> bool {
        match side {
            Side::Left => self.old == Some(line),
            Side::Right => self.new == Some(line),
        }
    }
}

pub fn parse(patch: &str) -> Vec<Line> {
    let (mut old, mut new, mut hunk) = (0, 0, 0);
    patch
        .split('\n')
        .enumerate()
        .map(|(id, text)| {
            let mut line = Line {
                id,
                kind: LineKind::Note,
                text: text.into(),
                old: None,
                new: None,
                hunk,
            };
            if text.starts_with("@@") {
                // "@@ -12,7 +12,9 @@ context"
                let ranges: Vec<i64> = text
                    .split(' ')
                    .skip(1)
                    .take(2)
                    .map(|r| {
                        r.get(1..)
                            .unwrap_or("")
                            .split(',')
                            .next()
                            .and_then(|n| n.parse().ok())
                            .unwrap_or(0)
                    })
                    .collect();
                if let [a, b] = ranges[..] {
                    (old, new) = (a, b);
                }
                hunk += 1;
                line.kind = LineKind::Hunk;
                line.hunk = hunk;
            } else if text.starts_with('+') {
                (line.kind, line.new) = (LineKind::Addition, Some(new));
                new += 1;
            } else if text.starts_with('-') {
                (line.kind, line.old) = (LineKind::Deletion, Some(old));
                old += 1;
            } else if text.starts_with(' ') {
                (line.kind, line.old, line.new) = (LineKind::Context, Some(old), Some(new));
                old += 1;
                new += 1;
            }
            line
        })
        .collect()
}

/// Which positions of each side are not part of their longest common subsequence.
fn changes<T: PartialEq>(before: &[T], after: &[T]) -> (HashSet<usize>, HashSet<usize>) {
    let (n, m) = (before.len(), after.len());
    // Far beyond what a hunk holds; everything counts as changed rather than taking the memory.
    if n.saturating_mul(m) > 4_000_000 {
        return ((0..n).collect(), (0..m).collect());
    }
    let mut table = vec![0u32; (n + 1) * (m + 1)];
    let at = |i: usize, j: usize| i * (m + 1) + j;
    for i in (0..n).rev() {
        for j in (0..m).rev() {
            table[at(i, j)] = if before[i] == after[j] {
                table[at(i + 1, j + 1)] + 1
            } else {
                table[at(i + 1, j)].max(table[at(i, j + 1)])
            };
        }
    }
    let (mut gone, mut fresh) = (HashSet::new(), HashSet::new());
    let (mut i, mut j) = (0, 0);
    while i < n || j < m {
        if i < n && j < m && before[i] == after[j] {
            i += 1;
            j += 1;
        } else if j >= m || (i < n && table[at(i + 1, j)] >= table[at(i, j + 1)]) {
            gone.insert(i);
            i += 1;
        } else {
            fresh.insert(j);
            j += 1;
        }
    }
    (gone, fresh)
}

/// Lines that only moved their whitespace become context.
pub fn ignoring_whitespace(lines: Vec<Line>) -> Vec<Line> {
    let mut result = Vec::new();
    let mut block = Vec::new();
    for line in lines {
        match line.kind {
            LineKind::Addition | LineKind::Deletion | LineKind::Note => block.push(line),
            _ => {
                result.extend(matched(std::mem::take(&mut block)));
                result.push(line);
            }
        }
    }
    result.extend(matched(block));
    result
}

fn matched(block: Vec<Line>) -> Vec<Line> {
    let removed: Vec<&Line> = block
        .iter()
        .filter(|l| l.kind == LineKind::Deletion)
        .collect();
    let added: Vec<&Line> = block
        .iter()
        .filter(|l| l.kind == LineKind::Addition)
        .collect();
    if removed.is_empty() || added.is_empty() {
        return block;
    }
    let bare = |l: &&Line| {
        l.code()
            .chars()
            .filter(|c| !c.is_whitespace())
            .collect::<String>()
    };
    let (gone, fresh) = changes(
        &removed.iter().map(bare).collect::<Vec<_>>(),
        &added.iter().map(bare).collect::<Vec<_>>(),
    );
    let kept_old: Vec<usize> = (0..removed.len()).filter(|i| !gone.contains(i)).collect();
    let kept_new: Vec<usize> = (0..added.len()).filter(|i| !fresh.contains(i)).collect();
    if kept_old.is_empty() {
        return block;
    }
    let mut result: Vec<Line> = Vec::new();
    // A note stays after the line it is about.
    let push = |result: &mut Vec<Line>, line: &Line| {
        result.push(line.clone());
        let after = block
            .iter()
            .position(|l| l.id == line.id)
            .map_or(block.len(), |i| i + 1);
        result.extend(
            block[after..]
                .iter()
                .take_while(|l| l.kind == LineKind::Note)
                .cloned(),
        );
    };
    let (mut next_old, mut next_new) = (0, 0);
    for (old, new) in kept_old.into_iter().zip(kept_new) {
        removed[next_old..old]
            .iter()
            .for_each(|l| push(&mut result, l));
        added[next_new..new]
            .iter()
            .for_each(|l| push(&mut result, l));
        result.push(Line {
            id: added[new].id,
            kind: LineKind::Context,
            text: format!(" {}", added[new].code()),
            old: removed[old].old,
            new: added[new].new,
            hunk: added[new].hunk,
        });
        (next_old, next_new) = (old + 1, new + 1);
    }
    removed[next_old..]
        .iter()
        .for_each(|l| push(&mut result, l));
    added[next_new..].iter().for_each(|l| push(&mut result, l));
    result
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Row {
    Full(usize),
    Pair(Option<usize>, Option<usize>),
}

/// Side by side rows, as indices into `lines`.
pub fn split(lines: &[Line]) -> Vec<Row> {
    let mut rows = Vec::new();
    let (mut removed, mut added, mut notes) = (Vec::new(), Vec::new(), Vec::new());
    fn flush(
        rows: &mut Vec<Row>,
        removed: &mut Vec<usize>,
        added: &mut Vec<usize>,
        notes: &mut Vec<usize>,
    ) {
        for i in 0..removed.len().max(added.len()) {
            rows.push(Row::Pair(removed.get(i).copied(), added.get(i).copied()));
        }
        rows.extend(notes.drain(..).map(Row::Full));
        removed.clear();
        added.clear();
    }
    for (index, line) in lines.iter().enumerate() {
        match line.kind {
            LineKind::Deletion => {
                if !added.is_empty() {
                    flush(&mut rows, &mut removed, &mut added, &mut notes);
                }
                removed.push(index);
            }
            LineKind::Addition => added.push(index),
            LineKind::Note => notes.push(index),
            LineKind::Context => {
                flush(&mut rows, &mut removed, &mut added, &mut notes);
                rows.push(Row::Pair(Some(index), Some(index)));
            }
            LineKind::Hunk => {
                flush(&mut rows, &mut removed, &mut added, &mut notes);
                rows.push(Row::Full(index));
            }
        }
    }
    flush(&mut rows, &mut removed, &mut added, &mut notes);
    rows
}

const LONGEST_WORD_DIFF: usize = 1000;
const LEAST_SHARED: f64 = 0.4;

/// The changed parts of the old line and of the new one.
type Marks = (Vec<Range<usize>>, Vec<Range<usize>>);

fn tokens(text: &str) -> Vec<&str> {
    let kind = |c: char| {
        if c.is_alphanumeric() || c == '_' {
            Some(0)
        } else if c.is_whitespace() {
            Some(1)
        } else {
            None
        }
    };
    let mut result = Vec::new();
    let (mut start, mut previous) = (0, None);
    for (at, c) in text.char_indices() {
        let current = kind(c);
        if at > 0 && !(current.is_some() && current == previous) {
            result.push(&text[start..at]);
            start = at;
        }
        previous = current;
    }
    if start < text.len() {
        result.push(&text[start..]);
    }
    result
}

/// The byte ranges that differ within a changed line, unless the two lines share too little.
pub fn compare(old: &str, new: &str, ignoring_space: bool) -> Option<Marks> {
    if old.len() > LONGEST_WORD_DIFF || new.len() > LONGEST_WORD_DIFF {
        return None;
    }
    let (before, after) = (tokens(old), tokens(new));
    let (gone, fresh) = changes(&before, &after);
    let space = |t: &str| t.starts_with(char::is_whitespace);
    let solid = |list: &[&str], without: &HashSet<usize>| -> usize {
        list.iter()
            .enumerate()
            .filter(|(i, t)| !without.contains(i) && !space(t))
            .map(|(_, t)| t.len())
            .sum()
    };
    let none = HashSet::new();
    let longer = solid(&before, &none).max(solid(&after, &none));
    if longer == 0 || (solid(&before, &gone) as f64 / longer as f64) < LEAST_SHARED {
        return None;
    }
    let spans = |list: &[&str], changed: &HashSet<usize>| {
        let mut spans: Vec<Range<usize>> = Vec::new();
        let mut position = 0;
        for (i, token) in list.iter().enumerate() {
            let end = position + token.len();
            if changed.contains(&i) && !(ignoring_space && space(token)) {
                match spans.last_mut() {
                    Some(last) if last.end == position => last.end = end,
                    _ => spans.push(position..end),
                }
            }
            position = end;
        }
        spans
    };
    Some((spans(&before, &gone), spans(&after, &fresh)))
}

/// Changed words of every paired line, by line index.
pub fn emphasis(
    lines: &[Line],
    ignoring_space: bool,
) -> std::collections::HashMap<usize, Vec<Range<usize>>> {
    let mut result = std::collections::HashMap::new();
    for row in split(lines) {
        let Row::Pair(Some(left), Some(right)) = row else {
            continue;
        };
        if lines[left].kind != LineKind::Deletion {
            continue;
        }
        if let Some((old, new)) = compare(lines[left].code(), lines[right].code(), ignoring_space) {
            if !old.is_empty() {
                result.insert(left, old);
            }
            if !new.is_empty() {
                result.insert(right, new);
            }
        }
    }
    result
}

/// The lines a range covers.
pub fn indices(range: &LineRange, lines: &[Line]) -> Option<(usize, usize)> {
    let last = lines.iter().position(|l| l.is_at(range.side, range.line))?;
    let first = range
        .start_line
        .and_then(|n| {
            lines
                .iter()
                .position(|l| l.is_at(range.start_side.unwrap_or(range.side), n))
        })
        .unwrap_or(last);
    Some((first.min(last), first.max(last)))
}

/// The range grown to take in another line of the same hunk.
pub fn extended(range: &LineRange, clicked: usize, lines: &[Line]) -> Option<LineRange> {
    let other = lines.get(clicked)?;
    other.anchor()?;
    let (low, high) = indices(range, lines)?;
    if lines[high].hunk != other.hunk {
        return None;
    }
    let (first, last) = (low.min(clicked), high.max(clicked));
    let (top, bottom) = (lines[first].anchor()?, lines[last].anchor()?);
    Some(LineRange {
        path: range.path.clone(),
        side: bottom.0,
        line: bottom.1,
        start_side: (first != last).then_some(top.0),
        start_line: (first != last).then_some(top.1),
    })
}

const LARGE_CHANGE: i64 = 1000;

/// Why a file's diff waits for "Load Diff".
pub fn deferral(file: &ChangedFile) -> Option<&'static str> {
    file.patch.as_ref()?;
    let name = file.filename.rsplit('/').next().unwrap_or("");
    let lock_files = [
        "package-lock.json",
        "yarn.lock",
        "pnpm-lock.yaml",
        "Cargo.lock",
        "Gemfile.lock",
        "composer.lock",
        "poetry.lock",
        "uv.lock",
        "Package.resolved",
        "go.sum",
        "Podfile.lock",
    ];
    let endings = [
        ".min.js",
        ".min.css",
        ".js.map",
        ".css.map",
        ".pb.go",
        "_pb2.py",
        ".pb.swift",
        ".g.dart",
    ];
    if lock_files.contains(&name)
        || endings.iter().any(|e| name.ends_with(e))
        || name.contains(".generated.")
    {
        return Some("Generated file");
    }
    (file.additions + file.deletions > LARGE_CHANGE).then_some("Large diff")
}

/// One row of the file tree: a folder, or the file at `file` in the list given.
#[derive(Debug)]
pub struct TreeRow {
    pub path: String,
    pub name: String,
    pub depth: usize,
    pub file: Option<usize>,
}

#[derive(Default)]
struct Folder {
    folders: BTreeMap<(String, String), Folder>,
    files: BTreeMap<(String, String), usize>,
}

/// Folders first, and a folder holding only a folder is shown as one row.
pub fn tree(files: &[ChangedFile], collapsed: &HashSet<String>) -> Vec<TreeRow> {
    let key = |s: &str| (s.to_lowercase(), s.to_string());
    let mut root = Folder::default();
    for (index, file) in files.iter().enumerate() {
        let mut parts: Vec<&str> = file.filename.split('/').collect();
        let name = parts.pop().unwrap_or("");
        let folder = parts.into_iter().fold(&mut root, |folder, part| {
            folder.folders.entry(key(part)).or_default()
        });
        folder.files.insert(key(name), index);
    }
    fn walk(
        folder: &Folder,
        parent: &str,
        depth: usize,
        collapsed: &HashSet<String>,
        out: &mut Vec<TreeRow>,
    ) {
        for ((_, name), inner) in &folder.folders {
            let (mut name, mut inner) = (name.clone(), inner);
            while inner.files.is_empty() && inner.folders.len() == 1 {
                let Some(((_, next), only)) = inner.folders.iter().next() else {
                    break;
                };
                name = format!("{name}/{next}");
                inner = only;
            }
            let path = format!("{parent}{name}/");
            out.push(TreeRow {
                path: path.clone(),
                name,
                depth,
                file: None,
            });
            if !collapsed.contains(&path) {
                walk(inner, &path, depth + 1, collapsed, out);
            }
        }
        for ((_, name), index) in &folder.files {
            out.push(TreeRow {
                path: format!("{parent}{name}"),
                name: name.clone(),
                depth,
                file: Some(*index),
            });
        }
    }
    let mut out = Vec::new();
    walk(&root, "", 0, collapsed, &mut out);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn numbers_lines_of_a_hunk() {
        let lines =
            parse("@@ -3,3 +3,3 @@ fn a()\n keep\n-old\n+new\n\\ No newline at end of file");
        assert_eq!(lines[1].old, Some(3));
        assert_eq!(lines[2].anchor(), Some((Side::Left, 4)));
        assert_eq!(lines[3].anchor(), Some((Side::Right, 4)));
        assert_eq!(lines[4].kind, LineKind::Note);
        assert_eq!(split(&lines).len(), 4);
    }

    #[test]
    fn marks_changed_words() {
        let (old, new) = compare("let total = 1;", "let count = 1;", false).unwrap();
        assert_eq!((old, new), (vec![4..9_usize; 1], vec![4..9_usize; 1]));
        assert!(compare("alpha beta", "gamma delta", false).is_none());
    }

    #[test]
    fn hides_whitespace_changes() {
        let lines = ignoring_whitespace(parse("@@ -1,1 +1,1 @@\n-  value\n+    value"));
        assert!(lines
            .iter()
            .all(|l| l.kind != LineKind::Addition && l.kind != LineKind::Deletion));
    }

    #[test]
    fn extends_a_range_within_a_hunk() {
        let lines = parse("@@ -1,3 +1,3 @@\n a\n b\n c");
        let start = LineRange {
            path: "x".into(),
            side: Side::Right,
            line: 1,
            start_side: None,
            start_line: None,
        };
        let range = extended(&start, 3, &lines).unwrap();
        assert_eq!((range.start_line, range.line), (Some(1), 3));
    }

    #[test]
    fn folds_single_folders() {
        let file = |n: &str| ChangedFile {
            filename: n.into(),
            ..Default::default()
        };
        let rows = tree(&[file("src/ui/a.rs"), file("README.md")], &HashSet::new());
        let names: Vec<&str> = rows.iter().map(|r| r.name.as_str()).collect();
        assert_eq!(names, ["src/ui", "a.rs", "README.md"]);
    }
}
