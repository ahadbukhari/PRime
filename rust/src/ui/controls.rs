//! The small pieces every page is made of.

use super::theme::th;
use crate::app::Main;
use crate::model::{CiStatus, Date, ItemKind, ItemState, RunState, WorkItem};
use chrono::Utc;
use gpui_kit::component::tooltip::Tooltip;
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;
use std::time::Duration;

pub fn icon(name: &str, size: f32, color: u32) -> Svg {
    svg()
        .path(SharedString::from(format!("icons/{name}.svg")))
        .flex_none()
        .size(px(size))
        .text_color(rgb(color))
}

pub fn spinner(color: u32) -> impl IntoElement {
    icon("spinner", 14., color).with_animation(
        "spin",
        Animation::new(Duration::from_millis(900)).repeat(),
        |svg, turn| svg.with_transformation(Transformation::rotate(percentage(turn))),
    )
}

pub fn dot(color: u32) -> Div {
    div().flex_none().size(px(7.)).rounded_full().bg(rgb(color))
}

pub fn chip(text: impl Into<SharedString>, color: Option<u32>) -> Div {
    let t = th();
    div()
        .flex_none()
        .px(px(8.))
        .py(px(1.))
        .rounded(px(6.))
        .border_1()
        .text_size(px(11.))
        .font_weight(FontWeight::SEMIBOLD)
        .map(|d| match color {
            Some(color) => d
                .text_color(rgb(color))
                .bg(rgba(color << 8 | 0x24))
                .border_color(rgba(color << 8 | 0x40)),
            None => d.bg(rgba(t.raise_2)).border_color(rgba(t.line)),
        })
        .child(text.into())
}

/// A colour GitHub gives as six hex digits, with or without `#`.
pub fn hex(color: &str) -> Option<u32> {
    u32::from_str_radix(color.trim_start_matches('#'), 16).ok()
}

/// A label in its own colour: GitHub's, or the named ones of a Projects field.
pub fn label_chip(name: &str, color: &str) -> Div {
    let t = th();
    let color = match color {
        "GRAY" => t.text_3,
        "BLUE" => t.blue,
        "GREEN" => t.green,
        "YELLOW" | "ORANGE" => t.amber,
        "RED" | "PINK" => t.red,
        "PURPLE" => t.purple,
        other => hex(other).unwrap_or(t.text_3),
    };
    div()
        .flex()
        .flex_none()
        .items_center()
        .gap(px(5.))
        .px(px(8.))
        .py(px(1.))
        .rounded_full()
        .border_1()
        .border_color(rgba(color << 8 | 0x80))
        .bg(rgba(color << 8 | 0x22))
        .text_size(px(11.))
        .child(dot(color))
        .child(name.to_string())
}

pub fn title(text: &str) -> Div {
    div()
        .min_w_0()
        .truncate()
        .font_family("Inter Display")
        .font_weight(FontWeight::SEMIBOLD)
        .text_size(px(17.))
        .child(text.to_string())
}

pub fn muted(text: impl Into<SharedString>) -> Div {
    div().text_color(rgb(th().text_2)).child(text.into())
}

pub fn faint(text: impl Into<SharedString>) -> Div {
    div()
        .text_size(px(11.))
        .text_color(rgb(th().text_3))
        .child(text.into())
}

pub fn card() -> Div {
    let t = th();
    div()
        .flex()
        .flex_col()
        .min_h_0()
        .rounded(px(14.))
        .bg(rgb(t.card))
        .border_1()
        .border_color(rgba(t.line))
}

/// A card inside a page, sized by what it holds.
pub fn panel() -> Div {
    card().flex_none().p(px(14.)).gap(px(8.))
}

/// A heading above a list or a part of a page.
pub fn label(text: impl Into<SharedString>) -> Div {
    div()
        .flex_none()
        .px(px(12.))
        .pt(px(10.))
        .pb(px(4.))
        .text_size(px(10.5))
        .font_weight(FontWeight::SEMIBOLD)
        .text_color(rgb(th().text_3))
        .child(text.into())
}

/// What a page says while it has nothing to show. Buttons are added as children.
pub fn empty(image: &str, head: &str, text: &str) -> Div {
    let t = th();
    div()
        .flex()
        .flex_col()
        .flex_1()
        .min_w_0()
        .items_center()
        .justify_center()
        .gap(px(10.))
        .p(px(30.))
        .child(icon(image, 30., t.text_3))
        .child(title(head))
        .when(!text.is_empty(), |d| {
            d.child(
                div()
                    .max_w(px(460.))
                    .text_center()
                    .text_color(rgb(t.text_2))
                    .child(text.to_string()),
            )
        })
}

pub fn busy() -> Div {
    div()
        .flex()
        .flex_none()
        .items_center()
        .justify_center()
        .gap(px(8.))
        .p(px(14.))
        .child(spinner(th().text_3))
        .child(faint("Loading…"))
}

pub fn problem(message: &str) -> Div {
    let t = th();
    div()
        .flex()
        .flex_none()
        .items_start()
        .gap(px(8.))
        .p(px(10.))
        .rounded(px(9.))
        .bg(rgba(t.red << 8 | 0x1c))
        .child(icon("warning", 14., t.red))
        .child(div().flex_1().min_w_0().child(message.to_string()))
}

/// How long ago, in a few characters.
pub fn ago(date: Option<Date>) -> String {
    let Some(date) = date else {
        return String::new();
    };
    let seconds = (Utc::now() - date).num_seconds().max(0);
    match seconds {
        0..60 => "now".into(),
        60..3600 => format!("{}m ago", seconds / 60),
        3600..86_400 => format!("{}h ago", seconds / 3600),
        86_400..2_592_000 => format!("{}d ago", seconds / 86_400),
        _ => date.format("%-d %b %Y").to_string(),
    }
}

pub fn elapsed(from: Option<Date>, to: Option<Date>) -> String {
    let Some(from) = from else {
        return String::new();
    };
    let seconds = (to.unwrap_or_else(Utc::now) - from).num_seconds().max(0);
    if seconds < 60 {
        format!("{seconds}s")
    } else {
        format!("{}m {}s", seconds / 60, seconds % 60)
    }
}

pub fn ci_color(status: CiStatus) -> Option<u32> {
    let t = th();
    match status {
        CiStatus::Success => Some(t.green),
        CiStatus::Failure => Some(t.red),
        CiStatus::Pending => Some(t.amber),
        CiStatus::None => None,
    }
}

pub fn run_color(state: RunState) -> u32 {
    let t = th();
    match state {
        RunState::Success => t.green,
        RunState::Failure => t.red,
        RunState::Running | RunState::Queued => t.amber,
        _ => t.text_3,
    }
}

/// The icon and colour that say what an item is and how it stands.
pub fn item_icon(item: &WorkItem) -> Svg {
    let t = th();
    let color = match item.state {
        _ if item.is_draft => t.text_3,
        ItemState::Open => t.green,
        ItemState::Merged => t.purple,
        ItemState::Closed => t.red,
    };
    let image = if item.kind == ItemKind::PullRequest {
        "pr"
    } else {
        "issue"
    };
    icon(image, 15., color)
}

/// How a button looks and whether it can be pressed. Without a label it is a square with its icon.
pub struct Btn {
    label: SharedString,
    icon: Option<&'static str>,
    tip: Option<SharedString>,
    primary: bool,
    danger: bool,
    on: bool,
    busy: bool,
    pub enabled: bool,
}

impl Btn {
    pub fn new(label: impl Into<SharedString>) -> Self {
        Self {
            label: label.into(),
            icon: None,
            tip: None,
            primary: false,
            danger: false,
            on: false,
            busy: false,
            enabled: true,
        }
    }

    pub fn square(icon: &'static str, tip: impl Into<SharedString>) -> Self {
        let mut button = Self::new("").icon(icon);
        button.tip = Some(tip.into());
        button
    }

    pub fn icon(mut self, icon: &'static str) -> Self {
        self.icon = Some(icon);
        self
    }

    pub fn tip(mut self, tip: impl Into<SharedString>) -> Self {
        self.tip = Some(tip.into());
        self
    }

    pub fn primary(mut self) -> Self {
        self.primary = true;
        self
    }

    pub fn danger(mut self) -> Self {
        self.danger = true;
        self
    }

    /// A button that stays pressed while what it stands for is on.
    pub fn on(mut self, on: bool) -> Self {
        self.on = on;
        self
    }

    pub fn busy(mut self, busy: bool) -> Self {
        self.busy = busy;
        self
    }

    pub fn enabled(mut self, enabled: bool) -> Self {
        self.enabled = enabled;
        self
    }

    /// The button as it looks, with nothing to happen on a press yet.
    fn draw(self, id: impl Into<ElementId>) -> Stateful<Div> {
        let t = th();
        let live = self.enabled && !self.busy;
        let ink = if self.primary {
            t.accent_ink
        } else if self.danger {
            t.red
        } else {
            t.text
        };
        let square = self.label.is_empty();
        let tip = self.tip;
        let name = tip.clone().unwrap_or_else(|| self.label.clone());
        div()
            .id(id)
            .role(Role::Button)
            .aria_label(name)
            .flex()
            .flex_none()
            .items_center()
            .justify_center()
            .gap(px(6.))
            .h(px(28.))
            .map(|d| if square { d.w(px(28.)) } else { d.px(px(11.)) })
            .rounded(px(8.))
            .border_1()
            .font_weight(FontWeight::SEMIBOLD)
            .text_size(px(12.))
            .text_color(rgb(ink))
            .border_color(rgba(t.line_2))
            .when(self.primary, |d| {
                d.bg(rgb(t.accent)).border_color(rgb(t.accent))
            })
            .when(self.on, |d| d.bg(rgba(t.raise_3)))
            .when(!live, |d| d.opacity(0.45))
            .when(live, |d| d.cursor_pointer().hover(|d| d.opacity(0.75)))
            .when(self.busy, |d| d.child(spinner(ink)))
            .when_some(self.icon.filter(|_| !self.busy), |d, image| {
                d.child(icon(image, 14., ink))
            })
            .when(!square, |d| d.child(self.label))
            .when_some(tip, |d, tip| {
                d.tooltip(move |window, cx| Tooltip::new(tip.clone()).build(window, cx))
            })
            // A button on the title bar or on a row is not a press on what it sits on.
            .on_mouse_down(MouseButton::Left, |_, _, cx| cx.stop_propagation())
    }
}

impl Main {
    pub(super) fn button(
        &self,
        id: impl Into<ElementId>,
        button: Btn,
        cx: &mut Context<Self>,
        press: impl Fn(&mut Self, &mut Window, &mut Context<Self>) + 'static,
    ) -> Stateful<Div> {
        let live = button.enabled && !button.busy;
        button.draw(id).when(live, |d| {
            d.on_click(cx.listener(move |this, _, window, cx| {
                cx.stop_propagation();
                press(this, window, cx);
                cx.notify();
            }))
        })
    }

    /// Something that can be pressed and looks only as it is drawn.
    pub(super) fn pressable(
        &self,
        id: impl Into<ElementId>,
        cx: &mut Context<Self>,
        press: impl Fn(&mut Self, &mut Window, &mut Context<Self>) + 'static,
    ) -> Stateful<Div> {
        div()
            .id(id)
            .role(Role::Button)
            .cursor_pointer()
            .on_click(cx.listener(move |this, _, window, cx| {
                cx.stop_propagation();
                press(this, window, cx);
                cx.notify();
            }))
    }

    /// A button that drops a list under itself.
    pub(super) fn drop_down(
        &self,
        name: &'static str,
        button: Btn,
        items: Vec<AnyElement>,
        cx: &mut Context<Self>,
    ) -> Div {
        let t = th();
        let open = self.menu == Some(name);
        let press = self.button(name, button.on(open), cx, move |this, _, _| {
            this.menu = if this.menu == Some(name) {
                None
            } else {
                Some(name)
            };
        });
        div().flex_none().child(press).when(open, |d| {
            d.child(deferred(
                anchored().snap_to_window_with_margin(px(8.)).child(
                    div()
                        .id("menu")
                        .flex()
                        .flex_col()
                        .mt(px(4.))
                        .w(px(280.))
                        .max_h(px(320.))
                        .overflow_y_scroll()
                        .p(px(5.))
                        .rounded(px(11.))
                        .bg(rgb(t.card))
                        .border_1()
                        .border_color(rgba(t.line_2))
                        .shadow_lg()
                        .occlude()
                        .on_mouse_down_out(cx.listener(|this, _, _, cx| {
                            this.menu = None;
                            cx.notify();
                        }))
                        .children(items),
                ),
            ))
        })
    }

    /// A row of a drop-down, ticked when it is the one chosen.
    pub(super) fn menu_row(
        &self,
        id: impl Into<ElementId>,
        chosen: bool,
        text: impl Into<SharedString>,
        cx: &mut Context<Self>,
        press: impl Fn(&mut Self, &mut Window, &mut Context<Self>) + 'static,
    ) -> AnyElement {
        let t = th();
        let text = text.into();
        div()
            .id(id)
            .role(Role::Button)
            .aria_label(text.clone())
            .flex()
            .flex_none()
            .items_center()
            .gap(px(9.))
            .min_h(px(30.))
            .px(px(9.))
            .rounded(px(7.))
            .cursor_pointer()
            .hover(|d| d.bg(rgba(t.raise_2)))
            .on_click(cx.listener(move |this, _, window, cx| {
                cx.stop_propagation();
                this.menu = None;
                press(this, window, cx);
                cx.notify();
            }))
            .child(
                div()
                    .w(px(14.))
                    .when(chosen, |d| d.child(icon("check", 14., t.text_2))),
            )
            .child(div().flex_1().min_w_0().truncate().child(text))
            .into_any_element()
    }

    /// A choice of a few, side by side.
    pub(super) fn segments<V: Copy + PartialEq + 'static>(
        &self,
        name: &'static str,
        choices: &[(V, &str)],
        current: V,
        cx: &mut Context<Self>,
        pick: impl Fn(&mut Self, V, &mut Window, &mut Context<Self>) + Clone + 'static,
    ) -> Div {
        self.counted_segments(name, choices, current, |_| None, cx, pick)
    }

    pub(super) fn counted_segments<V: Copy + PartialEq + 'static>(
        &self,
        name: &'static str,
        choices: &[(V, &str)],
        current: V,
        count: impl Fn(V) -> Option<i64>,
        cx: &mut Context<Self>,
        pick: impl Fn(&mut Self, V, &mut Window, &mut Context<Self>) + Clone + 'static,
    ) -> Div {
        let t = th();
        let parts = choices.iter().enumerate().map(|(index, &(value, text))| {
            let pick = pick.clone();
            let on = value == current;
            self.pressable((name, index), cx, move |this, window, cx| {
                pick(this, value, window, cx)
            })
            .px(px(10.))
            .py(px(3.))
            .rounded(px(6.))
            .text_size(px(12.))
            .font_weight(FontWeight::SEMIBOLD)
            .text_color(rgb(if on { t.text } else { t.text_3 }))
            .when(on, |d| d.bg(rgba(t.raise_3)))
            .flex()
            .items_center()
            .gap(px(5.))
            .child(text.to_string())
            .children(count(value).map(|n| {
                chip(n.to_string(), (n > 0 && on).then_some(t.accent_text))
                    .px(px(5.))
                    .py(px(0.))
                    .rounded_full()
            }))
        });
        div()
            .flex()
            .flex_none()
            .flex_wrap()
            .gap(px(2.))
            .p(px(2.))
            .rounded(px(8.))
            .border_1()
            .border_color(rgba(t.line))
            .children(parts)
    }

    /// A picture of a person: theirs once it has arrived, their initial until then.
    pub(super) fn avatar(&mut self, login: &str, size: f32, cx: &mut Context<Self>) -> Div {
        let t = th();
        let holder = div()
            .flex_none()
            .size(px(size))
            .rounded_full()
            .overflow_hidden();
        match self.picture(login, cx) {
            Some(image) => holder.child(img(image).size_full().rounded_full()),
            None => holder
                .flex()
                .items_center()
                .justify_center()
                .bg(rgba(t.raise_3))
                .text_size(px(size * 0.5))
                .font_weight(FontWeight::SEMIBOLD)
                .child(
                    login
                        .chars()
                        .next()
                        .unwrap_or('?')
                        .to_uppercase()
                        .to_string(),
                ),
        }
    }
}

/// One row of a list. The press and anything else are added by the caller.
pub fn list_row(
    id: impl Into<ElementId>,
    lead: impl IntoElement,
    head: &str,
    under: String,
    selected: bool,
) -> Stateful<Div> {
    let t = th();
    div()
        .id(id)
        .role(Role::Button)
        .aria_label(SharedString::from(format!("{head} {under}")))
        .flex()
        .flex_none()
        .items_center()
        .gap(px(9.))
        .min_h(px(42.))
        .mx(px(6.))
        .px(px(9.))
        .py(px(5.))
        .rounded(px(9.))
        .cursor_pointer()
        .when(selected, |d| d.bg(rgba(t.raise_2)))
        .hover(|d| d.bg(rgba(t.raise_2)))
        .child(lead)
        .child(
            div()
                .flex()
                .flex_col()
                .flex_1()
                .min_w_0()
                .child(
                    div()
                        .truncate()
                        .font_weight(FontWeight::MEDIUM)
                        .child(head.to_string()),
                )
                .when(!under.is_empty(), |d| {
                    d.child(
                        div()
                            .truncate()
                            .text_size(px(11.))
                            .text_color(rgb(t.text_3))
                            .child(under),
                    )
                }),
        )
}
