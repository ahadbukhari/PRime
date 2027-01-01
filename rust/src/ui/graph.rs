//! The branch graph beside a commit list: which lanes each row has, and how they are drawn.

use super::theme::th;
use crate::model::Commit;
use gpui_kit::*;

/// The height of a commit row; lines only join up if every row is this tall.
pub(super) const ROW: f32 = 30.;
const LANE: f32 = 14.;
const DOT: f32 = 8.;
/// Lanes beyond this share the last one, so the messages keep their room.
const LANES: usize = 10;

/// A line across half a row, from one lane to another.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(super) struct Edge {
    from: usize,
    to: usize,
    color: usize,
}

#[derive(Clone, Default, Debug)]
pub(super) struct GraphRow {
    lane: usize,
    color: usize,
    merge: bool,
    /// From the top of the row to its middle.
    upper: Vec<Edge>,
    /// From the middle to the bottom.
    lower: Vec<Edge>,
}

/// The rows for `commits`, newest first. A lane stays in its column for as long as it
/// lives, so a branch reads as one straight line from where it forks to where it merges.
pub(super) fn layout(commits: &[Commit]) -> Vec<GraphRow> {
    // Each open lane holds the commit it is waiting for, and its colour.
    let mut lanes: Vec<Option<(&str, usize)>> = Vec::new();
    let mut colors = 0;
    let mut rows = Vec::with_capacity(commits.len());
    for c in commits {
        let waiting = lanes
            .iter()
            .position(|l| l.is_some_and(|(sha, _)| sha == c.sha));
        let at = waiting.unwrap_or_else(|| free(&mut lanes, 0));
        let color = match lanes[at] {
            Some((_, color)) => color,
            None => {
                colors += 1;
                colors - 1
            }
        };
        let mut row = GraphRow {
            lane: at,
            color,
            merge: c.parents.len() > 1,
            ..Default::default()
        };
        for (i, lane) in lanes.iter_mut().enumerate() {
            let Some((sha, color)) = *lane else { continue };
            if sha == c.sha {
                row.upper.push(Edge {
                    from: i,
                    to: at,
                    color,
                });
                *lane = None;
            } else {
                row.upper.push(Edge {
                    from: i,
                    to: i,
                    color,
                });
                row.lower.push(Edge {
                    from: i,
                    to: i,
                    color,
                });
            }
        }
        for (n, parent) in c.parents.iter().enumerate() {
            let found = lanes.iter().enumerate().find_map(|(i, l)| {
                l.filter(|(sha, _)| sha == parent)
                    .map(|(_, color)| (i, color))
            });
            let (to, color) = match found {
                // A second parent that already has a lane joins it, in its colour.
                Some(found) if n > 0 => found,
                // The first parent carries this lane on, unless a lane further left
                // already leads there: then the branch ends here, in its own colour.
                Some((i, _)) if i < at => (i, color),
                _ if n == 0 => {
                    lanes[at] = Some((parent, color));
                    (at, color)
                }
                _ => {
                    let i = free(&mut lanes, at + 1);
                    lanes[i] = Some((parent, colors));
                    colors += 1;
                    (i, colors - 1)
                }
            };
            row.lower.push(Edge {
                from: at,
                to,
                color,
            });
        }
        while lanes.last() == Some(&None) {
            lanes.pop();
        }
        rows.push(row);
    }
    rows
}

/// The first empty lane from `start` on, opening one if they are all taken.
fn free(lanes: &mut Vec<Option<(&str, usize)>>, start: usize) -> usize {
    let found = (start..lanes.len()).find(|&i| lanes[i].is_none());
    found.unwrap_or_else(|| {
        lanes.push(None);
        lanes.len() - 1
    })
}

/// The width every row's graph needs, so the messages line up.
pub(super) fn width(rows: &[GraphRow]) -> f32 {
    let widest = rows
        .iter()
        .flat_map(|r| r.upper.iter().chain(&r.lower))
        .map(|e| e.from.max(e.to))
        .chain(rows.iter().map(|r| r.lane))
        .max()
        .unwrap_or(0);
    (widest + 1).min(LANES) as f32 * LANE
}

fn hue(color: usize) -> u32 {
    let t = th();
    let hues = [t.blue, t.purple, t.green, t.amber, t.red];
    hues[color % hues.len()]
}

pub(super) fn draw(row: GraphRow, width: f32) -> impl IntoElement {
    canvas(
        |_, _, _| (),
        move |bounds, _, window, _| {
            let x =
                |lane: usize| bounds.origin.x + px(lane.min(LANES - 1) as f32 * LANE + LANE / 2.);
            let top = bounds.origin.y;
            let middle = top + px(ROW / 2.);
            let bottom = top + px(ROW);
            let halves = [(&row.upper, top, middle), (&row.lower, middle, bottom)];
            for (edges, start, end) in halves {
                for edge in edges {
                    let mut path = PathBuilder::stroke(px(1.5));
                    let (from, to) = (point(x(edge.from), start), point(x(edge.to), end));
                    path.move_to(from);
                    if edge.from == edge.to {
                        path.line_to(to);
                    } else {
                        let bend = start + px(ROW / 4.);
                        path.cubic_bezier_to(to, point(from.x, bend), point(to.x, bend));
                    }
                    if let Ok(path) = path.build() {
                        window.paint_path(path, rgb(hue(edge.color)));
                    }
                }
            }
            // A merge is a ring, an ordinary commit a solid dot.
            let color = rgb(hue(row.color));
            let fill = if row.merge { rgb(th().card) } else { color };
            let dot = Bounds::new(
                point(x(row.lane) - px(DOT / 2.), middle - px(DOT / 2.)),
                size(px(DOT), px(DOT)),
            );
            window.paint_quad(quad(
                dot,
                px(DOT / 2.),
                fill,
                px(1.5),
                color,
                BorderStyle::Solid,
            ));
        },
    )
    .flex_none()
    .w(px(width))
    .h(px(ROW))
}

#[cfg(test)]
mod tests {
    use super::{layout, width, Edge, LANE};
    use crate::model::Commit;

    fn make(sha: &str, parents: &[&str]) -> Commit {
        Commit {
            sha: sha.into(),
            parents: parents.iter().map(|p| p.to_string()).collect(),
            ..Default::default()
        }
    }

    fn edge(from: usize, to: usize, color: usize) -> Edge {
        Edge { from, to, color }
    }

    #[test]
    fn fork_and_join() {
        let rows = layout(&[
            make("m", &["a", "b"]),
            make("a", &["p"]),
            make("b", &["p"]),
            make("p", &[]),
        ]);
        let lanes: Vec<usize> = rows.iter().map(|r| r.lane).collect();
        assert_eq!(lanes, [0, 0, 1, 0]);
        assert_eq!(rows[0].lower, [edge(0, 0, 0), edge(0, 1, 1)]);
        // The branch turns back into the main line below its own last commit.
        assert_eq!(rows[2].lower, [edge(0, 0, 0), edge(1, 0, 1)]);
        assert_eq!(rows[3].upper, [edge(0, 0, 0)]);
        assert_eq!(width(&rows), 2. * LANE);
    }

    #[test]
    fn branches_merged_in_turn_stay_narrow() {
        let rows = layout(&[
            make("m2", &["m1", "f2"]),
            make("f2", &["m1"]),
            make("m1", &["m0", "f1"]),
            make("f1", &["m0"]),
            make("m0", &[]),
        ]);
        let lanes: Vec<usize> = rows.iter().map(|r| r.lane).collect();
        assert_eq!(lanes, [0, 1, 0, 1, 0]);
        assert_eq!(width(&rows), 2. * LANE);
    }
}
