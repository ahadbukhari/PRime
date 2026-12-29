//! Quick open (⌘K): typed references, scoring, and the search budget.

use crate::model::{ItemKind, Repo, WorkItem};
use std::time::{Duration, Instant};

/// `owner/name`, `owner/name#12`, `#12` or a github.com address.
#[derive(Clone, Debug, PartialEq)]
pub struct Reference {
    pub owner: String,
    pub name: String,
    pub number: Option<i64>,
    pub kind: Option<ItemKind>,
}

impl Reference {
    pub fn parse(text: &str, current_repo: Option<&str>) -> Option<Self> {
        let value = text.trim();
        let number_in = |t: &str| {
            let digits = !t.is_empty() && t.len() <= 10 && t.bytes().all(|b| b.is_ascii_digit());
            digits
                .then(|| t.parse::<i32>().ok())
                .flatten()
                .filter(|n| *n > 0)
                .map(i64::from)
        };
        let (mut number, mut kind) = (None, None);
        let path: Vec<String>;
        if value.starts_with("http://") || value.starts_with("https://") {
            let rest = value.split_once("://")?.1.split(['?', '#']).next()?;
            let mut parts = rest.split('/').filter(|p| !p.is_empty());
            if !parts
                .next()?
                .eq_ignore_ascii_case(&crate::github::web_host())
            {
                return None;
            }
            path = parts.map(str::to_string).collect();
            if path.len() >= 4 && (path[2] == "pull" || path[2] == "issues") {
                number = Some(number_in(&path[3])?);
                kind = Some(if path[2] == "pull" {
                    ItemKind::PullRequest
                } else {
                    ItemKind::Issue
                });
            } else if path.len() != 2 {
                return None;
            }
        } else {
            let parts: Vec<&str> = value.split('#').collect();
            if parts.len() > 2 {
                return None;
            }
            if parts.len() == 2 {
                number = Some(number_in(parts[1])?);
            }
            let given = if parts[0].is_empty() {
                current_repo.unwrap_or("")
            } else {
                parts[0]
            };
            path = given.split('/').map(str::to_string).collect();
            if path.len() != 2 {
                return None;
            }
        }
        let (owner, name) = (path.first()?.clone(), path.get(1)?.clone());
        crate::model::is_repository_name(&format!("{owner}/{name}")).then_some(Self {
            owner,
            name,
            number,
            kind,
        })
    }

    pub fn repo(&self) -> String {
        format!("{}/{}", self.owner, self.name)
    }

    pub fn matches(&self, item: &WorkItem) -> bool {
        Some(item.number) == self.number
            && item.repo.eq_ignore_ascii_case(&self.repo())
            && self.kind.is_none_or(|k| k == item.kind)
    }
}

pub fn words(query: &str) -> Vec<String> {
    query
        .to_lowercase()
        .split_whitespace()
        .map(str::to_string)
        .collect()
}

fn starts_a_word(text: &str, word: &str) -> bool {
    text.split(|c: char| !c.is_alphanumeric())
        .any(|w| w.starts_with(word))
}

fn subsequence(word: &str, text: &str) -> bool {
    let mut rest = text.chars();
    word.chars().all(|c| rest.any(|r| r == c))
}

pub fn score_repo(repo: &Repo, words: &[String]) -> Option<u32> {
    let (name, full) = (repo.name().to_lowercase(), repo.full_name.to_lowercase());
    let description = repo.description.to_lowercase();
    words.iter().try_fold(0, |sum, word| {
        let points = if name == *word || full == *word {
            100
        } else if name.starts_with(word) {
            80
        } else if full.starts_with(word) {
            70
        } else if starts_a_word(&name, word) {
            60
        } else if full.contains(word) {
            50
        } else if description.contains(word) {
            20
        } else if word.len() > 1 && subsequence(word, &full) {
            10
        } else {
            return None;
        };
        Some(sum + points)
    })
}

pub fn score_item(item: &WorkItem, words: &[String]) -> Option<u32> {
    let (title, repo) = (item.title.to_lowercase(), item.repo.to_lowercase());
    let (number, author) = (item.number.to_string(), item.author.to_lowercase());
    words.iter().try_fold(0, |sum, word| {
        let points = if let Some((name, typed)) = word.rsplit_once('#') {
            if !(name.is_empty() || repo.contains(name)) || !number.starts_with(typed) {
                return None;
            }
            if number == typed {
                120
            } else {
                70
            }
        } else if word.bytes().all(|b| b.is_ascii_digit()) && number.starts_with(word) {
            if number == *word {
                110
            } else {
                60
            }
        } else if title.starts_with(word) {
            80
        } else if starts_a_word(&title, word) {
            60
        } else if title.contains(word) {
            50
        } else if repo.contains(word) {
            40
        } else if author.starts_with(word) {
            25
        } else if word.len() > 2 && subsequence(word, &title) {
            5
        } else {
            return None;
        };
        Some(sum + points)
    })
}

const LIMIT: usize = 20;
const WINDOW: Duration = Duration::from_secs(60);

/// At most twenty searches a minute.
#[derive(Default)]
pub struct Budget {
    sent: Vec<Instant>,
    blocked: Option<Instant>,
}

impl Budget {
    pub fn next_allowed(&self, now: Instant) -> Instant {
        let recent: Vec<&Instant> = self
            .sent
            .iter()
            .filter(|s| now.duration_since(**s) < WINDOW)
            .collect();
        let free = if recent.len() < LIMIT {
            now
        } else {
            *recent[recent.len() - LIMIT] + WINDOW
        };
        self.blocked.map_or(free, |b| free.max(b))
    }

    pub fn spend(&mut self, now: Instant) {
        self.sent.retain(|s| now.duration_since(*s) < WINDOW);
        self.sent.push(now);
    }

    pub fn block(&mut self, until: Instant) {
        self.blocked = Some(self.blocked.map_or(until, |b| b.max(until)));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn references() {
        let r = Reference::parse("https://github.com/octo/site/pull/12", None).unwrap();
        assert_eq!(
            (r.repo().as_str(), r.number, r.kind),
            ("octo/site", Some(12), Some(ItemKind::PullRequest))
        );
        assert_eq!(
            Reference::parse("#7", Some("octo/site")).unwrap().number,
            Some(7)
        );
        assert!(Reference::parse("#7", None).is_none());
        assert!(Reference::parse("https://evil.example/octo/site", None).is_none());
        assert!(Reference::parse("../site", None).is_none());
    }

    #[test]
    fn scores() {
        let item = WorkItem {
            number: 142,
            title: "Fix login redirect".into(),
            repo: "octo/website".into(),
            ..Default::default()
        };
        assert_eq!(score_item(&item, &words("#142")), Some(120));
        assert_eq!(score_item(&item, &words("login")), Some(60));
        assert_eq!(score_item(&item, &words("zebra")), None);
    }

    #[test]
    fn budget_allows_twenty_a_minute() {
        let now = Instant::now();
        let mut budget = Budget::default();
        for _ in 0..LIMIT {
            assert_eq!(budget.next_allowed(now), now);
            budget.spend(now);
        }
        assert_eq!(budget.next_allowed(now), now + WINDOW);
    }
}
