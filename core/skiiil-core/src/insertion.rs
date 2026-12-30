use serde::{Deserialize, Serialize};

use crate::host::InsertSyntax;
use crate::match_engine::{is_sensitive, short_name};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct StepDescriptor {
    pub id: String,
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub ambiguous: bool,
    #[serde(default)]
    pub prompt_hint: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct OwnedInsertion {
    pub prefix: String,
    pub echo: String,
    pub steps: Vec<StepDescriptor>,
    pub hold: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct InsertionPlan {
    pub unchanged: bool,
    pub replace: String,
    pub insert: String,
    pub prefix: String,
    pub echo: String,
    pub steps: Vec<StepDescriptor>,
    pub hold: bool,
    pub added: Vec<String>,
    /// 安全分块写入列表：每块严格 ≤ 16 UTF-16 码元且不拆断 Emoji/代理对，
    /// 解决 Electron/ProseMirror 单次 Unicode 事件过长丢字及 >240 字符非空草稿失败问题。
    pub chunks: Vec<String>,
    /// 单选且宿主使用 `/` 或 `$` 原生指令符时，启用“真键码触发符 + 补全标签”模式。
    #[serde(default)]
    pub native_trigger_mode: bool,
    #[serde(default)]
    pub trigger_sigil: String,
    #[serde(default)]
    pub trigger_skill: String,
}

/// 按宿主协议格式化技能调用前缀。
pub fn format_instruction(steps: &[StepDescriptor], discuss: bool, syntax: &InsertSyntax) -> String {
    if steps.is_empty() {
        return String::new();
    }
    let prefix = match syntax {
        InsertSyntax::DollarPrefix => {
            let names: Vec<String> = steps
                .iter()
                .map(|r| {
                    let skill = if r.ambiguous {
                        r.id.as_str()
                    } else {
                        short_name(&r.id)
                    };
                    format!("${}", skill)
                })
                .collect();
            names.join(" ")
        }
        InsertSyntax::SlashPrefix => {
            let names: Vec<String> = steps
                .iter()
                .map(|r| {
                    let skill = if r.ambiguous {
                        r.id.as_str()
                    } else {
                        short_name(&r.id)
                    };
                    format!("/{}", skill)
                })
                .collect();
            names.join(" ")
        }
        InsertSyntax::AntigravityPrompt => {
            let names: Vec<String> = steps
                .iter()
                .map(|r| {
                    let skill = if r.ambiguous {
                        r.id.as_str()
                    } else {
                        short_name(&r.id)
                    };
                    format!("「{}」", skill)
                })
                .collect();
            if steps.len() == 1 {
                format!("请使用技能{}协助处理：", names[0])
            } else {
                format!("请按顺序使用技能 {} 协助处理：", names.join(" → "))
            }
        }
        InsertSyntax::TemplatePrompt => {
            let parts: Vec<String> = steps
                .iter()
                .map(|r| {
                    let label = if !r.title.is_empty() {
                        r.title.as_str()
                    } else {
                        short_name(&r.id)
                    };
                    if !r.prompt_hint.is_empty() {
                        let brief: String = r.prompt_hint.chars().take(48).collect();
                        format!("{}（{}）", label, brief)
                    } else {
                        label.to_string()
                    }
                })
                .collect();
            if steps.len() == 1 {
                format!("请按「{}」思路协助处理：", parts[0])
            } else {
                format!("请按顺序执行以下步骤：{}。", parts.join(" → "))
            }
        }
    };

    if discuss {
        format!("{} 只讨论需求，不改代码。实施前先给计划，等我确认。 ", prefix)
    } else if steps.len() > 1 {
        format!("{} 按顺序从第一步开始，后续等我确认。 ", prefix)
    } else {
        format!("{} ", prefix)
    }
}

fn contains_token(body: &str, step: &StepDescriptor, syntax: &InsertSyntax) -> bool {
    let name_lower = step.id.to_lowercase();
    let short_lower = short_name(&step.id).to_lowercase();
    match syntax {
        InsertSyntax::DollarPrefix | InsertSyntax::SlashPrefix => {
            let sigil = if matches!(syntax, InsertSyntax::DollarPrefix) {
                '$'
            } else {
                '/'
            };
            for token in body.split_whitespace() {
                if let Some(rest) = token.strip_prefix(sigil) {
                    let v = rest.to_lowercase();
                    if v == name_lower || (!step.ambiguous && v == short_lower) {
                        return true;
                    }
                }
            }
            false
        }
        InsertSyntax::AntigravityPrompt => {
            let lower = body.to_lowercase();
            lower.contains(&format!("「{}」", short_lower))
                || lower.contains(&format!("「{}」", name_lower))
        }
        InsertSyntax::TemplatePrompt => {
            let lower = body.to_lowercase();
            !step.title.is_empty() && lower.contains(&format!("「{}」", step.title.to_lowercase()))
        }
    }
}

fn valid_step_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 140
        && id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '.' | ':' | '+' | '-'))
}

/// 将待插入文本拆分为安全 Unicode 块：每块 ≤ `max_utf16` 个 UTF-16 码元，且绝不拆断多字节字符或代理对。
pub fn split_utf16_chunks(text: &str, max_utf16: usize) -> Vec<String> {
    if text.is_empty() {
        return Vec::new();
    }
    let limit = max_utf16.max(2);
    let mut chunks = Vec::new();
    let mut current = String::new();
    let mut current_units = 0usize;

    for ch in text.chars() {
        let units = ch.len_utf16();
        if current_units + units > limit && !current.is_empty() {
            chunks.push(std::mem::take(&mut current));
            current_units = 0;
        }
        current.push(ch);
        current_units += units;
    }
    if !current.is_empty() {
        chunks.push(current);
    }
    chunks
}

/// 规划安全前缀写入：去重、保留多行与 Emoji、讨论护栏继承、二次点击移除已插入项、输出安全分块。
pub fn plan_insertion(
    draft: &str,
    quote: Option<&str>,
    steps: &[StepDescriptor],
    hold: bool,
    owned: Option<&OwnedInsertion>,
    toggle: bool,
    syntax: &InsertSyntax,
) -> Option<InsertionPlan> {
    if draft.encode_utf16().count() > 65_536 || steps.is_empty() {
        return None;
    }

    let (same, prior) = match owned {
        Some(o) if !o.prefix.is_empty() && draft.starts_with(&o.prefix) && o.echo == draft => {
            (true, o.prefix.as_str())
        }
        _ => (false, ""),
    };

    let body = &draft[prior.len()..];
    let mut excerpt = "";
    if let Some(q) = quote.filter(|s| !s.is_empty()) {
        if body.is_empty() || body == "\n" {
            if q.encode_utf16().count() > 4096 || is_sensitive(q) || q.contains('\u{FFFC}') {
                return None;
            }
            excerpt = q;
        }
    }

    let mut next: Vec<StepDescriptor> = if same {
        owned.map(|o| o.steps.clone()).unwrap_or_default()
    } else {
        Vec::new()
    };
    let discussion = hold || (same && owned.map(|o| o.hold).unwrap_or(false));
    let mut added = Vec::new();

    for r in steps {
        if !valid_step_id(&r.id) {
            return None;
        }
        if let Some(idx) = next.iter().position(|x| x.id == r.id) {
            if toggle && steps.len() == 1 {
                next.remove(idx);
            }
        } else if !contains_token(body, r, syntax) {
            next.push(r.clone());
            added.push(r.id.clone());
        }
    }

    if next.len() > 16 {
        return None;
    }

    let prefix = format_instruction(&next, discussion, syntax);
    let insert = format!("{}{}", prefix, excerpt);
    if insert == prior {
        return Some(InsertionPlan {
            unchanged: true,
            replace: prior.to_string(),
            insert,
            prefix,
            echo: draft.to_string(),
            steps: next,
            hold: discussion,
            added,
            chunks: Vec::new(),
            native_trigger_mode: false,
            trigger_sigil: String::new(),
            trigger_skill: String::new(),
        });
    }

    let echo = format!("{}{}", insert, body);
    if echo.encode_utf16().count() > 65_536 {
        return None;
    }

    let chunks = split_utf16_chunks(&insert, 16);
    let (native_trigger_mode, trigger_sigil, trigger_skill) =
        if next.len() == 1 && !discussion && excerpt.is_empty() && prior.is_empty() {
            let step = &next[0];
            let skill = if step.ambiguous {
                step.id.clone()
            } else {
                short_name(&step.id).to_string()
            };
            match syntax {
                InsertSyntax::DollarPrefix => (true, "$".to_string(), skill),
                InsertSyntax::SlashPrefix => (true, "/".to_string(), skill),
                _ => (false, String::new(), String::new()),
            }
        } else {
            (false, String::new(), String::new())
        };

    Some(InsertionPlan {
        unchanged: false,
        replace: prior.to_string(),
        insert,
        prefix,
        echo,
        steps: next,
        hold: discussion,
        added,
        chunks,
        native_trigger_mode,
        trigger_sigil,
        trigger_skill,
    })
}
