use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};

/// 写入语法协议：按前台宿主原生约定格式化技能调用前缀。
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum InsertSyntax {
    /// Codex 风格：`$skill`
    DollarPrefix,
    /// Claude / WorkBuddy 风格：`/skill`
    SlashPrefix,
    /// Antigravity 风格：优先自然语言显式点名技能（slash 命令仅用于内置斜杠）
    AntigravityPrompt,
    /// 无原生技能注册机制的自定义宿主 / DeepSeek 桌面套壳：注入精炼指令模板
    TemplatePrompt,
}

/// 监听范围硬约束：始终严格限制在白名单宿主的“主对话输入框”控件内。
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ListenScope {
    /// 仅监听主对话输入框（含输入框内划词选区）；严禁全局鼠标监控及聊天区/侧栏/其他应用监听。
    ComposerOnly,
}

/// 平台主输入框指纹规则：供 macOS AX / Windows UIA 精确验证控件身份，排除搜索框与聊天历史区。
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ComposerFingerprint {
    pub mac_roles: Vec<String>,
    pub mac_dom_classes: Vec<String>,
    pub min_sibling_buttons: usize,
    pub min_width: u32,
    pub win_control_types: Vec<String>,
    pub win_automation_id_hints: Vec<String>,
    pub forbid_password_or_readonly: bool,
    pub allow_in_composer_selection: bool,
}

/// 技能发现目录条目。
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct SkillRootSpec {
    /// 支持以 `~/` 开头，按当前用户目录展开。
    pub path: String,
    /// 是否扫描 `<root>/<plugin>/skills/<skill>/SKILL.md` 二级插件布局。
    #[serde(default)]
    pub plugin_nested: bool,
    /// 是否扫描旧式平铺命令 `<root>/<name>.md`（如 `~/.claude/commands/`）。
    #[serde(default)]
    pub legacy_markdown_commands: bool,
    /// 标签来源名。
    pub source_label: String,
}

/// 单个智能体宿主适配配置。
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct HostProfile {
    pub id: String,
    pub display_name: String,
    pub enabled: bool,
    pub builtin: bool,
    pub mac_bundle_ids: Vec<String>,
    pub win_process_names: Vec<String>,
    pub listen_scope: ListenScope,
    pub syntax: InsertSyntax,
    pub composer: ComposerFingerprint,
    pub skill_roots: Vec<SkillRootSpec>,
    /// 项目级技能相对目录（仅用户显式选定项目后读取，保持内存隔离）。
    pub project_skill_dirs: Vec<String>,
    /// 是否优先调用 Codex CLI `skills/list` 作为权威注册表。
    #[serde(default)]
    pub use_codex_cli_registry: bool,
    /// 无原生技能体系的自定义宿主，可回退绑定共享提示词/技能目录。
    #[serde(default)]
    pub fallback_shared_prompt_pool: bool,
}

impl HostProfile {
    pub fn matches_mac_bundle(&self, bundle_id: &str) -> bool {
        self.enabled
            && self
                .mac_bundle_ids
                .iter()
                .any(|b| b.eq_ignore_ascii_case(bundle_id))
    }

    pub fn matches_win_process(&self, process_name: &str) -> bool {
        let norm = process_name.trim().to_ascii_lowercase();
        self.enabled
            && self
                .win_process_names
                .iter()
                .any(|p| p.to_ascii_lowercase() == norm)
    }
}

/// 可插拔宿主注册表：支持多宿主并发启用与混合监听。
#[derive(Debug, Clone)]
pub struct HostRegistry {
    profiles: Vec<HostProfile>,
    by_id: HashMap<String, usize>,
}

impl HostRegistry {
    pub fn with_builtins() -> Self {
        let builtins = vec![
            HostProfile {
                id: "codex".into(),
                display_name: "Codex".into(),
                enabled: true,
                builtin: true,
                mac_bundle_ids: vec!["com.openai.codex".into()],
                win_process_names: vec!["Codex.exe".into(), "ChatGPT.exe".into()],
                listen_scope: ListenScope::ComposerOnly,
                syntax: InsertSyntax::DollarPrefix,
                composer: ComposerFingerprint {
                    mac_roles: vec!["AXTextArea".into()],
                    mac_dom_classes: vec!["ProseMirror".into()],
                    min_sibling_buttons: 2,
                    min_width: 220,
                    win_control_types: vec!["Edit".into(), "Document".into()],
                    win_automation_id_hints: vec!["prompt-textarea".into(), "composer".into()],
                    forbid_password_or_readonly: true,
                    allow_in_composer_selection: true,
                },
                skill_roots: vec![
                    SkillRootSpec {
                        path: "~/.codex/skills".into(),
                        plugin_nested: false,
                        legacy_markdown_commands: false,
                        source_label: "Codex".into(),
                    },
                    SkillRootSpec {
                        path: "~/.agents/skills".into(),
                        plugin_nested: false,
                        legacy_markdown_commands: false,
                        source_label: "共享".into(),
                    },
                ],
                project_skill_dirs: vec![".codex/skills".into(), ".agents/skills".into()],
                use_codex_cli_registry: true,
                fallback_shared_prompt_pool: false,
            },
            HostProfile {
                id: "antigravity".into(),
                display_name: "Antigravity".into(),
                enabled: true,
                builtin: true,
                mac_bundle_ids: vec!["com.google.antigravity".into()],
                win_process_names: vec!["Antigravity.exe".into()],
                listen_scope: ListenScope::ComposerOnly,
                syntax: InsertSyntax::AntigravityPrompt,
                composer: ComposerFingerprint {
                    mac_roles: vec!["AXTextArea".into()],
                    mac_dom_classes: vec![
                        "ProseMirror".into(),
                        "lexical".into(),
                        "composer".into(),
                        "chat-input".into(),
                    ],
                    min_sibling_buttons: 1,
                    min_width: 220,
                    win_control_types: vec!["Edit".into(), "Document".into()],
                    win_automation_id_hints: vec!["chat-input".into(), "composer".into()],
                    forbid_password_or_readonly: true,
                    allow_in_composer_selection: true,
                },
                skill_roots: vec![
                    SkillRootSpec {
                        path: "~/.gemini/config/skills".into(),
                        plugin_nested: false,
                        legacy_markdown_commands: false,
                        source_label: "Antigravity".into(),
                    },
                    SkillRootSpec {
                        path: "~/.gemini/config/plugins".into(),
                        plugin_nested: true,
                        legacy_markdown_commands: false,
                        source_label: "AGY 插件".into(),
                    },
                    SkillRootSpec {
                        path: "~/.gemini/antigravity/builtin/skills".into(),
                        plugin_nested: false,
                        legacy_markdown_commands: false,
                        source_label: "AGY 内置".into(),
                    },
                    SkillRootSpec {
                        path: "~/.agents/skills".into(),
                        plugin_nested: false,
                        legacy_markdown_commands: false,
                        source_label: "共享".into(),
                    },
                ],
                project_skill_dirs: vec![".agents/skills".into(), ".gemini/skills".into()],
                use_codex_cli_registry: false,
                fallback_shared_prompt_pool: false,
            },
            HostProfile {
                id: "claude".into(),
                display_name: "Claude Desktop".into(),
                enabled: true,
                builtin: true,
                mac_bundle_ids: vec!["com.anthropic.claudefordesktop".into()],
                win_process_names: vec!["Claude.exe".into()],
                listen_scope: ListenScope::ComposerOnly,
                syntax: InsertSyntax::SlashPrefix,
                composer: ComposerFingerprint {
                    mac_roles: vec!["AXTextArea".into()],
                    mac_dom_classes: vec!["ProseMirror".into()],
                    min_sibling_buttons: 1,
                    min_width: 220,
                    win_control_types: vec!["Edit".into(), "Document".into()],
                    win_automation_id_hints: vec!["composer".into(), "chat-input".into()],
                    forbid_password_or_readonly: true,
                    allow_in_composer_selection: true,
                },
                skill_roots: vec![
                    SkillRootSpec {
                        path: "~/.claude/skills".into(),
                        plugin_nested: false,
                        legacy_markdown_commands: false,
                        source_label: "Claude".into(),
                    },
                    SkillRootSpec {
                        path: "~/.claude/commands".into(),
                        plugin_nested: false,
                        legacy_markdown_commands: true,
                        source_label: "Claude 命令".into(),
                    },
                ],
                project_skill_dirs: vec![".claude/skills".into(), ".claude/commands".into()],
                use_codex_cli_registry: false,
                fallback_shared_prompt_pool: false,
            },
            HostProfile {
                id: "workbuddy".into(),
                display_name: "WorkBuddy".into(),
                enabled: true,
                builtin: true,
                mac_bundle_ids: vec![
                    "com.tencent.workbuddy.mac".into(),
                    "com.tencent.workbuddy".into(),
                ],
                win_process_names: vec!["WorkBuddy.exe".into()],
                listen_scope: ListenScope::ComposerOnly,
                syntax: InsertSyntax::SlashPrefix,
                composer: ComposerFingerprint {
                    mac_roles: vec!["AXTextArea".into()],
                    mac_dom_classes: vec![
                        "ProseMirror".into(),
                        "tiptap".into(),
                        "chat-input".into(),
                    ],
                    min_sibling_buttons: 1,
                    min_width: 220,
                    win_control_types: vec!["Edit".into(), "Document".into()],
                    win_automation_id_hints: vec!["chat-input".into(), "composer".into()],
                    forbid_password_or_readonly: true,
                    allow_in_composer_selection: true,
                },
                skill_roots: vec![
                    SkillRootSpec {
                        path: "~/.workbuddy/skills".into(),
                        plugin_nested: false,
                        legacy_markdown_commands: false,
                        source_label: "WorkBuddy".into(),
                    },
                    SkillRootSpec {
                        path: "~/.codebuddy/skills".into(),
                        plugin_nested: false,
                        legacy_markdown_commands: false,
                        source_label: "CodeBuddy".into(),
                    },
                ],
                project_skill_dirs: vec![".workbuddy/skills".into(), ".codebuddy/skills".into()],
                use_codex_cli_registry: false,
                fallback_shared_prompt_pool: false,
            },
        ];

        Self::from_profiles(builtins)
    }

    pub fn from_profiles(profiles: Vec<HostProfile>) -> Self {
        let mut by_id = HashMap::new();
        for (idx, p) in profiles.iter().enumerate() {
            by_id.insert(p.id.clone(), idx);
        }
        Self { profiles, by_id }
    }

    /// 加载用户自定义桌面宿主配置（如 DeepSeek 桌面套壳、自定义 Agent Harness）。
    /// 始终强制 `listen_scope = ComposerOnly` 与 `forbid_password_or_readonly = true`。
    pub fn load_custom_hosts(&mut self, file: &Path) {
        let Ok(raw) = fs::read_to_string(file) else {
            return;
        };
        let Ok(customs) = serde_json::from_str::<Vec<HostProfile>>(&raw) else {
            return;
        };
        for mut profile in customs {
            if profile.id.trim().is_empty() {
                continue;
            }
            profile.listen_scope = ListenScope::ComposerOnly;
            profile.composer.forbid_password_or_readonly = true;
            if let Some(&idx) = self.by_id.get(&profile.id) {
                // 允许用户开关内置宿主或微调技能路径，但不能绕过 ComposerOnly 红线
                self.profiles[idx].enabled = profile.enabled;
                if !profile.builtin {
                    self.profiles[idx] = profile;
                }
            } else {
                profile.builtin = false;
                let idx = self.profiles.len();
                self.by_id.insert(profile.id.clone(), idx);
                self.profiles.push(profile);
            }
        }
    }

    pub fn all(&self) -> &[HostProfile] {
        &self.profiles
    }

    pub fn enabled_hosts(&self) -> Vec<&HostProfile> {
        self.profiles.iter().filter(|p| p.enabled).collect()
    }

    pub fn get(&self, host_id: &str) -> Option<&HostProfile> {
        self.by_id.get(host_id).map(|&idx| &self.profiles[idx])
    }

    pub fn resolve_mac_bundle(&self, bundle_id: &str) -> Option<&HostProfile> {
        self.profiles.iter().find(|p| p.matches_mac_bundle(bundle_id))
    }

    pub fn resolve_win_process(&self, process_name: &str) -> Option<&HostProfile> {
        self.profiles
            .iter()
            .find(|p| p.matches_win_process(process_name))
    }

    pub fn set_enabled(&mut self, host_id: &str, enabled: bool) -> bool {
        if let Some(&idx) = self.by_id.get(host_id) {
            self.profiles[idx].enabled = enabled;
            return true;
        }
        false
    }
}

/// 展开 `~/` 前缀路径。
pub fn expand_tilde(path: &str, home: &Path) -> PathBuf {
    if let Some(rest) = path.strip_prefix("~/") {
        home.join(rest)
    } else if path == "~" {
        home.to_path_buf()
    } else {
        PathBuf::from(path)
    }
}
