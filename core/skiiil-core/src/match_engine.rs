use regex::Regex;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs;
use std::path::Path;
use std::sync::OnceLock;

use crate::catalog::SkillRow;
use crate::model_router::{ModelTier, SemanticHit};

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, Default)]
#[serde(rename_all = "snake_case")]
pub enum TriggerKind {
    /// 主对话输入框输入停顿触发
    #[default]
    DraftPause,
    /// 主对话输入框内划词选中文本触发（不依赖全局鼠标监听，仅限主输入框内部选区）
    ComposerSelection,
    /// 用户在主对话输入框内主动按快捷键搜索
    ManualSearch,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct Preferences {
    #[serde(default)]
    pub stars: Vec<Vec<String>>,
    #[serde(default)]
    pub rules: HashMap<String, String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct ProjectContext {
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub discuss: bool,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct RecommendOptions {
    #[serde(default = "default_mode")]
    pub mode: String,
    #[serde(default = "default_sensitivity")]
    pub sensitivity: String,
    #[serde(default)]
    pub trigger: TriggerKind,
    /// 若在主输入框内划词，传入被选中的子串；优先级高于整段草稿但保留讨论护栏。
    #[serde(default)]
    pub selection_text: Option<String>,
    #[serde(default)]
    pub allow_rerank: bool,
    #[serde(default)]
    pub project: ProjectContext,
    #[serde(default)]
    pub prior: Vec<String>,
    #[serde(default)]
    pub hold: bool,
    #[serde(default)]
    pub flows: Vec<[String; 2]>,
}

fn default_mode() -> String {
    "smart".into()
}
fn default_sensitivity() -> String {
    "balanced".into()
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RecommendStep {
    pub id: String,
    pub title: String,
    pub desc: String,
    pub ambiguous: bool,
    pub reason: String,
    #[serde(default)]
    pub prompt_hint: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RecommendResult {
    pub steps: Vec<RecommendStep>,
    pub visual: bool,
    pub weak: bool,
    pub reconsider: bool,
    pub hold: bool,
    pub deep: bool,
    pub resume: bool,
    pub omit: Vec<String>,
    pub project: bool,
    pub used_selection: bool,
    pub tier: ModelTier,
}

impl Default for RecommendResult {
    fn default() -> Self {
        Self {
            steps: Vec::new(),
            visual: false,
            weak: false,
            reconsider: false,
            hold: false,
            deep: false,
            resume: false,
            omit: Vec::new(),
            project: false,
            used_selection: false,
            tier: ModelTier::L0BuiltinRulesBm25,
        }
    }
}

/// 语义与复核工作器回调抽象：屏蔽底层是本地 Ollama、LM Studio、macOS NaturalLanguage、BYOK 还是单元测试 Mock。
pub trait ModelWorker {
    fn embed_match(&mut self, _queries: &[String]) -> Option<Vec<SemanticHit>> {
        None
    }
    fn rerank(&mut self, _text: &str, _candidate_names: &[String]) -> Option<(Vec<String>, ModelTier)> {
        None
    }
}

pub struct NoopWorker;
impl ModelWorker for NoopWorker {}

pub fn short_name(identifier: &str) -> &str {
    identifier.rsplit(':').next().unwrap_or(identifier)
}

pub fn normalized(s: &str) -> String {
    s.to_lowercase()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join("")
}

fn includes(text: &str, term: &str) -> bool {
    let word = normalized(term);
    word.chars().count() >= 2 && text.contains(&word)
}

fn re_sensitive() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(
            r"(?i)私钥|验证码|密码|口令|密钥|password|passwd|bearer\s+|sk-[a-z0-9_-]{12,}|gh[pousr]_|github_pat_|(?:access[_-]?token|api[_-]?key|secret|token|authorization)\s*[:=]|-----BEGIN[^\n]*PRIVATE KEY|银行卡|身份证",
        )
        .unwrap()
    })
}

pub fn is_sensitive(s: &str) -> bool {
    re_sensitive().is_match(s)
}

fn is_manual_or_suppressed(s: &str) -> bool {
    if is_sensitive(s) {
        return true;
    }
    static RE: OnceLock<Regex> = OnceLock::new();
    let re = RE.get_or_init(|| {
        Regex::new(
            r"(?i)^(?:/|请使用技能「|建议流程「)|(?:^|\s)[$@][a-zA-Z]|暂停推荐|不推荐技能|不用技能|不要推荐|不要用技能|无需推荐|\u{FFFC}",
        )
        .unwrap()
    });
    re.is_match(s)
}

pub fn reason_for(id: &str, title: &str) -> String {
    match short_name(id).to_lowercase().as_str() {
        "grill-me" => "先用提问厘清目标与限制".into(),
        "brainstorming" => "先讨论需求、方案与约束，不急着改代码".into(),
        "writing-plans" => "将明确需求拆解为可执行步骤计划".into(),
        "impeccable" => "检查布局、层次与可读性".into(),
        "ui-ux-pro-max" => "细化视觉风格、配色与字体".into(),
        "make-interfaces-feel-better" => "打磨动效与操作反馈".into(),
        "spreadsheets" => "先整理数字、核算和汇总数据".into(),
        "presentations" => "把结论转成适合展示的页面".into(),
        "imagegen" => "把描述转为图片或图标".into(),
        "code-review" | "requesting-code-review" => "复核改动与遗漏".into(),
        "systematic-debugging" | "diagnosing-bugs" => "系统化复现故障并定位根因".into(),
        "prototype" => "先验证界面结构和操作路径".into(),
        _ => format!("与「{}」的任务描述相符", title),
    }
}

/// 过滤可推荐技能并计算短名歧义（对齐 0.4.0 AllowedSkills）。
pub fn allowed_skills(rows: &BTreeMap<String, SkillRow>, prefs: &Preferences) -> Vec<SkillRow> {
    static ID_RE: OnceLock<Regex> = OnceLock::new();
    let id_re = ID_RE.get_or_init(|| Regex::new(r"(?i)^[a-z0-9_.:+-]{1,140}$").unwrap());

    let mut short_counts: HashMap<String, usize> = HashMap::new();
    for (k, r) in rows {
        if r.kind == "技能" && matches!(r.status.as_str(), "已注册" | "手动调用" | "本地文件")
        {
            *short_counts
                .entry(short_name(k).to_lowercase())
                .or_insert(0) += 1;
        }
    }

    let mut out = Vec::new();
    for (key, r) in rows {
        if r.kind != "技能"
            || !matches!(r.status.as_str(), "已注册" | "手动调用")
            || prefs.rules.get(key).map(|s| s.as_str()) == Some("mute")
            || !id_re.is_match(key)
        {
            continue;
        }
        let sn = short_name(key).to_lowercase();
        if matches!(sn.as_str(), "command-assistant" | "grilling") {
            continue;
        }
        let mut item = r.clone();
        if item.title.is_empty() {
            item.title = short_name(key).to_string();
        }
        item.ambiguous = short_counts.get(&sn).copied().unwrap_or(0) > 1;
        out.push(item);
    }
    out
}

/// 项目根目录上下文提示提取（只读最多 64 KiB 指定文本文件，跳过符号链接）。
pub fn extract_project_hints(directory: &Path) -> ProjectContext {
    let mut tags = HashSet::new();
    let mut discuss = false;
    let files = [
        "AGENTS.md",
        "DECISIONS.md",
        "README.md",
        "package.json",
        "Package.swift",
        "pyproject.toml",
        "Cargo.toml",
    ];
    for name in files {
        let p = directory.join(name);
        let Ok(meta) = fs::symlink_metadata(&p) else {
            continue;
        };
        if meta.file_type().is_symlink() || !meta.is_file() {
            continue;
        }
        if name == "Package.swift" {
            tags.insert("native".to_string());
        }
        if name == "package.json" {
            tags.insert("web".to_string());
        }
        if !name.ends_with(".md") && name != "package.json" {
            tags.insert("code".to_string());
            continue;
        }
        if meta.len() > 65_536 {
            continue;
        }
        let Ok(s) = fs::read_to_string(&p) else {
            continue;
        };
        let lower = s.to_lowercase();
        if lower.contains("财务") || lower.contains("经营分析") || lower.contains("revenue") {
            tags.insert("finance".to_string());
        }
        if lower.contains("react")
            || lower.contains("vue")
            || lower.contains("前端")
            || lower.contains("网页")
        {
            tags.insert("web".to_string());
        }
        if lower.contains("液态玻璃") || lower.contains("glass") || lower.contains("swiftui") {
            tags.insert("glass".to_string());
        }
        if lower.contains("先讨论")
            || lower.contains("先确认")
            || lower.contains("先梳理")
            || lower.contains("先做需求")
            || lower.contains("需求阶段只读")
        {
            discuss = true;
        }
    }
    let mut sorted: Vec<String> = tags.into_iter().collect();
    sorted.sort();
    ProjectContext {
        tags: sorted,
        discuss,
    }
}

fn canonical(s: &str) -> String {
    static RE: OnceLock<Regex> = OnceLock::new();
    let re = RE.get_or_init(|| Regex::new(r"一(个|张|份|套|幅)|那么一个|这么一个").unwrap());
    let norm = normalized(s);
    re.replace_all(&norm, "$1").into_owned()
}

fn split_clauses(s: &str) -> Vec<String> {
    static SEP_RE: OnceLock<Regex> = OnceLock::new();
    static LOOKAHEAD_RE: OnceLock<Regex> = OnceLock::new();
    let sep = SEP_RE.get_or_init(|| {
        Regex::new(
            r"(?i)(?:[，。；;！!？?\n,]+|然后|之后再|接下来|接着|最后|并且|再帮我|但是|不过|而是|只想|\bthen\b|\bbut\b)",
        )
        .unwrap()
    });
    let la = LOOKAHEAD_RE.get_or_init(|| {
        Regex::new(r"(再做|再给|再把|改为|改成|换成|先讨论|先探讨|先聊聊)").unwrap()
    });

    let step1 = sep.replace_all(s, "\n");
    let step2 = la.replace_all(&step1, "\n$1");

    let mut seen = HashSet::new();
    let mut pieces = Vec::new();
    for raw in step2.split('\n') {
        let trim = raw.trim();
        let chars: Vec<char> = trim.chars().collect();
        if chars.len() < 2 {
            continue;
        }
        let mut k = 0usize;
        while k < chars.len() {
            let end = (k + 170).min(chars.len());
            let sub: String = chars[k..end].iter().collect();
            if seen.insert(sub.clone()) {
                pieces.push(sub);
            }
            if end == chars.len() {
                break;
            }
            let n = end - k;
            let overlap = (n / 2).min(12);
            k = end.saturating_sub(overlap).max(k + 1);
        }
    }
    pieces
}

fn lexical_score(row: &SkillRow, text: &str, rules: &HashMap<String, Vec<String>>) -> i32 {
    let name = short_name(&row.id).to_lowercase();
    let mut terms = rules.get(&name);
    for (k, v) in rules {
        if let Some(suf) = k.strip_prefix('*') {
            if name.ends_with(suf) {
                terms = Some(v);
            }
        }
    }
    let mut score = if includes(text, &row.title) { 16 } else { 0 };
    if name.len() >= 4 && includes(text, &name) {
        score = score.max(12);
    }
    if let Some(list) = terms {
        for term in list {
            let needle = if term.contains('一') {
                canonical(term)
            } else {
                term.clone()
            };
            if includes(text, &needle) {
                let len = term.chars().count().min(9) as i32;
                score = score.max(4 + len);
            }
        }
    } else if score == 0 {
        for word in row
            .desc
            .split(|c: char| !c.is_ascii_alphanumeric())
            .filter(|w| w.len() >= 5)
        {
            if includes(text, word) {
                score = 5;
                break;
            }
        }
    }
    score
}

/// 面向无本地模型环境（如纯净 Windows）的零依赖 L0 统计语义匹配器：
/// 对中文提取 2-gram/3-gram 字符切片，对英文提取小写词元，计算技能样例与查询的加权 BM25 风格相似度。
fn bm25_tokens(s: &str) -> Vec<String> {
    let lower = s.to_lowercase();
    let mut out = Vec::new();
    let mut cjk_run = Vec::new();
    let mut ascii_run = String::new();

    let flush_cjk = |run: &mut Vec<char>, dst: &mut Vec<String>| {
        if run.len() >= 2 {
            for w in run.windows(2) {
                dst.push(w.iter().collect());
            }
        }
        if run.len() >= 3 {
            for w in run.windows(3) {
                dst.push(w.iter().collect());
            }
        }
        run.clear();
    };
    let flush_ascii = |run: &mut String, dst: &mut Vec<String>| {
        if run.len() >= 3 {
            dst.push(std::mem::take(run));
        } else {
            run.clear();
        }
    };

    for ch in lower.chars() {
        if ('\u{4e00}'..='\u{9fa5}').contains(&ch) {
            flush_ascii(&mut ascii_run, &mut out);
            cjk_run.push(ch);
        } else if ch.is_ascii_alphanumeric() {
            flush_cjk(&mut cjk_run, &mut out);
            ascii_run.push(ch);
        } else {
            flush_cjk(&mut cjk_run, &mut out);
            flush_ascii(&mut ascii_run, &mut out);
        }
    }
    flush_cjk(&mut cjk_run, &mut out);
    flush_ascii(&mut ascii_run, &mut out);
    out
}

/// 无本地大模型时的 L0 零依赖 BM25 语义匹配：只在超过高置信阈值且领先第二名及 `_none` 时返回。
pub fn bm25_semantic_fallback(
    sentence: &str,
    pool: &[SkillRow],
    examples: &HashMap<String, Vec<String>>,
) -> Option<String> {
    if examples.is_empty() || sentence.chars().count() < 4 || sentence.chars().count() > 180 {
        return None;
    }
    let q_tokens: HashSet<String> = bm25_tokens(sentence).into_iter().collect();
    if q_tokens.len() < 2 {
        return None;
    }

    let mut docs: Vec<(String, Vec<String>)> = Vec::new();
    for r in pool {
        let sn = short_name(&r.id).to_lowercase();
        let mut texts = examples.get(&sn).cloned().unwrap_or_default();
        if !r.title.is_empty() {
            texts.push(r.title.clone());
        }
        if !r.desc.is_empty() {
            texts.push(r.desc.clone());
        }
        let mut toks = Vec::new();
        for t in texts {
            toks.extend(bm25_tokens(&t));
        }
        if !toks.is_empty() {
            docs.push((sn, toks));
        }
    }
    if let Some(none_list) = examples.get("_none") {
        let mut toks = Vec::new();
        for t in none_list {
            toks.extend(bm25_tokens(t));
        }
        docs.push(("_none".into(), toks));
    }
    if docs.is_empty() {
        return None;
    }

    let n_docs = docs.len() as f32;
    let avg_dl: f32 =
        docs.iter().map(|(_, d)| d.len() as f32).sum::<f32>() / n_docs.max(1.0);
    let mut df: HashMap<&str, usize> = HashMap::new();
    for (_, toks) in &docs {
        let uniq: HashSet<&str> = toks.iter().map(|s| s.as_str()).collect();
        for t in uniq {
            *df.entry(t).or_insert(0) += 1;
        }
    }

    let k1 = 1.5f32;
    let b = 0.75f32;
    let mut best_name: Option<String> = None;
    let mut best_score = 0.0f32;
    let mut runner_score = 0.0f32;

    for (name, toks) in &docs {
        let dl = toks.len() as f32;
        let mut tf: HashMap<&str, usize> = HashMap::new();
        for t in toks {
            *tf.entry(t.as_str()).or_insert(0) += 1;
        }
        let mut score = 0.0f32;
        let mut matched_terms = 0usize;
        for qt in &q_tokens {
            if let Some(&f) = tf.get(qt.as_str()) {
                matched_terms += 1;
                let doc_freq = df.get(qt.as_str()).copied().unwrap_or(1) as f32;
                let idf = ((n_docs - doc_freq + 0.5) / (doc_freq + 0.5) + 1.0).ln();
                let f_f32 = f as f32;
                score += idf * (f_f32 * (k1 + 1.0)) / (f_f32 + k1 * (1.0 - b + b * dl / avg_dl));
            }
        }
        // 至少命中 2 个独立特征且归一化覆盖率足够，防止单字偶然噪声
        if matched_terms < 2 {
            score = 0.0;
        }
        if score > best_score {
            runner_score = best_score;
            best_score = score;
            best_name = Some(name.clone());
        } else if score > runner_score {
            runner_score = score;
        }
    }

    let winner = best_name?;
    if winner != "_none" && best_score >= 4.2 && (best_score - runner_score) >= 1.2 {
        Some(winner)
    } else {
        None
    }
}

fn contains_ui_ux_word(s: &str) -> bool {
    let bytes = s.as_bytes();
    for i in 0..bytes.len().saturating_sub(1) {
        if bytes[i] == b'u' && (bytes[i + 1] == b'i' || bytes[i + 1] == b'x') {
            let next_is_alpha = bytes
                .get(i + 2)
                .map(|b| b.is_ascii_alphabetic())
                .unwrap_or(false);
            if !next_is_alpha {
                return true;
            }
        }
    }
    false
}

fn add_step(steps: &mut Vec<SkillRow>, row: Option<&SkillRow>) {
    let Some(r) = row else {
        return;
    };
    if steps.len() >= 6 {
        return;
    }
    let sn = short_name(&r.id).to_lowercase();
    if steps.iter().any(|x| short_name(&x.id).to_lowercase() == sn) {
        return;
    }
    steps.push(r.clone());
}

fn to_step(r: &SkillRow) -> RecommendStep {
    RecommendStep {
        id: r.id.clone(),
        title: r.title.clone(),
        desc: r.desc.clone(),
        ambiguous: r.ambiguous,
        reason: reason_for(&r.id, &r.title),
        prompt_hint: r.prompt_hint.clone(),
    }
}

/// 核心推荐入口（完整兼容 0.4.0 规则/工作流/讨论护栏 + 支持输入框内划词 + 接入 L0/L1/L2/L3 路由）。
pub fn recommend(
    draft: &str,
    rows: &BTreeMap<String, SkillRow>,
    prefs: &Preferences,
    rules: &HashMap<String, Vec<String>>,
    examples: &HashMap<String, Vec<String>>,
    opts: &RecommendOptions,
    worker: &mut dyn ModelWorker,
) -> RecommendResult {
    // 若在主对话框内划词，则优先分析选区子句（同时保留整段草稿里的讨论护栏与脱敏校验）
    let (active_text, used_selection) = match (&opts.trigger, &opts.selection_text) {
        (TriggerKind::ComposerSelection, Some(sel)) if sel.trim().chars().count() >= 2 => {
            if is_sensitive(draft) || is_sensitive(sel) {
                return RecommendResult::default();
            }
            (sel.as_str(), true)
        }
        _ => (draft, false),
    };

    if active_text.chars().count() < 2
        || active_text.encode_utf16().count() > 65_536
        || is_manual_or_suppressed(active_text)
    {
        return RecommendResult::default();
    }

    let all = normalized(active_text);
    static CHITCHAT_RE: OnceLock<Regex> = OnceLock::new();
    let chitchat = CHITCHAT_RE.get_or_init(|| {
        Regex::new(
            r"(?i)^(晚安|早上好|辛苦了|明天再聊吧，晚安|先不用做|先别做|先不做|暂时不用做|只是聊聊|随便聊聊|好的?|谢谢|嗯|行|ok|收到|明白了|知道了|算了|可以的?|先这样|不用了|没问题)[。！!]*$",
        )
        .unwrap()
    });
    if chitchat.is_match(&all) {
        return RecommendResult::default();
    }

    let pool = allowed_skills(rows, prefs);
    if pool.is_empty() {
        return RecommendResult::default();
    }

    let mut index: HashMap<String, SkillRow> = HashMap::new();
    for r in &pool {
        if r.ambiguous {
            continue;
        }
        let sn = short_name(&r.id).to_lowercase();
        if all.contains(&format!("用{}", sn)) {
            return RecommendResult::default();
        }
        index.insert(sn.clone(), r.clone());
        for suf in ["finance-dashboard", "product-review", "liquid-glass"] {
            if sn.ends_with(suf) {
                index.insert(suf.to_string(), r.clone());
            }
        }
    }

    static ADVANCE_RE: OnceLock<Regex> = OnceLock::new();
    static CONFIRM_RE: OnceLock<Regex> = OnceLock::new();
    static CONT_RE: OnceLock<Regex> = OnceLock::new();
    static NEG_CONT_RE: OnceLock<Regex> = OnceLock::new();
    static NEW_INTENT_RE: OnceLock<Regex> = OnceLock::new();

    let advance_re = ADVANCE_RE.get_or_init(|| {
        Regex::new(r"(?i)下一步|这步完成|已完成|做完了|完成了|已搞定|已经做好|需求明确了|需求已确认|^nextstep").unwrap()
    });
    let confirm_re = CONFIRM_RE.get_or_init(|| Regex::new(r"确认|需求明确|同意").unwrap());
    let cont_re = CONT_RE.get_or_init(|| {
        Regex::new(r"^((好的?|嗯)[，,]?)?(继续|接着来|接下来呢|接下来做什么|然后呢|还有呢|往下走)[吧吗呢。？?！!]*$").unwrap()
    });
    let neg_cont_re = NEG_CONT_RE.get_or_init(|| Regex::new(r"不要|先别|不用|换个").unwrap());
    let new_intent_re = NEW_INTENT_RE.get_or_init(|| Regex::new(r"做个|换成|改成|帮我|需要|现在想").unwrap());

    let mut advance = advance_re.is_match(&all);
    let gated = opts.hold && advance && !confirm_re.is_match(&all);
    if gated {
        advance = false;
    }
    let follow = gated || advance || cont_re.is_match(&all);

    let mut steps: Vec<SkillRow> = Vec::new();
    if follow && !opts.prior.is_empty() && !neg_cont_re.is_match(&all) {
        let start = if advance { 1 } else { 0 };
        for pid in opts.prior.iter().skip(start) {
            let sn = short_name(pid).to_lowercase();
            if let Some(r) = index.get(&sn) {
                if &r.id == pid {
                    add_step(&mut steps, Some(r));
                }
            }
        }
        if !steps.is_empty() && (all.chars().count() < 12 || !new_intent_re.is_match(&all)) {
            return RecommendResult {
                steps: steps.iter().map(to_step).collect(),
                resume: true,
                hold: if advance { false } else { opts.hold },
                used_selection,
                ..RecommendResult::default()
            };
        }
    }
    steps.clear();

    static SHORT_FOLLOW_NEW: OnceLock<Regex> = OnceLock::new();
    static SHORT_OK_RE: OnceLock<Regex> = OnceLock::new();
    let short_follow_new = SHORT_FOLLOW_NEW.get_or_init(|| Regex::new(r"帮我|还要|改为|换成|做个|需要").unwrap());
    let short_ok = SHORT_OK_RE.get_or_init(|| Regex::new(r"(?i)图标|画图|排错|ppt|pdf|海报").unwrap());
    if follow && all.chars().count() < 10 && !short_follow_new.is_match(&all) {
        return RecommendResult::default();
    }
    if all.chars().count() < 4 && !short_ok.is_match(&all) {
        return RecommendResult::default();
    }

    static HOLD_RE: OnceLock<Regex> = OnceLock::new();
    static IDEA_RE: OnceLock<Regex> = OnceLock::new();
    static ARTIFACT_RE: OnceLock<Regex> = OnceLock::new();
    static FLOW_RE: OnceLock<Regex> = OnceLock::new();
    static PROJ_RE: OnceLock<Regex> = OnceLock::new();
    let hold_re = HOLD_RE.get_or_init(|| {
        Regex::new(r"(?i)只聊|只探讨|先(聊|讨论|探讨|梳理需求|想想|分析需求)|只(讨论|聊聊|探讨)|不(要|用|着急)?(动手|实施|写代码|改代码|开发|执行)|别(动手|急着做|写代码|开发)|暂缓实施|需求还没|先问我|discussonly").unwrap()
    });
    let idea_re = IDEA_RE.get_or_init(|| Regex::new(r"想做|想搞|帮我想|想开发|构思|能否做|能不能做|想搭|想建").unwrap());
    let artifact_re = ARTIFACT_RE.get_or_init(|| Regex::new(r"(?i)图标|海报|头像|插画|logo|icon|ppt|演示|表格|文档|汇报").unwrap());
    let flow_re = FLOW_RE.get_or_init(|| Regex::new(r"工作流|流程推荐|组合技能|技能组合|全流程").unwrap());
    let proj_re = PROJ_RE.get_or_init(|| Regex::new(r"这个项目|本项目|当前项目|项目里|这个系统|本系统|这个页面").unwrap());

    let draft_norm = normalized(draft);
    let mut hold = hold_re.is_match(&all) || (used_selection && hold_re.is_match(&draft_norm));
    let idea = idea_re.is_match(&all);
    let artifact = artifact_re.is_match(&all);
    let explicit_flow = flow_re.is_match(&all);
    let project_task = proj_re.is_match(&all);
    if project_task && opts.project.discuss && idea {
        hold = true;
    }

    let mut omit: HashSet<String> = HashSet::new();
    let mut stars: HashSet<String> = HashSet::new();
    for fav in &prefs.stars {
        for id in fav {
            stars.insert(id.clone());
        }
    }

    let mut parts = split_clauses(active_text);
    static IMP_RE: OnceLock<Regex> = OnceLock::new();
    static IMP2_RE: OnceLock<Regex> = OnceLock::new();
    let imp_re = IMP_RE.get_or_init(|| {
        Regex::new(r"(?i)帮我|请|需要|希望|想要|能不能|能否|不要|不用|暂不|只讨论|给我|整理|设计|生成|优化|分析|改进|做个|做一|再做|汇总|做成|不够|报错|崩溃|\b(please|could|need|make|fix)\b").unwrap()
    });
    let imp2_re = IMP2_RE.get_or_init(|| Regex::new(r"请|帮我|需要|做成|生成|不够|想要|讨论|希望|优化|不要").unwrap());

    let mut important: Vec<usize> = parts
        .iter()
        .enumerate()
        .filter(|(_, p)| imp_re.is_match(p))
        .map(|(i, _)| i)
        .collect();

    if parts.len() > 96 {
        let mut keep = std::collections::BTreeSet::new();
        let total = parts.len();
        for n in 0..32 {
            keep.insert(n * (total - 1) / 31);
        }
        for &i in &important {
            if keep.len() < 96 {
                keep.insert(i);
            } else {
                break;
            }
        }
        let mut i = 0usize;
        while keep.len() < 96 && i < total {
            let idx = if i % 2 == 1 { i / 2 } else { total - 1 - i / 2 };
            keep.insert(idx);
            i += 1;
        }
        parts = keep.into_iter().map(|idx| parts[idx].clone()).collect();
        important = parts
            .iter()
            .enumerate()
            .filter(|(_, p)| imp2_re.is_match(p))
            .map(|(idx, _)| idx)
            .collect();
    }

    static DESIGN_RE: OnceLock<Regex> = OnceLock::new();
    static DISSAT_RE: OnceLock<Regex> = OnceLock::new();
    static NO_DESIGN_RE: OnceLock<Regex> = OnceLock::new();
    static AMBIG_RE: OnceLock<Regex> = OnceLock::new();
    let design_re = DESIGN_RE.get_or_init(|| Regex::new(r"界面|页面|排版|视觉|外观|样式|浮条|弹窗|布局|配色|控件|菜单|导航栏|网页").unwrap());
    let dissat_re = DISSAT_RE.get_or_init(|| {
        Regex::new(r"(?i)不够|老气|过时|难看|太土|很土|不好看|不太好看|不协调|不美观|太乱|有点乱|有点土|太挤|很挤|凌乱|拥挤|粗糙|杂乱|违和|别扭|不舒服|不精致|不优雅|太丑|像半成品|廉价感|乱糟糟|丑|有问题|有毛病|不太行|不行|很差|太差|不对劲|怪怪的|不好用|体验差|交互差|cluttered|ugly|looksdated").unwrap()
    });
    let no_design_re = NO_DESIGN_RE.get_or_init(|| Regex::new(r"不要.{0,6}(设计|美化|改界面|改ui)|不需要.{0,4}(设计|美化)|只是举例|只是测试|举个例子").unwrap());
    let ambig_re = AMBIG_RE.get_or_init(|| Regex::new(r"不太对|怎么办|总觉得|不方便|太麻烦|看不懂|不够|怎么弄|有点怪").unwrap());

    let design = design_re.is_match(&all) || contains_ui_ux_word(&all);
    let dissatisfied = dissat_re.is_match(&all);
    let visual = design && dissatisfied && !no_design_re.is_match(&all);
    let ambiguous_phrase = ambig_re.is_match(&all);

    let quiet = opts.sensitivity == "quiet";
    let active = opts.sensitivity == "active";
    let smart = opts.mode != "light";

    let mut used_tier = ModelTier::L0BuiltinRulesBm25;

    let mut queries: Vec<String> = Vec::new();
    if smart {
        if parts.len() > 1 && active_text.chars().count() <= 480 {
            queries.push(active_text.to_string());
        }
        for &idx in &important {
            if queries.len() < 10 {
                let s = &parts[idx];
                if !queries.contains(s) {
                    queries.push(s.clone());
                }
            }
        }
        if let Some(last) = parts.last() {
            if !queries.contains(last) {
                queries.push(last.clone());
            }
        }
        for p in &parts {
            if queries.len() < 12 && !queries.contains(p) {
                queries.push(p.clone());
            }
        }
    }

    let matches_opt = if !queries.is_empty() {
        worker.embed_match(&queries)
    } else {
        None
    };
    if matches_opt.is_some() {
        used_tier = ModelTier::L2LocalService;
    }
    let matches_slice = matches_opt.as_deref().unwrap_or(&[]);
    let whole = if !queries.is_empty() && queries[0] == active_text {
        matches_slice.first()
    } else {
        None
    };

    static NEG_RE: OnceLock<Regex> = OnceLock::new();
    static PAST_RE: OnceLock<Regex> = OnceLock::new();
    static MEANING_RE: OnceLock<Regex> = OnceLock::new();
    static GRILL_TXT_RE: OnceLock<Regex> = OnceLock::new();
    static GRILL_Q_RE: OnceLock<Regex> = OnceLock::new();
    static GRILL_ALLOW_ART: OnceLock<Regex> = OnceLock::new();
    static GRILL_ALLOW_IDEA: OnceLock<Regex> = OnceLock::new();
    let neg_re = NEG_RE.get_or_init(|| {
        Regex::new(r"(?i)不要|不用|不需要|不想|先别|别再|不急着|不着急|不做|不画|暂缓|跳过|无需|禁止|不必|忽略|别画|别做|don['’]?t|donot|skip|without|暂不做|不要再|不再做").unwrap()
    });
    let past_re = PAST_RE.get_or_init(|| {
        Regex::new(r"举个例子|例如|比如|只是举例|已(经)?(用过|做好|做完|完成|处理完|分析完|生成了)|刚才(是|在)|只(是|是在)测试|刚刚是在").unwrap()
    });
    let meaning_re = MEANING_RE.get_or_init(|| {
        Regex::new(r"(?i)提交|程序|汇总|讲给|加总|退出|打开|整理|按月|我|请|想|做|帮|先|需要|要|再|优化|设计|分析|问题|结果|生成|准备|看看|讨论|汇报|怎么|[a-z]{4,}").unwrap()
    });
    let grill_txt_re = GRILL_TXT_RE.get_or_init(|| Regex::new(r"(梳理|理清|讨论).{0,6}需求|需求.{0,5}(理清|梳理)|先问我").unwrap());
    let grill_q_re = GRILL_Q_RE.get_or_init(|| Regex::new(r"问我.{0,5}问题|理清.{0,4}想法").unwrap());
    let grill_allow_art = GRILL_ALLOW_ART.get_or_init(|| Regex::new(r"需求|系统|后台|平台|产品设计|业务流程|管理工具|工作流").unwrap());
    let grill_allow_idea = GRILL_ALLOW_IDEA.get_or_init(|| Regex::new(r"(?i)后台|系统|产品|想法|需求|管理|帮我想|网站|程序|平台|应用|软件|工具|项目|app|东西|方案|功能|服务|机器人|小程序|看板").unwrap());

    let mut scores: HashMap<String, i32> = HashMap::new();
    let mut positions: HashMap<String, usize> = HashMap::new();
    let mut positive: HashSet<String> = HashSet::new();
    let mut uncertain = false;
    let mut weak_name: Option<String> = None;

    for (idx0, sentence) in parts.iter().enumerate() {
        let pos = idx0 + 1;
        let text = canonical(sentence);
        let negative = neg_re.is_match(&text);
        let past = past_re.is_match(&text);
        let blocked = negative || past;
        let meaningful = meaning_re.is_match(&text);

        let mut target: Option<String> = None;
        let qi = queries.iter().position(|q| q == sentence);
        if let Some(q_idx) = qi {
            if let Some(hit) = matches_slice.get(q_idx) {
                if hit.score >= 0.68 && hit.margin >= 0.06 {
                    target = Some(hit.name.clone());
                } else if hit.score >= (if active { 0.53 } else { 0.60 })
                    && hit.margin >= 0.01
                    && index.contains_key(&hit.name)
                    && !blocked
                    && meaningful
                {
                    weak_name = Some(hit.name.clone());
                }
            }
        }
        // 当无本地向量模型时，使用零依赖 BM25 L0 统计语义兜底（Windows 无模型友好）
        if target.is_none()
            && smart
            && meaningful
            && (qi.is_some() || pos <= 5 || pos + 7 > parts.len())
        {
            target = bm25_semantic_fallback(sentence, &pool, examples);
        }
        if grill_txt_re.is_match(&text) {
            target = Some("grill-me".into());
        }

        let mut literal = false;
        if let Some(ref tgt) = target {
            for r in &pool {
                let sn = short_name(&r.id).to_lowercase();
                if lexical_score(r, &text, rules) > 0 && &sn != tgt {
                    literal = true;
                    break;
                }
            }
        }

        for r in &pool {
            let k = short_name(&r.id).to_lowercase();
            let mut score = lexical_score(r, &text, rules);
            if k == "grill-me" && artifact && !hold && !grill_allow_art.is_match(&all) {
                score = 0;
            }
            if k == "grill-me" && idea && !hold && !grill_allow_idea.is_match(&all) {
                score = 0;
            }
            if target.as_deref() == Some(k.as_str()) && (score > 0 || !literal) {
                score += if score > 0 { 5 } else { 7 };
            }
            if k == "grill-me" && grill_q_re.is_match(&text) {
                score = 20;
            }
            if k == "grill-me" && grill_txt_re.is_match(&text) && !text.contains("先问我") {
                score = 18;
            }
            if score == 0 {
                continue;
            }
            if blocked {
                omit.insert(k);
                continue;
            }
            if k == "grill-me" && (idea || hold) {
                score += 18;
            }
            if k.ends_with("finance-dashboard") {
                score += 10;
            }
            if k == "prototype" && text.contains("后台") {
                score += 6;
            }
            if prefs.rules.get(&r.id).map(|s| s.as_str()) == Some("prefer") {
                score += 10;
            }
            if stars.contains(&r.id) {
                score += 2;
            }
            positions.entry(k.clone()).or_insert(pos);
            let entry = scores.entry(k.clone()).or_insert(0);
            if score > *entry {
                *entry = score;
            }
            positive.insert(k);
        }
    }

    index.retain(|_, v| !omit.contains(&short_name(&v.id).to_lowercase()));

    static CREATE_SKILL_RE: OnceLock<Regex> = OnceLock::new();
    static MOTION_RE: OnceLock<Regex> = OnceLock::new();
    let create_skill_re = CREATE_SKILL_RE.get_or_init(|| Regex::new(r"(?i)创建技能|开发技能|编写技能|制作技能|创建skill|修改技能").unwrap());
    let motion_re = MOTION_RE.get_or_init(|| Regex::new(r"动效|动画|过渡|交互反馈|微交互").unwrap());

    if visual {
        if !create_skill_re.is_match(&all) {
            scores.remove("skill-creator");
            index.remove("skill-creator");
        }
        if !motion_re.is_match(&all) {
            scores.remove("make-interfaces-feel-better");
        }
        for (n, s) in [("impeccable", 40), ("ui-ux-pro-max", 35)] {
            if index.contains_key(n) {
                scores.insert(n.into(), s);
                positions.insert(n.into(), 0);
            }
        }
    }

    if scores.is_empty() {
        if let Some(w) = whole {
            if index.contains_key(&w.name) && w.score >= 0.7 && w.margin >= 0.06 && omit.is_empty()
            {
                scores.insert(w.name.clone(), 8);
                positions.insert(w.name.clone(), 1);
            }
        }
    }
    if scores.is_empty() {
        if let Some(ref wn) = weak_name {
            if index.contains_key(wn) && omit.is_empty() && !hold && !quiet {
                uncertain = true;
                scores.insert(wn.clone(), 4);
                positions.insert(wn.clone(), 1);
            }
        }
    }

    if hold
        || scores.get("grill-me").copied().unwrap_or(0) >= 18
        || scores.get("brainstorming").copied().unwrap_or(0) >= 14
    {
        if scores.contains_key("grill-with-docs") {
            add_step(&mut steps, index.get("grill-with-docs"));
        } else {
            add_step(
                &mut steps,
                index
                    .get("grill-me")
                    .or_else(|| index.get("grill-with-docs"))
                    .or_else(|| index.get("brainstorming")),
            );
        }
    }

    static FIN_RE: OnceLock<Regex> = OnceLock::new();
    static DASH_RE: OnceLock<Regex> = OnceLock::new();
    static UI_WORD_RE: OnceLock<Regex> = OnceLock::new();
    static CHECK_RE: OnceLock<Regex> = OnceLock::new();
    static PROD_RE: OnceLock<Regex> = OnceLock::new();
    static DOMAIN_RE: OnceLock<Regex> = OnceLock::new();
    static PPT_BEFORE_XLS: OnceLock<Regex> = OnceLock::new();
    static JUST_TEST_RE: OnceLock<Regex> = OnceLock::new();

    let fin_re = FIN_RE.get_or_init(|| Regex::new(r"财务|经营|毛利|营收|利润|销售数据").unwrap());
    let dash_re = DASH_RE.get_or_init(|| Regex::new(r"看板|驾驶舱|仪表盘|分析平台|总览|大屏").unwrap());
    let ui_word_re = UI_WORD_RE.get_or_init(|| Regex::new(r"界面|风格|外观|样式|改版|页面").unwrap());
    let check_re = CHECK_RE.get_or_init(|| Regex::new(r"检查|把关|审查|质量").unwrap());
    let prod_re = PROD_RE.get_or_init(|| Regex::new(r"后台|网站|平台|产品|应用|软件|系统").unwrap());
    let domain_re = DOMAIN_RE.get_or_init(|| Regex::new(r"业务概念|统一口径|领域|术语|数据口径|业务模型|完整工作流").unwrap());
    let ppt_before_xls = PPT_BEFORE_XLS.get_or_init(|| Regex::new(r"(?i)先.*(ppt|演示).*再.*(表格|excel)").unwrap());
    let just_test_re = JUST_TEST_RE.get_or_init(|| Regex::new(r"^我(只是|刚才|刚刚).{0,4}测试").unwrap());

    let tags = &opts.project.tags;
    let finance = fin_re.is_match(&all) || (project_task && tags.iter().any(|t| t == "finance"));
    let dashboard = dash_re.is_match(&all);
    let special = if finance && dashboard {
        index.get("finance-dashboard").cloned()
    } else {
        None
    };
    if let Some(ref sp) = special {
        if !omit.contains("dashboard-design") {
            let k = short_name(&sp.id).to_lowercase();
            scores.insert(k.clone(), 24);
            let p = positions
                .get("dashboard-design")
                .or_else(|| positions.get(&k))
                .copied()
                .unwrap_or(1);
            positions.insert(k, p);
            scores.remove("dashboard-design");
        }
    }

    if project_task && ui_word_re.is_match(&all) {
        if tags.iter().any(|t| t == "glass") {
            add_step(&mut steps, index.get("liquid-glass"));
        }
        if tags.iter().any(|t| t == "web" || t == "native") {
            add_step(&mut steps, index.get("impeccable"));
        }
    }
    if project_task && !tags.is_empty() && check_re.is_match(&all) {
        add_step(&mut steps, index.get("code-review"));
    }

    for [flow_name, flow_steps] in &opts.flows {
        if !includes(&all, flow_name) {
            continue;
        }
        for token in flow_steps.split_whitespace() {
            add_step(&mut steps, index.get(&short_name(token).to_lowercase()));
        }
        break;
    }

    if let Some(ref sp) = special {
        let sp_k = short_name(&sp.id).to_lowercase();
        if hold && dashboard && scores.contains_key(&sp_k) {
            scores.remove("impeccable");
            if !all.contains("原型") {
                scores.remove("prototype");
            }
        }
    }

    let mut ordered: Vec<String> = scores.keys().cloned().collect();
    ordered.sort_by(|a, b| {
        positions
            .get(a)
            .cmp(&positions.get(b))
            .then_with(|| scores.get(b).cmp(&scores.get(a)))
            .then_with(|| a.cmp(b))
    });

    let product = dashboard || prod_re.is_match(&all);
    if (explicit_flow || idea) && product && domain_re.is_match(&all) {
        add_step(&mut steps, index.get("domain-modeling"));
    }
    if ordered.iter().any(|k| k == "spreadsheets")
        && ordered.iter().any(|k| k == "presentations")
        && positions.get("spreadsheets") == positions.get("presentations")
        && !ppt_before_xls.is_match(&all)
    {
        add_step(&mut steps, index.get("spreadsheets"));
    }
    for k in &ordered {
        if k == "grill-me" && positive.contains("grill-with-docs") {
            continue;
        }
        if hold && k == "tdd" {
            continue;
        }
        add_step(&mut steps, index.get(k));
    }

    if !steps.is_empty() && (idea || explicit_flow) && product && (dashboard || explicit_flow) {
        add_step(&mut steps, index.get("product-review"));
        add_step(&mut steps, index.get("plan"));
    }
    if !steps.is_empty() && explicit_flow && positive.contains("diagnosing-bugs") {
        add_step(&mut steps, index.get("tdd"));
        add_step(&mut steps, index.get("code-review"));
    }
    if !steps.is_empty() && explicit_flow && positive.contains("prototype") {
        add_step(&mut steps, index.get("impeccable"));
    }
    if explicit_flow && steps.len() == 1 {
        let first_id = steps[0].id.clone();
        for fav in &prefs.stars {
            if fav.first() != Some(&first_id) {
                continue;
            }
            for key in fav {
                let sn = short_name(key).to_lowercase();
                if let Some(r) = index.get(&sn) {
                    if &r.id == key {
                        add_step(&mut steps, Some(r));
                    }
                }
            }
            if steps.len() > 1 {
                break;
            }
        }
    }

    let mut deep = false;
    let reconsider = !visual
        && !hold
        && !follow
        && omit.is_empty()
        && (uncertain
            || ambiguous_phrase
            || (steps.is_empty() && all.chars().count() > 6)
            || explicit_flow
            || parts.len() >= 5);

    if (opts.mode == "deep" || (opts.allow_rerank && smart)) && reconsider {
        let mut names = Vec::new();
        for r in &pool {
            let sn = short_name(&r.id).to_lowercase();
            if index.contains_key(&sn) && !names.contains(&sn) {
                names.push(sn);
            }
        }
        let input = if active_text.chars().count() > 2400 {
            if !queries.is_empty() {
                queries.join("，")
            } else {
                let head: String = active_text.chars().take(1050).collect();
                let tail_skip = active_text.chars().count().saturating_sub(1300);
                let tail: String = active_text.chars().skip(tail_skip).collect();
                format!("{} … {}", head, tail)
            }
        } else {
            active_text.to_string()
        };
        if !names.is_empty() {
            if let Some((proposed, tier)) = worker.rerank(&input, &names) {
                let mut filtered = Vec::new();
                for k in proposed {
                    if names.contains(&k) {
                        add_step(&mut filtered, index.get(&k));
                    }
                }
                if !filtered.is_empty() {
                    deep = true;
                    used_tier = tier;
                    if uncertain {
                        steps.clear();
                        uncertain = false;
                    }
                    for r in steps {
                        add_step(&mut filtered, Some(&r));
                    }
                    steps = filtered;
                }
            }
        }
    }

    if hold && !steps.is_empty() {
        let first_sn = short_name(&steps[0].id).to_lowercase();
        let allowed_discuss_lead =
            first_sn.starts_with("grill-") || first_sn == "brainstorming";
        if !allowed_discuss_lead {
            return RecommendResult {
                hold: true,
                used_selection,
                tier: used_tier,
                ..RecommendResult::default()
            };
        }
    }
    if !hold && steps.len() == 1 && !explicit_flow && just_test_re.is_match(&all) {
        return RecommendResult::default();
    }
    if quiet
        && steps.len() == 1
        && scores
            .get(&short_name(&steps[0].id).to_lowercase())
            .copied()
            .unwrap_or(0)
            < 8
        && !hold
        && !deep
        && !visual
        && opts.trigger != TriggerKind::ManualSearch
    {
        uncertain = true;
    }

    let mut omit_vec: Vec<String> = omit.into_iter().collect();
    omit_vec.sort();
    RecommendResult {
        steps: steps.iter().map(to_step).collect(),
        visual,
        weak: uncertain,
        reconsider,
        hold,
        deep,
        resume: false,
        omit: omit_vec,
        project: project_task && !tags.is_empty(),
        used_selection,
        tier: used_tier,
    }
}
