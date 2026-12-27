//! Keeping within GitHub's rate limits.

use chrono::{DateTime, Local, Utc};
use std::collections::HashMap;
use std::time::Duration;

use crate::model::Date;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Resource {
    Core,
    Graphql,
    Search,
}

impl Resource {
    pub fn of_path(path: &str) -> Self {
        if path.starts_with("/graphql") {
            Self::Graphql
        } else if path.starts_with("/search/") {
            Self::Search
        } else {
            Self::Core
        }
    }

    pub fn named(name: &str) -> Option<Self> {
        match name {
            "core" => Some(Self::Core),
            "graphql" => Some(Self::Graphql),
            "search" => Some(Self::Search),
            _ => None,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Limit {
    /// The token's allowance is used up, as opposed to too many requests at once.
    pub primary: bool,
    pub until: Date,
}

pub fn when(date: Date) -> String {
    // Rounded up to the minute, so it is never too early to try again.
    let rounded = DateTime::<Utc>::from_timestamp((date.timestamp() + 59).div_euclid(60) * 60, 0)
        .unwrap_or(date);
    let local = rounded.with_timezone(&Local);
    if local.date_naive() == Local::now().date_naive() {
        format!("at {}", local.format("%-I:%M %p"))
    } else {
        format!("on {}", local.format("%-d %b %Y at %-I:%M %p"))
    }
}

impl Limit {
    pub fn message(&self) -> String {
        let reason = if self.primary {
            "GitHub's rate limit for your token is used up."
        } else {
            "GitHub is limiting requests because too many arrived at once."
        };
        format!("{reason} Try again {}.", when(self.until))
    }
}

#[derive(Clone, Copy, Debug, Default)]
pub struct Headers {
    pub limit: Option<i64>,
    pub remaining: Option<i64>,
    pub reset: Option<Date>,
    pub resource: Option<Resource>,
    pub retry_after: Option<Duration>,
}

pub fn retry_delay(text: &str, now: Date) -> Option<Duration> {
    if let Ok(seconds) = text.trim().parse::<f64>() {
        return Some(Duration::from_secs_f64(seconds.max(0.0)));
    }
    let date = DateTime::parse_from_rfc2822(text).ok()?;
    Some(
        (date.with_timezone(&Utc) - now)
            .to_std()
            .unwrap_or_default(),
    )
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Status {
    pub paused: Option<Date>,
    pub exhausted: HashMap<Resource, Date>,
    /// Resources running low: how much slower to refresh, and until when.
    pub low: HashMap<Resource, (u32, Date)>,
}

impl Status {
    pub fn limit(&self, resources: &[Resource], now: Date) -> Option<Limit> {
        let primary = resources
            .iter()
            .filter_map(|r| self.exhausted.get(r))
            .max()
            .map(|u| Limit {
                primary: true,
                until: *u,
            });
        let secondary = self.paused.map(|u| Limit {
            primary: false,
            until: u,
        });
        [primary, secondary]
            .into_iter()
            .flatten()
            .filter(|l| l.until > now)
            .max_by_key(|l| l.until)
    }

    pub fn slowdown(&self, resources: &[Resource], now: Date) -> Option<(u32, Date)> {
        resources
            .iter()
            .filter_map(|r| self.low.get(r))
            .filter(|l| l.1 > now)
            .max()
            .copied()
    }

    /// When a background refresh is due: later while little of the allowance is left.
    pub fn next_refresh(&self, last: Date, every: Duration, resources: &[Resource]) -> Date {
        let second = chrono::Duration::seconds(1);
        if let Some(limit) = self.limit(resources, last) {
            return limit.until + second;
        }
        let every = chrono::Duration::from_std(every).unwrap_or(second);
        let usual = last + every;
        match self.slowdown(resources, last) {
            Some((factor, reset)) => usual.max((last + every * factor as i32).min(reset + second)),
            None => usual,
        }
    }
}

#[derive(Default)]
pub struct Tracker {
    allowances: HashMap<Resource, (i64, i64, Date)>,
    exhausted: HashMap<Resource, Date>,
    paused: Option<Date>,
    strikes: u32,
}

impl Tracker {
    pub fn record(
        &mut self,
        headers: Headers,
        requested: Resource,
        refused: bool,
        now: Date,
    ) -> Option<Limit> {
        let resource = headers.resource.unwrap_or(requested);
        self.note(&headers, resource, now);
        let reset = headers.reset.filter(|r| *r > now);
        let used_up = headers.remaining == Some(0);
        if let (true, Some(reset)) = (used_up, reset) {
            let kept = self.exhausted.entry(resource).or_insert(reset);
            *kept = (*kept).max(reset);
        }
        if !refused {
            if self.paused.is_none_or(|p| p <= now) {
                self.strikes = 0;
            }
            return None;
        }
        let asked = headers
            .retry_after
            .and_then(|d| chrono::Duration::from_std(d).ok())
            .map(|d| now + d);
        if used_up {
            let until = [asked, reset]
                .into_iter()
                .flatten()
                .max()
                .unwrap_or(now + chrono::Duration::seconds(60));
            let kept = self.exhausted.entry(resource).or_insert(until);
            *kept = (*kept).max(until);
            return Some(Limit {
                primary: true,
                until: *kept,
            });
        }
        let until = asked
            .or(self.paused.filter(|p| *p > now))
            .unwrap_or_else(|| {
                let wait = (60i64 << self.strikes.min(4)).min(15 * 60);
                self.strikes += 1;
                now + chrono::Duration::seconds(wait)
            });
        let paused = self.paused.map_or(until, |p| p.max(until));
        self.paused = Some(paused);
        Some(Limit {
            primary: false,
            until: paused,
        })
    }

    pub fn status(&self) -> Status {
        let low = self
            .allowances
            .iter()
            .filter(|(_, a)| a.0 > 0)
            .filter_map(|(r, (limit, remaining, reset))| {
                let share = *remaining as f64 / *limit as f64;
                (share < 0.2).then_some((*r, (if share < 0.05 { 10 } else { 3 }, *reset)))
            })
            .collect();
        Status {
            paused: self.paused,
            exhausted: self.exhausted.clone(),
            low,
        }
    }

    fn note(&mut self, headers: &Headers, resource: Resource, now: Date) {
        let (Some(limit), Some(mut remaining), Some(reset)) =
            (headers.limit, headers.remaining, headers.reset)
        else {
            return;
        };
        if reset <= now {
            return;
        }
        if let Some((_, old_remaining, old_reset)) = self.allowances.get(&resource) {
            if reset < *old_reset {
                return;
            }
            if reset == *old_reset {
                remaining = remaining.min(*old_remaining);
            }
        }
        self.allowances.insert(resource, (limit, remaining, reset));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn used_up_allowance_blocks_until_reset() {
        let now = Utc::now();
        let reset = now + chrono::Duration::minutes(10);
        let mut tracker = Tracker::default();
        let headers = Headers {
            limit: Some(5000),
            remaining: Some(0),
            reset: Some(reset),
            ..Default::default()
        };
        let limit = tracker.record(headers, Resource::Core, true, now).unwrap();
        assert!(limit.primary);
        assert_eq!(limit.until, reset);
        assert!(tracker.status().limit(&[Resource::Core], now).is_some());
        assert!(tracker.status().limit(&[Resource::Graphql], now).is_none());
    }

    #[test]
    fn unexplained_refusals_wait_longer_each_time() {
        let now = Utc::now();
        let mut tracker = Tracker::default();
        let first = tracker
            .record(Headers::default(), Resource::Core, true, now)
            .unwrap();
        assert_eq!((first.until - now).num_seconds(), 60);
        let second = tracker
            .record(Headers::default(), Resource::Core, true, first.until)
            .unwrap();
        assert_eq!((second.until - first.until).num_seconds(), 120);
    }

    #[test]
    fn refreshing_slows_while_little_is_left() {
        let now = Utc::now();
        let status = Status {
            low: [(Resource::Graphql, (3, now + chrono::Duration::hours(1)))].into(),
            ..Default::default()
        };
        let due = status.next_refresh(now, Duration::from_secs(120), &[Resource::Graphql]);
        assert_eq!((due - now).num_seconds(), 360);
    }
}
