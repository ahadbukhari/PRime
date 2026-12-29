//! A dialog of a few fields, and the parts the newer pages share.

use super::controls::*;
use super::theme::th;
use crate::app::Main;
use gpui_kit::component::input::{Input, InputState, Textarea, TextareaState};
use gpui_kit::prelude::FluentBuilder;
use gpui_kit::*;
use serde_json::Value;
use std::rc::Rc;

/// One thing to ask for.
pub enum Ask {
    Line(&'static str, String),
    Area(&'static str, String),
    /// Label, the choices as value and text, and the value chosen at first.
    Pick(String, Vec<(String, String)>, String),
}

enum Control {
    Line(Entity<InputState>),
    Area(Entity<TextareaState>),
    Pick(Vec<(String, String)>, String),
}

pub struct Field {
    label: String,
    control: Control,
}

pub type Submit = Rc<dyn Fn(&mut Main, Vec<String>, &mut Context<Main>)>;

pub struct Form {
    pub title: String,
    pub note: String,
    pub button: String,
    pub danger: bool,
    /// Room for a long text, such as a file.
    pub tall: bool,
    pub fields: Vec<Field>,
    pub submit: Submit,
}

impl Form {
    pub fn answers(&self, cx: &App) -> Vec<String> {
        self.fields
            .iter()
            .map(|f| match &f.control {
                Control::Line(state) => state.read(cx).value().trim().to_string(),
                Control::Area(state) => state.read(cx).value().to_string(),
                Control::Pick(_, chosen) => chosen.clone(),
            })
            .collect()
    }
}

/// `value` of a JSON field as text, empty when it is missing.
pub fn s(value: &Value) -> String {
    match value {
        Value::String(text) => text.clone(),
        Value::Null => String::new(),
        other => other.to_string(),
    }
}

pub fn rows(value: &Value) -> Vec<Value> {
    value.as_array().cloned().unwrap_or_default()
}

pub fn when(value: &Value) -> String {
    ago(value.as_str().and_then(|t| t.parse().ok()))
}

/// A heading with what can be done on the right.
pub fn heading(text: &str, actions: Vec<AnyElement>) -> Div {
    div()
        .flex()
        .flex_wrap()
        .items_center()
        .gap(px(8.))
        .child(
            div()
                .flex_1()
                .min_w_0()
                .font_weight(FontWeight::SEMIBOLD)
                .child(text.to_string()),
        )
        .children(actions)
}

/// One row of a list: what it is, something quieter under it, and what can be done with it.
pub fn entry(title: String, under: String, actions: Vec<AnyElement>) -> Div {
    let t = th();
    div()
        .flex()
        .flex_none()
        .items_center()
        .gap(px(8.))
        .py(px(5.))
        .border_b_1()
        .border_color(rgba(t.line))
        .child(
            div()
                .flex_1()
                .min_w_0()
                .child(div().truncate().child(title))
                .when(!under.is_empty(), |d| d.child(faint(under).truncate())),
        )
        .children(actions)
}

/// What to show while a list is being read, or when it couldn't be, or is empty.
pub fn standing(found: &Option<Value>, error: &Option<String>, empty: &str) -> Option<Div> {
    match (found, error) {
        (_, Some(error)) => Some(problem(error)),
        (None, None) => Some(busy()),
        (Some(value), None) => value
            .as_array()
            .is_some_and(|a| a.is_empty())
            .then(|| muted(empty.to_string()).p(px(8.))),
    }
}

impl Main {
    /// A plain button for a row or a heading.
    pub(super) fn small(
        &self,
        id: impl Into<ElementId>,
        text: impl Into<SharedString>,
        cx: &mut Context<Self>,
        press: impl Fn(&mut Self, &mut Window, &mut Context<Self>) + 'static,
    ) -> AnyElement {
        let text: SharedString = text.into();
        self.button(id, Btn::new(text).busy(self.writing), cx, press)
            .into_any_element()
    }

    /// A button that asks first, then changes something on GitHub.
    pub(super) fn sure(
        &self,
        id: impl Into<ElementId>,
        text: &'static str,
        question: String,
        done: &'static str,
        cx: &mut Context<Self>,
        work: impl Fn(&crate::github::Client) -> Result<(), crate::github::Error>
            + Send
            + Sync
            + 'static,
    ) -> AnyElement {
        let work = std::sync::Arc::new(work);
        self.small(id, text, cx, move |this, _, _| {
            let work = work.clone();
            this.confirm(text, question.clone(), text, move |this, cx| {
                let work = work.clone();
                this.act(cx, done, move |c| work(c));
            });
        })
    }

    #[allow(clippy::too_many_arguments)]
    pub(super) fn ask(
        &mut self,
        title: impl Into<String>,
        button: impl Into<String>,
        note: impl Into<String>,
        asks: Vec<Ask>,
        window: &mut Window,
        cx: &mut Context<Self>,
        submit: impl Fn(&mut Self, Vec<String>, &mut Context<Self>) + 'static,
    ) {
        let mut tall = false;
        let fields = asks
            .into_iter()
            .map(|ask| {
                let mut line = |value: String| {
                    Control::Line(cx.new(|cx| {
                        let mut state = InputState::new(window, cx);
                        state.set_value(value, window, cx);
                        state
                    }))
                };
                let (label, control) = match ask {
                    Ask::Line(label, value) => (label.to_string(), line(value)),
                    Ask::Area(label, value) => {
                        tall |= value.lines().count() > 8;
                        let state = cx.new(|cx| TextareaState::new(window, cx));
                        super::set_area(&state, &value, window, cx);
                        (label.to_string(), Control::Area(state))
                    }
                    Ask::Pick(label, choices, chosen) => (label, Control::Pick(choices, chosen)),
                };
                Field { label, control }
            })
            .collect();
        self.open_form(
            Form {
                title: title.into(),
                note: note.into(),
                button: button.into(),
                danger: false,
                tall,
                fields,
                submit: Rc::new(submit),
            },
            cx,
        );
    }

    pub(super) fn form_rows(
        &mut self,
        form: &Form,
        serial: u64,
        cx: &mut Context<Self>,
    ) -> Vec<AnyElement> {
        let mut rows = Vec::new();
        if !form.note.is_empty() {
            rows.push(muted(form.note.clone()).into_any_element());
        }
        for (index, field) in form.fields.iter().enumerate() {
            let control = match &field.control {
                Control::Line(state) => Input::new(state).into_any_element(),
                Control::Area(state) => Textarea::new(state)
                    .h(px(if form.tall { 420. } else { 180. }))
                    .into_any_element(),
                Control::Pick(choices, chosen) => {
                    let mut row = div().flex().flex_wrap().gap(px(6.));
                    for (at, (value, text)) in choices.iter().enumerate() {
                        let (value, on) = (value.clone(), value == chosen);
                        row = row.child(self.button(
                            ("pick-field", index * 1000 + at),
                            Btn::new(text.clone()).on(on),
                            cx,
                            move |this, _, _| this.pick_answer(serial, index, value.clone()),
                        ));
                    }
                    row.into_any_element()
                }
            };
            rows.push(
                div()
                    .flex()
                    .flex_col()
                    .flex_none()
                    .gap(px(4.))
                    .when(!field.label.is_empty(), |d| {
                        d.child(faint(field.label.clone()))
                    })
                    .child(control)
                    .into_any_element(),
            );
        }
        rows
    }
}

impl Form {
    pub fn choose(&mut self, field: usize, value: String) {
        if let Some(Control::Pick(_, chosen)) = self.fields.get_mut(field).map(|f| &mut f.control) {
            *chosen = value;
        }
    }
}
