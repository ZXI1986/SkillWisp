use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::OnceLock;
use std::time::{SystemTime, UNIX_EPOCH};

use crate::host::{expand_tilde, HostProfile, HostRegistry};
use crate::match_engine::{is_sensitive, short_name};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct SkillRow {
    pub id: String,
    pub host_id: String,
    pub title: String,
    pub cat: String,
    pub desc: String,
    pub kind: String,
    pub source: String,
    pub status: String,
    #[serde(default)]
    pub manual: bool,
    #[serde(default)]
    pub ambiguous: bool,
    #[serde(default)]
    pub is_new: bool,
    /// 可选指令摘要（供无原生技能注册表的自定义宿主生成模板提示词）。
    #[serde(default)]
    pub prompt_hint: String,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct HostCatalog {
    pub host_id: String,
    pub rows: BTreeMap<String, SkillRow>,
    pub updated_at: u64,
    pub stale: bool,
    pub local_only: bool,
    pub signature: String,
}

impl HostCatalog {
    pub fn usable_count(&self) -> usize {
        self.rows
            .values()
            .filter(|r| r.kind == "技能" && matches!(r.status.as_str(), "已注册" | "手动调用"))
            .count()
    }
}

/// 并发多宿主技能池管理器：同时缓存并独立维护所有启用宿主的技能快照，互不串味。
#[derive(Debug, Clone, Default)]
pub struct MultiHostCatalog {
    pub catalogs: HashMap<String, HostCatalog>,
}

impl MultiHostCatalog {
    pub fn get(&self, host_id: &str) -> Option<&HostCatalog> {
        self.catalogs.get(host_id)
    }

    pub fn sync_all(
        &mut self,
        registry: &HostRegistry,
        home: &Path,
        labels: &HashMap<String, [String; 2]>,
    ) -> HashMap<String, usize> {
        let mut counts = HashMap::new();
        for profile in registry.enabled_hosts() {
            let cat = self.sync_host(profile, home, labels);
            counts.insert(profile.id.clone(), cat.usable_count());
        }
        counts
    }

    pub fn sync_host(
        &mut self,
        profile: &HostProfile,
        home: &Path,
        labels: &HashMap<String, [String; 2]>,
    ) -> &HostCatalog {
        let prev = self.catalogs.get(&profile.id);
        let next = scan_host_catalog(profile, home, labels, prev);
        self.catalogs.insert(profile.id.clone(), next);
        self.catalogs.get(&profile.id).expect("inserted")
    }
}

fn valid_skill_id(id: &str) -> bool {
    static RE: OnceLock<Regex> = OnceLock::new();
    let re = RE.get_or_init(|| Regex::new(r"^[A-Za-z0-9_.:+-]{1,140}$").unwrap());
    re.is_match(id)
}

fn now_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

/// 解析 SKILL.md 头部 front matter（支持 LF 与 CRLF，限制读取 8 KiB，绝不执行任何脚本）。
#[derive(Debug, Clone, Default)]
pub struct ParsedSkillMeta {
    pub name: String,
    pub display_name: String,
    pub description: String,
    pub manual: bool,
}

pub fn parse_skill_front_matter(raw: &str) -> ParsedSkillMeta {
    let normalized = raw.replace("\r\n", "\n");
    let mut out = ParsedSkillMeta::default();
    let Some(rest) = normalized.strip_prefix("---\n") else {
        return out;
    };
    let Some((meta, _body)) = rest.split_once("\n---") else {
        return out;
    };

    for line in meta.lines() {
        let trimmed = line.trim();
        if let Some(val) = trimmed.strip_prefix("name:") {
            out.name = strip_yaml_scalar(val);
        } else if let Some(val) = trimmed.strip_prefix("display_name:") {
            out.display_name = strip_yaml_scalar(val);
        } else if let Some(val) = trimmed.strip_prefix("description:") {
            out.description = strip_yaml_scalar(val);
        } else if trimmed == "disable-model-invocation: true"
            || trimmed == "allow_implicit_invocation: false"
        {
            out.manual = true;
        }
    }
    out
}

fn strip_yaml_scalar(s: &str) -> String {
    let t = s.trim();
    if t.len() >= 2
        && ((t.starts_with('"') && t.ends_with('"')) || (t.starts_with('\'') && t.ends_with('\'')))
    {
        t[1..t.len() - 1].trim().to_string()
    } else {
        t.to_string()
    }
}

/// 分类与展示标题推导（复用并兼容 0.4.0 assistant.py 的中文自动归类逻辑）。
pub fn classify_skill(
    key: &str,
    meta: &ParsedSkillMeta,
    override_desc: Option<&str>,
    labels: &HashMap<String, [String; 2]>,
) -> (String, String, String, bool) {
    let raw_desc = override_desc
        .filter(|s| !s.trim().is_empty())
        .unwrap_or(&meta.description);
    let mut text: String = raw_desc
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .chars()
        .take(320)
        .collect();
    if is_sensitive(&text) {
        text.clear();
    }

    if let Some([cat, title]) = labels.get(key).or_else(|| labels.get(short_name(key))) {
        return (cat.clone(), title.clone(), text, meta.manual);
    }

    let mut title = if !meta.display_name.is_empty() {
        meta.display_name.clone()
    } else {
        short_name(key).to_string()
    };
    let mut category = "其他技能".to_string();
    let lower = text.to_lowercase();

    let rules: &[(&[&str], &str, &str)] = &[
        (&["invoice", "发票", "报销"], "办公", "发票与报销"),
        (&["spreadsheet", "excel", "表格"], "办公", "表格处理"),
        (&["presentation", "slides", "演示文稿"], "办公", "演示文稿"),
        (&["translat", "翻译"], "办公", "语言翻译"),
        (&["transcri", "会议纪要", "转录"], "办公", "语音转写"),
        (&["pdf"], "办公", "PDF 处理"),
        (&["image", "illustrat", "图像", "插画"], "产品与界面", "图像处理"),
        (&["design", "设计"], "产品与界面", "界面设计"),
        (&["test", "测试"], "工程交付", "软件测试"),
        (&["debug", "诊断"], "工程交付", "故障诊断"),
        (&["code review", "代码审查"], "工程交付", "代码审查"),
        (&["research", "调研"], "需求与调研", "资料调研"),
    ];
    for (terms, cat, name) in rules {
        if terms.iter().any(|t| lower.contains(t)) {
            category = (*cat).to_string();
            if meta.display_name.is_empty() {
                title = (*name).to_string();
            }
            break;
        }
    }

    if title == short_name(key) && text.chars().any(|c| ('\u{4e00}'..='\u{9fa5}').contains(&c)) {
        if let Some(first) = text
            .split(['，', '。', '！', '？', '；'])
            .next()
            .filter(|s| !s.is_empty())
        {
            title = first.chars().take(16).collect();
        }
    }
    let title: String = title.chars().take(64).collect();
    (category, title, text, meta.manual)
}

/// 检查全局技能条目路径安全性：
/// 允许指向用户自身技能根目录（含 `~/.agents/skills`、`~/.codex/skills`、`~/.gemini/`、`~/.claude/`、`~/.workbuddy/`）的受控符号链接。
fn is_allowed_global_skill_file(file: &Path, home: &Path) -> bool {
    let Ok(canonical) = fs::canonicalize(file) else {
        return false;
    };
    let Ok(meta) = fs::metadata(&canonical) else {
        return false;
    };
    if !meta.is_file() || meta.len() > 262_144 {
        return false;
    }
    let Ok(canon_home) = fs::canonicalize(home) else {
        return canonical.starts_with(home);
    };
    let allowed_roots = [
        canon_home.join(".agents"),
        canon_home.join(".codex"),
        canon_home.join(".gemini"),
        canon_home.join(".claude"),
        canon_home.join(".workbuddy"),
        canon_home.join(".codebuddy"),
    ];
    allowed_roots.iter().any(|r| canonical.starts_with(r)) || canonical.starts_with(&canon_home)
}

fn read_bounded_utf8(path: &Path, limit: usize) -> Option<String> {
    let bytes = fs::read(path).ok()?;
    let slice = if bytes.len() > limit {
        &bytes[..limit]
    } else {
        &bytes[..]
    };
    Some(String::from_utf8_lossy(slice).into_owned())
}

/// 尝试通过 Codex CLI `app-server` 查询权威已注册技能列表。
fn query_codex_cli_registry() -> Result<Vec<(String, PathBuf, bool, String)>, String> {
    let candidates = [
        "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
        "/Applications/Codex.app/Contents/Resources/codex",
        "/opt/homebrew/bin/codex",
        "/usr/local/bin/codex",
        "codex",
    ];
    let exe = candidates
        .iter()
        .find(|p| {
            let path = Path::new(p);
            if path.is_absolute() {
                path.is_file()
            } else {
                Command::new(p)
                    .arg("--version")
                    .stdout(Stdio::null())
                    .stderr(Stdio::null())
                    .status()
                    .map(|s| s.success())
                    .unwrap_or(false)
            }
        })
        .ok_or_else(|| "codex executable not found".to_string())?;

    let neutral = std::env::temp_dir();
    let mut child = Command::new(exe)
        .arg("app-server")
        .current_dir(&neutral)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| e.to_string())?;

    let mut stdin = child.stdin.take().ok_or("no stdin")?;
    let stdout = child.stdout.take().ok_or("no stdout")?;
    let mut reader = BufReader::new(stdout);

    let reqs = [
        serde_json::json!({
            "id": 1,
            "method": "initialize",
            "params": { "clientInfo": { "name": "skiiil-core", "version": "0.5.0" } }
        }),
        serde_json::json!({
            "id": 2,
            "method": "skills/list",
            "params": { "cwds": [neutral.to_string_lossy()], "forceReload": true }
        }),
    ];

    let mut last_resp = Value::Null;
    for (idx, req) in reqs.iter().enumerate() {
        let id = (idx + 1) as i64;
        writeln!(stdin, "{}", req).map_err(|e| e.to_string())?;
        stdin.flush().map_err(|e| e.to_string())?;
        let mut line = String::new();
        loop {
            line.clear();
            let n = reader.read_line(&mut line).map_err(|e| e.to_string())?;
            if n == 0 {
                let _ = child.kill();
                return Err("codex app-server EOF".into());
            }
            if let Ok(v) = serde_json::from_str::<Value>(&line) {
                if v.get("id").and_then(|x| x.as_i64()) == Some(id) {
                    if v.get("error").is_some() {
                        let _ = child.kill();
                        return Err("codex skills/list error".into());
                    }
                    last_resp = v;
                    break;
                }
            }
        }
    }
    let _ = child.kill();
    let _ = child.wait();

    let group = last_resp
        .pointer("/result/data/0")
        .ok_or("missing skills data")?;
    if group
        .get("errors")
        .and_then(|e| e.as_array())
        .map(|a| !a.is_empty())
        .unwrap_or(false)
    {
        return Err("codex skills/list reported errors".into());
    }
    let skills = group
        .get("skills")
        .and_then(|s| s.as_array())
        .ok_or("missing skills array")?;
    if skills.is_empty() {
        return Err("empty codex skills list".into());
    }

    let mut out = Vec::new();
    for item in skills {
        if item.get("scope").and_then(|s| s.as_str()) == Some("repo") {
            continue;
        }
        let Some(name) = item.get("name").and_then(|s| s.as_str()) else {
            continue;
        };
        let Some(path) = item.get("path").and_then(|s| s.as_str()) else {
            continue;
        };
        let enabled = item
            .get("enabled")
            .and_then(|b| b.as_bool())
            .unwrap_or(false);
        let desc = item
            .get("description")
            .and_then(|s| s.as_str())
            .unwrap_or("")
            .to_string();
        out.push((name.to_string(), PathBuf::from(path), enabled, desc));
    }
    Ok(out)
}

/// 扫描单个宿主的专属技能目录并生成严格隔离的 `HostCatalog`。
pub fn scan_host_catalog(
    profile: &HostProfile,
    home: &Path,
    labels: &HashMap<String, [String; 2]>,
    previous: Option<&HostCatalog>,
) -> HostCatalog {
    let mut rows: BTreeMap<String, SkillRow> = BTreeMap::new();
    let mut local_only = false;
    let mut hasher = Sha256::new();
    hasher.update(profile.id.as_bytes());

    if profile.use_codex_cli_registry {
        match query_codex_cli_registry() {
            Ok(entries) => {
                for (id, file, enabled, api_desc) in entries {
                    if !valid_skill_id(&id) || !file.is_file() {
                        continue;
                    }
                    let raw = read_bounded_utf8(&file, 8192).unwrap_or_default();
                    let meta = parse_skill_front_matter(&raw);
                    let (cat, title, desc, manual) =
                        classify_skill(&id, &meta, Some(&api_desc), labels);
                    let source = id
                        .split_once(':')
                        .map(|(g, _)| g.to_string())
                        .unwrap_or_else(|| "本机".into());
                    let status = if manual && enabled {
                        "手动调用"
                    } else if enabled {
                        "已注册"
                    } else {
                        "已停用"
                    };
                    hasher.update(id.as_bytes());
                    hasher.update(status.as_bytes());
                    rows.insert(
                        id.clone(),
                        SkillRow {
                            id,
                            host_id: profile.id.clone(),
                            title,
                            cat,
                            desc,
                            kind: "技能".into(),
                            source,
                            status: status.into(),
                            manual,
                            ambiguous: false,
                            is_new: false,
                            prompt_hint: String::new(),
                        },
                    );
                }
            }
            Err(_) => {
                // Codex CLI 临时故障时，若已有已核验快照则保留旧快照并标 stale，不降级覆盖
                if let Some(prev) = previous.filter(|p| !p.rows.is_empty() && !p.local_only) {
                    let mut kept = prev.clone();
                    kept.stale = true;
                    return kept;
                }
                local_only = true;
                scan_filesystem_roots(profile, home, labels, &mut rows, &mut hasher, true);
            }
        }
    } else {
        scan_filesystem_roots(profile, home, labels, &mut rows, &mut hasher, false);
        if rows.is_empty() && profile.fallback_shared_prompt_pool {
            let shared = home.join(".agents/skills");
            scan_flat_skill_dir(
                &shared,
                profile,
                home,
                "共享提示词",
                labels,
                &mut rows,
                &mut hasher,
                false,
            );
        }
    }

    // 计算短名歧义与新增标记
    let mut short_counts: HashMap<String, usize> = HashMap::new();
    for r in rows.values() {
        if r.kind == "技能" && matches!(r.status.as_str(), "已注册" | "手动调用" | "本地文件")
        {
            *short_counts
                .entry(short_name(&r.id).to_lowercase())
                .or_insert(0) += 1;
        }
    }
    for (k, r) in rows.iter_mut() {
        let sn = short_name(k).to_lowercase();
        r.ambiguous = short_counts.get(&sn).copied().unwrap_or(0) > 1;
        if let Some(prev) = previous {
            r.is_new = !prev.rows.contains_key(k) && !prev.rows.is_empty();
        }
    }

    HostCatalog {
        host_id: profile.id.clone(),
        rows,
        updated_at: now_secs(),
        stale: false,
        local_only,
        signature: format!("{:x}", hasher.finalize()),
    }
}

fn scan_filesystem_roots(
    profile: &HostProfile,
    home: &Path,
    labels: &HashMap<String, [String; 2]>,
    rows: &mut BTreeMap<String, SkillRow>,
    hasher: &mut Sha256,
    mark_local_file: bool,
) {
    for spec in &profile.skill_roots {
        let root = expand_tilde(&spec.path, home);
        if !root.exists() {
            continue;
        }
        if spec.plugin_nested {
            if let Ok(plugins) = fs::read_dir(&root) {
                for plugin in plugins.flatten() {
                    let plugin_path = plugin.path();
                    if !plugin_path.is_dir() {
                        continue;
                    }
                    let plugin_name = plugin.file_name().to_string_lossy().into_owned();
                    let skills_dir = plugin_path.join("skills");
                    if skills_dir.is_dir() {
                        scan_nested_plugin_dir(
                            &skills_dir,
                            &plugin_name,
                            profile,
                            home,
                            &spec.source_label,
                            labels,
                            rows,
                            hasher,
                            mark_local_file,
                        );
                    }
                }
            }
        } else if spec.legacy_markdown_commands {
            scan_legacy_commands_dir(
                &root,
                profile,
                home,
                &spec.source_label,
                labels,
                rows,
                hasher,
            );
        } else {
            scan_flat_skill_dir(
                &root,
                profile,
                home,
                &spec.source_label,
                labels,
                rows,
                hasher,
                mark_local_file,
            );
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn scan_flat_skill_dir(
    root: &Path,
    profile: &HostProfile,
    home: &Path,
    source_label: &str,
    labels: &HashMap<String, [String; 2]>,
    rows: &mut BTreeMap<String, SkillRow>,
    hasher: &mut Sha256,
    mark_local_file: bool,
) {
    let Ok(entries) = fs::read_dir(root) else {
        return;
    };
    for entry in entries.flatten() {
        let dir = entry.path();
        let file = dir.join("SKILL.md");
        if !is_allowed_global_skill_file(&file, home) {
            continue;
        }
        let Some(raw) = read_bounded_utf8(&file, 8192) else {
            continue;
        };
        let meta = parse_skill_front_matter(&raw);
        let folder_name = entry.file_name().to_string_lossy().into_owned();
        let key = if !meta.name.is_empty() && valid_skill_id(&meta.name) {
            meta.name.clone()
        } else {
            folder_name
        };
        if !valid_skill_id(&key) || rows.contains_key(&key) {
            continue;
        }
        let (cat, title, desc, manual) = classify_skill(&key, &meta, None, labels);
        let status = if mark_local_file {
            "本地文件"
        } else if manual {
            "手动调用"
        } else {
            "已注册"
        };
        hasher.update(key.as_bytes());
        hasher.update(desc.as_bytes());
        rows.insert(
            key.clone(),
            SkillRow {
                id: key,
                host_id: profile.id.clone(),
                title,
                cat,
                desc: desc.clone(),
                kind: "技能".into(),
                source: source_label.into(),
                status: status.into(),
                manual,
                ambiguous: false,
                is_new: false,
                prompt_hint: desc,
            },
        );
    }
}

#[allow(clippy::too_many_arguments)]
fn scan_nested_plugin_dir(
    skills_dir: &Path,
    plugin_name: &str,
    profile: &HostProfile,
    home: &Path,
    source_label: &str,
    labels: &HashMap<String, [String; 2]>,
    rows: &mut BTreeMap<String, SkillRow>,
    hasher: &mut Sha256,
    mark_local_file: bool,
) {
    let Ok(entries) = fs::read_dir(skills_dir) else {
        return;
    };
    for entry in entries.flatten() {
        let file = entry.path().join("SKILL.md");
        if !is_allowed_global_skill_file(&file, home) {
            continue;
        }
        let Some(raw) = read_bounded_utf8(&file, 8192) else {
            continue;
        };
        let meta = parse_skill_front_matter(&raw);
        let base = if !meta.name.is_empty() && valid_skill_id(&meta.name) {
            meta.name.clone()
        } else {
            entry.file_name().to_string_lossy().into_owned()
        };
        let key = if valid_skill_id(plugin_name) {
            format!("{}:{}", plugin_name, base)
        } else {
            base
        };
        if !valid_skill_id(&key) || rows.contains_key(&key) {
            continue;
        }
        let (cat, title, desc, manual) = classify_skill(&key, &meta, None, labels);
        let status = if mark_local_file {
            "本地文件"
        } else if manual {
            "手动调用"
        } else {
            "已注册"
        };
        hasher.update(key.as_bytes());
        rows.insert(
            key.clone(),
            SkillRow {
                id: key,
                host_id: profile.id.clone(),
                title,
                cat,
                desc: desc.clone(),
                kind: "技能".into(),
                source: format!("{} · {}", source_label, plugin_name),
                status: status.into(),
                manual,
                ambiguous: false,
                is_new: false,
                prompt_hint: desc,
            },
        );
    }
}

fn scan_legacy_commands_dir(
    root: &Path,
    profile: &HostProfile,
    home: &Path,
    source_label: &str,
    labels: &HashMap<String, [String; 2]>,
    rows: &mut BTreeMap<String, SkillRow>,
    hasher: &mut Sha256,
) {
    let Ok(entries) = fs::read_dir(root) else {
        return;
    };
    for entry in entries.flatten() {
        let file = entry.path();
        if file.extension().and_then(|e| e.to_str()) != Some("md") {
            continue;
        }
        if !is_allowed_global_skill_file(&file, home) {
            continue;
        }
        let Some(stem) = file.file_stem().and_then(|s| s.to_str()) else {
            continue;
        };
        if !valid_skill_id(stem) || rows.contains_key(stem) {
            continue;
        }
        let Some(raw) = read_bounded_utf8(&file, 8192) else {
            continue;
        };
        let meta = parse_skill_front_matter(&raw);
        let (cat, title, desc, manual) = classify_skill(stem, &meta, None, labels);
        hasher.update(stem.as_bytes());
        rows.insert(
            stem.to_string(),
            SkillRow {
                id: stem.to_string(),
                host_id: profile.id.clone(),
                title,
                cat,
                desc: desc.clone(),
                kind: "技能".into(),
                source: source_label.into(),
                status: if manual { "手动调用" } else { "已注册" }.into(),
                manual,
                ambiguous: false,
                is_new: false,
                prompt_hint: desc,
            },
        );
    }
}

/// 扫描用户显式选定项目的项目专属技能（仅驻留内存，严格禁止符号链接逃逸，状态标为「待确认」）。
pub fn scan_project_skills(project_dir: &Path, profile: &HostProfile) -> HashMap<String, SkillRow> {
    let mut out = HashMap::new();
    let Ok(canon_root) = fs::canonicalize(project_dir) else {
        return out;
    };
    for rel in &profile.project_skill_dirs {
        let dir = canon_root.join(rel);
        let Ok(canon_dir) = fs::canonicalize(&dir) else {
            continue;
        };
        if !canon_dir.starts_with(&canon_root) || canon_dir != dir {
            continue;
        }
        let Ok(entries) = fs::read_dir(&canon_dir) else {
            continue;
        };
        for entry in entries.flatten() {
            let key = entry.file_name().to_string_lossy().into_owned();
            if !valid_skill_id(&key) || key.contains(':') {
                continue;
            }
            let file = entry.path().join("SKILL.md");
            let Ok(lmeta) = fs::symlink_metadata(&file) else {
                continue;
            };
            if lmeta.file_type().is_symlink() || !lmeta.is_file() || lmeta.len() > 65_536 {
                continue;
            }
            let Ok(canon_file) = fs::canonicalize(&file) else {
                continue;
            };
            if !canon_file.starts_with(&canon_root) {
                continue;
            }
            let Some(raw) = read_bounded_utf8(&file, 65_536) else {
                continue;
            };
            let meta = parse_skill_front_matter(&raw);
            if meta.name != key {
                continue;
            }
            let mut desc: String = meta.description.chars().take(180).collect();
            if is_sensitive(&desc) {
                desc.clear();
            }
            out.insert(
                key.clone(),
                SkillRow {
                    id: key.clone(),
                    host_id: profile.id.clone(),
                    title: if meta.display_name.is_empty() {
                        key
                    } else {
                        meta.display_name
                    },
                    cat: "当前项目".into(),
                    desc,
                    kind: "技能".into(),
                    source: "项目".into(),
                    status: "待确认".into(),
                    manual: meta.manual,
                    ambiguous: false,
                    is_new: false,
                    prompt_hint: String::new(),
                },
            );
        }
    }
    out
}
