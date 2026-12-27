//! The inputs a manually started workflow asks for, read from its YAML.

#[derive(Clone, Default, Debug)]
pub struct Input {
    pub name: String,
    pub description: String,
    pub required: bool,
    pub kind: String,
    pub options: Vec<String>,
    pub default: String,
}

fn indent(line: &str) -> usize {
    line.len() - line.trim_start_matches(' ').len()
}

fn content(line: &str) -> &str {
    let text = line.trim();
    let text = text.split(" #").next().unwrap_or("").trim_end();
    if text.starts_with('#') {
        ""
    } else {
        text
    }
}

fn value(text: &str) -> String {
    let v = text.trim();
    for quote in ['"', '\''] {
        if v.len() >= 2 && v.starts_with(quote) && v.ends_with(quote) {
            return v[1..v.len() - 1].into();
        }
    }
    v.into()
}

/// The lines nested under the line at `index`.
fn block<'a>(lines: &'a [&'a str], index: usize) -> &'a [&'a str] {
    let base = indent(lines[index]);
    let end = (index + 1..lines.len())
        .find(|&i| !content(lines[i]).is_empty() && indent(lines[i]) <= base)
        .unwrap_or(lines.len());
    &lines[index + 1..end]
}

/// `None` when the workflow can't be started by hand.
pub fn inputs(yaml: &str) -> Option<Vec<Input>> {
    let lines: Vec<&str> = yaml.lines().collect();
    let Some(start) = lines
        .iter()
        .position(|l| content(l).starts_with("workflow_dispatch"))
    else {
        // `on: workflow_dispatch` or `on: [push, workflow_dispatch]` on one line.
        let inline = lines
            .iter()
            .any(|l| content(l).starts_with("on:") && content(l).contains("workflow_dispatch"));
        return inline.then(Vec::new);
    };
    let body = block(&lines, start);
    let Some(at) = body.iter().position(|l| content(l) == "inputs:") else {
        return Some(Vec::new());
    };
    let found: Vec<&str> = block(body, at)
        .iter()
        .copied()
        .filter(|l| !content(l).is_empty())
        .collect();
    let name_indent = found.first().map_or(0, |l| indent(l));
    let mut result: Vec<Input> = Vec::new();
    let mut listing_options = false;
    for line in found {
        let (text, depth) = (content(line), indent(line));
        if depth == name_indent && text.ends_with(':') {
            result.push(Input {
                name: value(&text[..text.len() - 1]),
                kind: "string".into(),
                ..Input::default()
            });
            listing_options = false;
        } else if depth > name_indent {
            let Some(input) = result.last_mut() else {
                continue;
            };
            if let (Some(option), true) = (text.strip_prefix("- "), listing_options) {
                input.options.push(value(option));
                continue;
            }
            let Some((key, rest)) = text.split_once(':') else {
                continue;
            };
            let rest = value(rest);
            match key {
                "description" => input.description = rest,
                "required" => input.required = rest == "true",
                "type" => input.kind = rest,
                "default" => input.default = rest,
                "options" => {
                    listing_options = true;
                    if let Some(list) = rest.strip_prefix('[').and_then(|r| r.strip_suffix(']')) {
                        input.options = list.split(',').map(value).collect();
                    }
                }
                _ => {}
            }
        }
    }
    for input in &mut result {
        if input.kind == "choice" && input.default.is_empty() {
            input.default = input.options.first().cloned().unwrap_or_default();
        }
    }
    Some(result)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_inputs_of_a_manual_workflow() {
        let yaml = "name: Deploy\non:\n  push:\n    branches: [main]\n  workflow_dispatch:\n    inputs:\n      environment:\n        description: 'Where to deploy'   # shown in the form\n        required: true\n        type: choice\n        options:\n          - staging\n          - production\n      dry_run:\n        type: boolean\n        default: true\njobs:\n  build:\n    runs-on: macos-latest\n";
        let inputs = inputs(yaml).unwrap();
        assert_eq!(
            inputs.iter().map(|i| i.name.as_str()).collect::<Vec<_>>(),
            ["environment", "dry_run"]
        );
        assert_eq!(inputs[0].options, ["staging", "production"]);
        assert_eq!(
            (inputs[0].required, inputs[0].default.as_str()),
            (true, "staging")
        );
        assert_eq!(inputs[0].description, "Where to deploy");
        assert_eq!(
            (inputs[1].kind.as_str(), inputs[1].default.as_str()),
            ("boolean", "true")
        );
    }

    #[test]
    fn only_the_trigger_can_start_it() {
        assert!(inputs("on:\n  push:\n  pull_request:\n").is_none());
        assert!(inputs("on: [push, workflow_dispatch]\n")
            .unwrap()
            .is_empty());
        assert!(inputs("on:\n  workflow_dispatch:\n  push:\n")
            .unwrap()
            .is_empty());
    }
}
