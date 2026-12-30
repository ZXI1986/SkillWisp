pub mod catalog;
pub mod host;
pub mod insertion;
pub mod match_engine;
pub mod model_router;
pub mod session;

use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};

use crate::catalog::{scan_project_skills, MultiHostCatalog};
use crate::host::{HostProfile, HostRegistry, InsertSyntax};
use crate::insertion::{plan_insertion, InsertionPlan, StepDescriptor};
use crate::match_engine::{
    extract_project_hints, recommend, ModelWorker, NoopWorker, Preferences, RecommendOptions,
    RecommendResult, TriggerKind,
};
use crate::model_router::{
    DiscoveredProvider, ModelProbeReport, ModelRouter, ModelRouterConfig, ModelTier, SemanticHit,
};
use crate::session::{SessionKey, SessionManager};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct RecommendRequest {
    pub host_id: String,
    pub window_key: String,
    pub draft: String,
    #[serde(default)]
    pub trigger: TriggerKind,
    #[serde(default)]
    pub selection_text: Option<String>,
    /// 运行时从系统凭据库传入的可选 BYOK API Key（绝不持久化到磁盘）。
    #[serde(default)]
    pub byok_api_key: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PlanInsertionRequest {
    pub host_id: String,
    pub window_key: String,
    pub draft: String,
    #[serde(default)]
    pub quote: Option<String>,
    pub steps: Vec<StepDescriptor>,
    #[serde(default)]
    pub hold: bool,
    #[serde(default = "default_true")]
    pub toggle: bool,
}

fn default_true() -> bool {
    true
}

/// 跨平台核心引擎门面：
/// - 并发持有所有启用宿主的隔离技能池 (`MultiHostCatalog`)；
/// - 并发保活多个智能体窗口的独立会话 (`SessionManager`)；
/// - 内置 L0 规则+BM25 与 L1/L2/L3 本地优先三级模型路由器。
pub struct SkiiilEngine {
    pub home_dir: PathBuf,
    pub state_dir: PathBuf,
    pub assets_dir: PathBuf,
    pub hosts: HostRegistry,
    pub catalogs: MultiHostCatalog,
    pub sessions: SessionManager,
    pub rules: HashMap<String, Vec<String>>,
    pub examples: HashMap<String, Vec<String>>,
    pub labels: HashMap<String, [String; 2]>,
    pub prefs: Preferences,
    pub flows: Vec<[String; 2]>,
    pub router: ModelRouter,
    pub last_probe: Option<ModelProbeReport>,
}

struct LiveRouterWorker<'a> {
    router: &'a ModelRouter,
    providers: &'a [DiscoveredProvider],
    host_id: &'a str,
    rows: &'a std::collections::BTreeMap<String, catalog::SkillRow>,
    examples: &'a HashMap<String, Vec<String>>,
    byok_api_key: Option<&'a str>,
}

impl<'a> ModelWorker for LiveRouterWorker<'a> {
    fn embed_match(&mut self, queries: &[String]) -> Option<Vec<SemanticHit>> {
        let provider = self
            .providers
            .iter()
            .find(|p| p.selected_embedding.is_some())?;
        self.router
            .semantic_match_local(provider, self.host_id, self.rows, self.examples, queries, false)
    }

    fn rerank(
        &mut self,
        text: &str,
        candidate_names: &[String],
    ) -> Option<(Vec<String>, ModelTier)> {
        self.router
            .rerank(self.providers, self.byok_api_key, text, candidate_names)
    }
}

impl SkiiilEngine {
    pub fn new(home_dir: PathBuf, state_dir: PathBuf, assets_dir: PathBuf) -> Self {
        let mut hosts = HostRegistry::with_builtins();
        hosts.load_custom_hosts(&state_dir.join("hosts.json"));

        let rules = read_json(&assets_dir.join("intents.json")).unwrap_or_default();
        let examples = read_json(&assets_dir.join("examples.json")).unwrap_or_default();
        let labels = read_json(&assets_dir.join("labels.json")).unwrap_or_default();
        let prefs = read_json(&state_dir.join("preferences.json")).unwrap_or_default();
        let flows = read_json(&state_dir.join("workflows.json")).unwrap_or_default();
        let router_cfg = load_or_migrate_router_config(&state_dir);

        Self {
            home_dir,
            router: ModelRouter::new(router_cfg, state_dir.clone()),
            state_dir,
            assets_dir,
            hosts,
            catalogs: MultiHostCatalog::default(),
            sessions: SessionManager::default(),
            rules,
            examples,
            labels,
            prefs,
            flows,
            last_probe: None,
        }
    }

    /// 并发同步全部已启用宿主的技能池（彼此隔离、同时在线）。
    pub fn sync_all_hosts(&mut self) -> HashMap<String, usize> {
        self.catalogs
            .sync_all(&self.hosts, &self.home_dir, &self.labels)
    }

    pub fn sync_host(&mut self, host_id: &str) -> Option<usize> {
        let profile = self.hosts.get(host_id)?.clone();
        let cat = self
            .catalogs
            .sync_host(&profile, &self.home_dir, &self.labels);
        Some(cat.usable_count())
    }

    pub fn probe_models(&mut self) -> ModelProbeReport {
        let report = self.router.probe_local_providers(None);
        self.last_probe = Some(report.clone());
        report
    }

    /// 对所有已同步且存在技能的启用宿主，使用本机已有 Embedding 服务增量预热向量缓存。
    pub fn warm_local_vectors(&mut self) -> HashMap<String, bool> {
        let mut status = HashMap::new();
        if self.router.config.mode == "light" {
            return status;
        }
        let report = match &self.last_probe {
            Some(r) => r.clone(),
            None => self.probe_models(),
        };
        let Some(provider) = report
            .providers
            .iter()
            .find(|p| p.selected_embedding.is_some())
        else {
            return status;
        };
        for profile in self.hosts.enabled_hosts() {
            let Some(cat) = self.catalogs.get(&profile.id) else {
                continue;
            };
            if cat.usable_count() == 0 {
                continue;
            }
            let ok = self
                .router
                .semantic_match_local(
                    provider,
                    &profile.id,
                    &cat.rows,
                    &self.examples,
                    &[],
                    true,
                )
                .is_some();
            // 当 queries 为空时 semantic_match_local 写完缓存会返回 None，检查缓存文件存在即可确认就绪
            let cache_ready = ok
                || self
                    .state_dir
                    .join(format!("skiiil-vectors-{}-v5.json", profile.id))
                    .is_file();
            status.insert(profile.id.clone(), cache_ready);
        }
        status
    }

    pub fn bind_project(&mut self, key: SessionKey, project_dir: PathBuf) -> bool {
        let Some(profile) = self.hosts.get(&key.host_id).cloned() else {
            return false;
        };
        let hints = extract_project_hints(&project_dir);
        let skills = scan_project_skills(&project_dir, &profile);
        let session = self.sessions.get_or_create(key);
        session.project_dir = Some(project_dir);
        session.project_hints = hints;
        session.project_skills = skills;
        true
    }

    pub fn recommend_for(&mut self, req: &RecommendRequest) -> RecommendResult {
        if self.hosts.get(&req.host_id).filter(|h| h.enabled).is_none() {
            return RecommendResult::default();
        }
        let Some(catalog) = self.catalogs.get(&req.host_id) else {
            return RecommendResult::default();
        };

        let skey = SessionKey::new(&req.host_id, &req.window_key);
        let session = self.sessions.get_or_create(skey).clone();
        let opts = RecommendOptions {
            mode: self.router.config.mode.clone(),
            sensitivity: "balanced".into(),
            trigger: req.trigger,
            selection_text: req.selection_text.clone(),
            allow_rerank: self.router.config.local_rerank == "allow"
                || (self.router.config.byok.enabled && self.router.config.byok.user_confirmed),
            project: session.project_hints,
            prior: session.prior_steps,
            hold: session.hold,
            flows: self.flows.clone(),
        };

        let providers: Vec<DiscoveredProvider> = self
            .last_probe
            .as_ref()
            .map(|p| p.providers.clone())
            .unwrap_or_default();

        if self.router.config.mode == "light" {
            let mut noop = NoopWorker;
            recommend(
                &req.draft,
                &catalog.rows,
                &self.prefs,
                &self.rules,
                &self.examples,
                &opts,
                &mut noop,
            )
        } else {
            let mut worker = LiveRouterWorker {
                router: &self.router,
                providers: &providers,
                host_id: &req.host_id,
                rows: &catalog.rows,
                examples: &self.examples,
                byok_api_key: req.byok_api_key.as_deref(),
            };
            recommend(
                &req.draft,
                &catalog.rows,
                &self.prefs,
                &self.rules,
                &self.examples,
                &opts,
                &mut worker,
            )
        }
    }

    pub fn plan_insertion_for(&mut self, req: &PlanInsertionRequest) -> Option<InsertionPlan> {
        let profile: &HostProfile = self.hosts.get(&req.host_id)?;
        let syntax: InsertSyntax = profile.syntax.clone();
        let skey = SessionKey::new(&req.host_id, &req.window_key);
        let owned = self
            .sessions
            .get(&skey)
            .and_then(|s| s.owned.clone());
        plan_insertion(
            &req.draft,
            req.quote.as_deref(),
            &req.steps,
            req.hold,
            owned.as_ref(),
            req.toggle,
            &syntax,
        )
    }

    pub fn reload_state(&mut self) {
        self.prefs = read_json(&self.state_dir.join("preferences.json")).unwrap_or_default();
        self.flows = read_json(&self.state_dir.join("workflows.json")).unwrap_or_default();
        self.router.config = load_or_migrate_router_config(&self.state_dir);
    }

    pub fn get_host_rows(&self, host_id: &str) -> Vec<catalog::SkillRow> {
        let mut out = Vec::new();
        if host_id.is_empty() || host_id == "all" {
            for profile in self.hosts.enabled_hosts() {
                if let Some(cat) = self.catalogs.get(&profile.id) {
                    out.extend(cat.rows.values().cloned());
                }
            }
        } else if let Some(cat) = self.catalogs.get(host_id) {
            out.extend(cat.rows.values().cloned());
        }
        out
    }

    /// 写入核验通过后提交该窗口的独立会话状态（不影响其他并行智能体窗口）。
    pub fn commit_insertion(
        &mut self,
        key: SessionKey,
        plan: &InsertionPlan,
        pending_steps: Vec<String>,
    ) {
        let session = self.sessions.get_or_create(key);
        session.owned = Some(insertion::OwnedInsertion {
            prefix: plan.prefix.clone(),
            echo: plan.echo.clone(),
            steps: plan.steps.clone(),
            hold: plan.hold,
        });
        session.prior_steps = if !plan.added.is_empty() {
            pending_steps
        } else {
            plan.steps.iter().map(|s| s.id.clone()).collect()
        };
        session.hold = plan.hold;
    }
}

fn read_json<T: serde::de::DeserializeOwned>(path: &Path) -> Option<T> {
    let raw = fs::read_to_string(path).ok()?;
    serde_json::from_str(&raw).ok()
}

/// 无损兼容读取 0.4.0 的 `recommendation.json` 键名（`mode`、`local7B`）。
fn load_or_migrate_router_config(state_dir: &Path) -> ModelRouterConfig {
    let mut cfg = ModelRouterConfig::default();
    let path = state_dir.join("recommendation.json");
    let Ok(raw) = fs::read_to_string(&path) else {
        return cfg;
    };
    let Ok(val) = serde_json::from_str::<serde_json::Value>(&raw) else {
        return cfg;
    };
    if let Some(m) = val.get("mode").and_then(|v| v.as_str()) {
        if matches!(m, "light" | "smart" | "deep") {
            cfg.mode = m.to_string();
        }
    }
    if let Some(l7) = val
        .get("local_rerank")
        .or_else(|| val.get("local7B"))
        .and_then(|v| v.as_str())
    {
        if matches!(l7, "ask" | "allow" | "deny") {
            cfg.local_rerank = l7.to_string();
        }
    }
    if let Ok(byok) = serde_json::from_value(val.get("byok").cloned().unwrap_or_default()) {
        cfg.byok = byok;
    }
    cfg
}
