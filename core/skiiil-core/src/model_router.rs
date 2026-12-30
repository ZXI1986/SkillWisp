use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::path::PathBuf;
use std::time::Duration;

use crate::catalog::SkillRow;
use crate::match_engine::{is_sensitive, short_name};

/// 本地优先三级推理层级。
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ModelTier {
    /// L0: Rust 内置规则 + 中文分词 + BM25/同义词（零依赖、永远可用）
    L0BuiltinRulesBm25,
    /// L1: 离线轻量本地 CPU 向量包（或 macOS NaturalLanguage）
    L1LightweightOfflineVector,
    /// L2: 本机回环地址本地大模型服务（Ollama / LM Studio / Foundry Local / Local OpenAI）
    L2LocalService,
    /// L3: 用户显式授权开启的 BYOK OpenAI 兼容云端 API（默认严格关闭）
    L3ByokCloud,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ProviderKind {
    Ollama,
    OpenAICompatLocal,
    ByokCloud,
}

/// 自动探测到的本机模型端点信息。
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DiscoveredProvider {
    pub kind: ProviderKind,
    pub name: String,
    pub base_url: String,
    pub embedding_models: Vec<String>,
    pub chat_models: Vec<String>,
    pub selected_embedding: Option<String>,
    pub selected_chat: Option<String>,
}

/// 可选 BYOK 云端兼容接口配置（API Key 绝不序列化到此结构中，仅运行时由系统凭据库传入）。
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct ByokConfig {
    /// 默认严格关闭。
    pub enabled: bool,
    /// 必须经用户二次隐私弹窗确认。
    pub user_confirmed: bool,
    /// 如 DeepSeek: `https://api.deepseek.com/v1`
    pub base_url: String,
    /// 如 `deepseek-chat`
    pub model: String,
    /// 可选嵌入模型名（如空则仅做疑难复核）。
    #[serde(default)]
    pub embedding_model: String,
}

impl ByokConfig {
    pub fn deepseek_preset() -> Self {
        Self {
            enabled: false,
            user_confirmed: false,
            base_url: "https://api.deepseek.com/v1".into(),
            model: "deepseek-chat".into(),
            embedding_model: String::new(),
        }
    }
}

/// L1 离线轻量 CPU 向量包配置（面向无 Ollama 的 Windows 机器）。
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct OfflinePackConfig {
    pub enabled: bool,
    pub model_name: String,
    pub sha256: String,
    pub installed_path: Option<PathBuf>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ModelRouterConfig {
    /// `light` | `smart` | `deep`
    pub mode: String,
    /// `ask` | `allow` | `deny`
    pub local_rerank: String,
    /// 自定义回环服务候选地址（仅允许 127.0.0.1 / localhost）
    #[serde(default)]
    pub custom_local_endpoints: Vec<String>,
    /// 手动指定优先使用的本地嵌入模型名（为空则自动从已安装列表中挑选）
    #[serde(default)]
    pub preferred_embedding_model: String,
    /// 手动指定优先使用的本地对话模型名（为空则自动从已安装列表中挑选）
    #[serde(default)]
    pub preferred_chat_model: String,
    #[serde(default)]
    pub offline_pack: OfflinePackConfig,
    #[serde(default)]
    pub byok: ByokConfig,
}

impl Default for ModelRouterConfig {
    fn default() -> Self {
        Self {
            mode: "smart".into(),
            local_rerank: "ask".into(),
            custom_local_endpoints: Vec::new(),
            preferred_embedding_model: String::new(),
            preferred_chat_model: String::new(),
            offline_pack: OfflinePackConfig::default(),
            byok: ByokConfig::deepseek_preset(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ModelProbeReport {
    pub active_tier: ModelTier,
    pub providers: Vec<DiscoveredProvider>,
    pub offline_pack_ready: bool,
    pub byok_active: bool,
    pub summary: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SemanticHit {
    pub name: String,
    pub score: f32,
    pub margin: f32,
}

/// 校验地址是否严格属于本机回环地址，防止未授权外联。
pub fn is_loopback_url(url: &str) -> bool {
    let lower = url.trim().to_ascii_lowercase();
    lower.starts_with("http://127.0.0.1:")
        || lower.starts_with("http://127.0.0.1/")
        || lower == "http://127.0.0.1"
        || lower.starts_with("http://localhost:")
        || lower.starts_with("http://localhost/")
        || lower == "http://localhost"
        || lower.starts_with("http://[::1]:")
}

/// 启发式识别一个模型名是 Embedding 模型还是对话模型，优先复用用户本机已有模型。
pub fn classify_local_models(models: &[String]) -> (Vec<String>, Vec<String>) {
    let mut embeds = Vec::new();
    let mut chats = Vec::new();
    for m in models {
        let lower = m.to_ascii_lowercase();
        if lower.contains("embed")
            || lower.contains("bge-")
            || lower.contains("bge:")
            || lower.contains("e5-")
            || lower.contains("gte-")
            || lower.contains("minilm")
        {
            embeds.push(m.clone());
        } else {
            chats.push(m.clone());
        }
    }
    (embeds, chats)
}

pub fn pick_best_embedding(models: &[String], preferred: &str) -> Option<String> {
    if !preferred.is_empty() {
        if let Some(m) = models.iter().find(|x| x.eq_ignore_ascii_case(preferred)) {
            return Some(m.clone());
        }
    }
    let priority = [
        "qwen3-embedding",
        "bge-m3",
        "nomic-embed",
        "mxbai-embed",
        "snowflake-arctic-embed",
        "bge-",
        "embed",
    ];
    for kw in priority {
        if let Some(m) = models.iter().find(|x| x.to_ascii_lowercase().contains(kw)) {
            return Some(m.clone());
        }
    }
    models.first().cloned()
}

pub fn pick_best_chat(models: &[String], preferred: &str) -> Option<String> {
    if !preferred.is_empty() {
        if let Some(m) = models.iter().find(|x| x.eq_ignore_ascii_case(preferred)) {
            return Some(m.clone());
        }
    }
    let priority = [
        "qwen2.5",
        "qwen3",
        "deepseek",
        "llama3",
        "gemma",
        "mistral",
        "phi",
    ];
    for kw in priority {
        if let Some(m) = models.iter().find(|x| x.to_ascii_lowercase().contains(kw)) {
            return Some(m.clone());
        }
    }
    models.first().cloned()
}

/// 解析模型返回的候选编号并严格过滤到白名单技能名（防幻觉/提示词注入）。
pub fn parse_rerank_numbers(raw: &str, candidate_names: &[String]) -> Vec<String> {
    let mut out = Vec::new();
    let mut buf = String::new();
    for ch in raw.chars().chain(std::iter::once(' ')) {
        if ch.is_ascii_digit() {
            buf.push(ch);
        } else if !buf.is_empty() {
            if let Ok(n) = buf.parse::<usize>() {
                if n >= 1 && n <= candidate_names.len() {
                    let name = &candidate_names[n - 1];
                    if !out.contains(name) {
                        out.push(name.clone());
                        if out.len() >= 4 {
                            break;
                        }
                    }
                }
            }
            buf.clear();
        }
    }
    out
}

pub fn cosine_similarity(a: &[f32], b: &[f32]) -> f32 {
    if a.len() != b.len() || a.is_empty() {
        return -1.0;
    }
    a.iter().zip(b.iter()).map(|(x, y)| x * y).sum()
}

pub fn l2_normalize(vec: &mut [f32]) {
    let norm: f32 = vec.iter().map(|v| v * v).sum::<f32>().sqrt();
    if norm > 0.0 {
        for v in vec.iter_mut() {
            *v /= norm;
        }
    }
}

/// 向量增量缓存文件结构（只缓存公开例句与技能元数据，绝不缓存用户草稿）。
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
struct VectorCache {
    key: String,
    keys: Vec<String>,
    rows: Vec<(String, Vec<f32>)>,
}

/// 本地优先三级模型路由器。
pub struct ModelRouter {
    pub config: ModelRouterConfig,
    pub cache_dir: PathBuf,
    agent: ureq::Agent,
}

impl ModelRouter {
    pub fn new(config: ModelRouterConfig, cache_dir: PathBuf) -> Self {
        let agent = ureq::AgentBuilder::new()
            .timeout_connect(Duration::from_millis(250))
            .timeout_read(Duration::from_secs(4))
            .timeout_write(Duration::from_secs(2))
            .build();
        Self {
            config,
            cache_dir,
            agent,
        }
    }

    /// 探测本机回环地址上已运行的模型服务（Ollama / LM Studio / llama.cpp / 自定义本地端口）。
    /// 不主动启动任何外部进程、不下载权重、不访问外网。
    pub fn probe_local_providers(&self, custom_probe_urls: Option<&[(&str, ProviderKind, &str)]>) -> ModelProbeReport {
        let mut providers = Vec::new();
        let default_targets: Vec<(String, ProviderKind, String)> = match custom_probe_urls {
            Some(list) => list
                .iter()
                .map(|(n, k, u)| ((*n).to_string(), k.clone(), (*u).to_string()))
                .collect(),
            None => {
                let mut v = vec![
                    ("Ollama".into(), ProviderKind::Ollama, "http://127.0.0.1:11434".into()),
                    ("LM Studio".into(), ProviderKind::OpenAICompatLocal, "http://127.0.0.1:1234".into()),
                    ("Local OpenAI (8080)".into(), ProviderKind::OpenAICompatLocal, "http://127.0.0.1:8080".into()),
                    ("Foundry Local".into(), ProviderKind::OpenAICompatLocal, "http://127.0.0.1:5272".into()),
                ];
                for ep in &self.config.custom_local_endpoints {
                    if is_loopback_url(ep) {
                        v.push(("自定义本地端点".into(), ProviderKind::OpenAICompatLocal, ep.trim_end_matches('/').into()));
                    }
                }
                v
            }
        };

        for (name, kind, base_url) in default_targets {
            if !is_loopback_url(&base_url) {
                continue;
            }
            let models = match kind {
                ProviderKind::Ollama => self.fetch_ollama_models(&base_url),
                ProviderKind::OpenAICompatLocal => self.fetch_openai_models(&base_url, None),
                ProviderKind::ByokCloud => Vec::new(),
            };
            if models.is_empty() {
                continue;
            }
            let (embeds, chats) = classify_local_models(&models);
            let selected_embedding =
                pick_best_embedding(&embeds, &self.config.preferred_embedding_model);
            let selected_chat = pick_best_chat(&chats, &self.config.preferred_chat_model);
            providers.push(DiscoveredProvider {
                kind,
                name,
                base_url,
                embedding_models: embeds,
                chat_models: chats,
                selected_embedding,
                selected_chat,
            });
        }

        let offline_pack_ready = self.config.offline_pack.enabled
            && self
                .config
                .offline_pack
                .installed_path
                .as_ref()
                .map(|p| p.is_file())
                .unwrap_or(false);
        let byok_active = self.config.byok.enabled
            && self.config.byok.user_confirmed
            && !self.config.byok.base_url.trim().is_empty()
            && !self.config.byok.model.trim().is_empty();

        let active_tier = if self.config.mode == "light" {
            ModelTier::L0BuiltinRulesBm25
        } else if !providers.is_empty() {
            ModelTier::L2LocalService
        } else if offline_pack_ready {
            ModelTier::L1LightweightOfflineVector
        } else if byok_active {
            ModelTier::L3ByokCloud
        } else {
            ModelTier::L0BuiltinRulesBm25
        };

        let summary = match active_tier {
            ModelTier::L2LocalService => {
                let p = &providers[0];
                format!(
                    "已接通本机 {}（向量：{}，复核：{}）",
                    p.name,
                    p.selected_embedding.as_deref().unwrap_or("无"),
                    p.selected_chat.as_deref().unwrap_or("无")
                )
            }
            ModelTier::L1LightweightOfflineVector => {
                format!("离线轻量 CPU 语义包就绪（{}）", self.config.offline_pack.model_name)
            }
            ModelTier::L3ByokCloud => {
                format!("已启用用户自定义兼容接口（{}）", self.config.byok.model)
            }
            ModelTier::L0BuiltinRulesBm25 => {
                "纯本地零依赖引擎（规则 + BM25，无需本地大模型）".into()
            }
        };

        ModelProbeReport {
            active_tier,
            providers,
            offline_pack_ready,
            byok_active,
            summary,
        }
    }

    fn fetch_ollama_models(&self, base_url: &str) -> Vec<String> {
        let url = format!("{}/api/tags", base_url.trim_end_matches('/'));
        let Ok(resp) = self.agent.get(&url).call() else {
            return Vec::new();
        };
        let Ok(json) = resp.into_json::<Value>() else {
            return Vec::new();
        };
        json.get("models")
            .and_then(|m| m.as_array())
            .map(|arr| {
                arr.iter()
                    .filter_map(|x| x.get("name").and_then(|n| n.as_str()).map(String::from))
                    .collect()
            })
            .unwrap_or_default()
    }

    fn fetch_openai_models(&self, base_url: &str, api_key: Option<&str>) -> Vec<String> {
        let base = base_url.trim_end_matches('/');
        let url = if base.ends_with("/v1") {
            format!("{}/models", base)
        } else {
            format!("{}/v1/models", base)
        };
        let mut req = self.agent.get(&url);
        if let Some(k) = api_key {
            req = req.set("Authorization", &format!("Bearer {}", k));
        }
        let Ok(resp) = req.call() else {
            return Vec::new();
        };
        let Ok(json) = resp.into_json::<Value>() else {
            return Vec::new();
        };
        json.get("data")
            .and_then(|d| d.as_array())
            .map(|arr| {
                arr.iter()
                    .filter_map(|x| x.get("id").and_then(|n| n.as_str()).map(String::from))
                    .collect()
            })
            .unwrap_or_default()
    }

    /// 调用已探测的本地 Embedding 服务对一批文本编码并归一化。
    pub fn embed_texts(&self, provider: &DiscoveredProvider, texts: &[String]) -> Option<Vec<Vec<f32>>> {
        let model = provider.selected_embedding.as_ref()?;
        if texts.is_empty() || texts.iter().any(|t| is_sensitive(t)) {
            return None;
        }
        match provider.kind {
            ProviderKind::Ollama => {
                let url = format!("{}/api/embed", provider.base_url.trim_end_matches('/'));
                let payload = serde_json::json!({
                    "model": model,
                    "input": texts,
                    "keep_alive": "15m",
                    "options": { "temperature": 0 }
                });
                let resp = self.agent.post(&url).send_json(payload).ok()?;
                let json: Value = resp.into_json().ok()?;
                let arr = json.get("embeddings")?.as_array()?;
                let mut out = Vec::with_capacity(arr.len());
                for item in arr {
                    let mut vec: Vec<f32> = item
                        .as_array()?
                        .iter()
                        .filter_map(|v| v.as_f64().map(|f| f as f32))
                        .collect();
                    l2_normalize(&mut vec);
                    out.push(vec);
                }
                Some(out)
            }
            ProviderKind::OpenAICompatLocal => {
                let base = provider.base_url.trim_end_matches('/');
                let url = if base.ends_with("/v1") {
                    format!("{}/embeddings", base)
                } else {
                    format!("{}/v1/embeddings", base)
                };
                let payload = serde_json::json!({ "model": model, "input": texts });
                let resp = self.agent.post(&url).send_json(payload).ok()?;
                let json: Value = resp.into_json().ok()?;
                let data = json.get("data")?.as_array()?;
                let mut out = Vec::with_capacity(data.len());
                for item in data {
                    let mut vec: Vec<f32> = item
                        .get("embedding")?
                        .as_array()?
                        .iter()
                        .filter_map(|v| v.as_f64().map(|f| f as f32))
                        .collect();
                    l2_normalize(&mut vec);
                    out.push(vec);
                }
                Some(out)
            }
            ProviderKind::ByokCloud => None,
        }
    }

    /// 增量构建或读取本地向量缓存，并对查询分句执行余弦最近邻检索。
    pub fn semantic_match_local(
        &self,
        provider: &DiscoveredProvider,
        host_id: &str,
        rows: &BTreeMap<String, SkillRow>,
        examples: &HashMap<String, Vec<String>>,
        queries: &[String],
        warm: bool,
    ) -> Option<Vec<SemanticHit>> {
        let model = provider.selected_embedding.as_ref()?;
        let mut pairs: Vec<(String, String)> = Vec::new();
        if let Some(none_samples) = examples.get("_none") {
            for s in none_samples {
                pairs.push(("_none".into(), s.clone()));
            }
        }
        let mut by_short: HashMap<String, Vec<&SkillRow>> = HashMap::new();
        for r in rows.values() {
            if r.kind == "技能" && matches!(r.status.as_str(), "已注册" | "手动调用") {
                by_short
                    .entry(short_name(&r.id).to_lowercase())
                    .or_default()
                    .push(r);
            }
        }
        let mut short_keys: Vec<String> = by_short.keys().cloned().collect();
        short_keys.sort();
        for sn in short_keys {
            let group = &by_short[&sn];
            if group.len() != 1 {
                continue;
            }
            let r = group[0];
            let mut phrases = examples.get(&sn).cloned().unwrap_or_default();
            for val in [&r.title, &r.desc] {
                if !val.is_empty() && val != &sn && !phrases.contains(val) {
                    phrases.push(val.chars().take(320).collect());
                }
            }
            for p in phrases {
                pairs.push((sn.clone(), p));
            }
        }
        if pairs.is_empty() {
            return None;
        }

        let digest = format!("{}@{}", model, provider.base_url);
        let keys: Vec<String> = pairs
            .iter()
            .map(|(k, s)| {
                let mut h = Sha256::new();
                h.update(digest.as_bytes());
                h.update(b"|");
                h.update(k.as_bytes());
                h.update(b"|");
                h.update(s.as_bytes());
                format!("{:x}", h.finalize())
            })
            .collect();
        let mut full_h = Sha256::new();
        for k in &keys {
            full_h.update(k.as_bytes());
        }
        let full_key = format!("{:x}", full_h.finalize());

        let cache_file = self
            .cache_dir
            .join(format!("skiiil-vectors-{}-v5.json", host_id));
        let mut previous: HashMap<String, (String, Vec<f32>)> = HashMap::new();
        let mut cached_rows: Option<Vec<(String, Vec<f32>)>> = None;

        if let Ok(raw) = fs::read_to_string(&cache_file) {
            if let Ok(c) = serde_json::from_str::<VectorCache>(&raw) {
                if c.key == full_key {
                    cached_rows = Some(c.rows);
                } else {
                    for (k, v) in c.keys.into_iter().zip(c.rows.into_iter()) {
                        previous.insert(k, v);
                    }
                }
            }
        }

        let indexed = if let Some(ready) = cached_rows {
            ready
        } else if !warm {
            keys.iter()
                .filter_map(|k| previous.get(k).cloned())
                .collect()
        } else {
            let missing: Vec<(String, &(String, String))> = keys
                .iter()
                .zip(pairs.iter())
                .filter(|(k, _)| !previous.contains_key(*k))
                .map(|(k, p)| (k.clone(), p))
                .collect();
            for chunk in missing.chunks(24) {
                let texts: Vec<String> = chunk.iter().map(|(_, p)| p.1.clone()).collect();
                let vecs = self.embed_texts(provider, &texts)?;
                for ((k, p), v) in chunk.iter().zip(vecs.into_iter()) {
                    previous.insert(k.clone(), (p.0.clone(), v));
                }
            }
            let assembled: Vec<(String, Vec<f32>)> = keys
                .iter()
                .filter_map(|k| previous.get(k).cloned())
                .collect();
            let _ = fs::create_dir_all(&self.cache_dir);
            let cache_obj = VectorCache {
                key: full_key,
                keys,
                rows: assembled.clone(),
            };
            if let Ok(text) = serde_json::to_string(&cache_obj) {
                let tmp = cache_file.with_extension("json.tmp");
                if fs::write(&tmp, text).is_ok() {
                    let _ = fs::rename(&tmp, &cache_file);
                }
            }
            assembled
        };

        if indexed.is_empty() || queries.is_empty() {
            return None;
        }
        let q_vecs = self.embed_texts(provider, queries)?;
        let mut hits = Vec::with_capacity(q_vecs.len());
        for qv in q_vecs {
            let mut scores: HashMap<&str, f32> = HashMap::new();
            for (label, rv) in &indexed {
                let sim = cosine_similarity(&qv, rv);
                let e = scores.entry(label.as_str()).or_insert(-1.0);
                if sim > *e {
                    *e = sim;
                }
            }
            let mut ranked: Vec<(&str, f32)> = scores.into_iter().collect();
            ranked.sort_by(|a, b| b.1.partial_cmp(&a.1).unwrap_or(std::cmp::Ordering::Equal));
            if let Some(&(best_k, best_s)) = ranked.first() {
                let runner = ranked.get(1).map(|x| x.1).unwrap_or(0.0);
                hits.push(SemanticHit {
                    name: best_k.to_string(),
                    score: (best_s * 10_000.0).round() / 10_000.0,
                    margin: ((best_s - runner) * 10_000.0).round() / 10_000.0,
                });
            }
        }
        Some(hits)
    }

    /// 疑难任务复核：优先本机对话模型（L2）；仅当无本地模型且用户显式授权 BYOK 时才走 L3。
    /// 始终仅请求返回候选技能编号，且先经 `is_sensitive` 拦截。
    pub fn rerank(
        &self,
        providers: &[DiscoveredProvider],
        byok_api_key: Option<&str>,
        text: &str,
        candidate_names: &[String],
    ) -> Option<(Vec<String>, ModelTier)> {
        if candidate_names.is_empty() || text.trim().is_empty() || is_sensitive(text) {
            return None;
        }
        let numbered: Vec<String> = candidate_names
            .iter()
            .enumerate()
            .map(|(i, n)| format!("{}. {}", i + 1, n))
            .collect();
        let prompt = format!(
            "你是桌面技能路由器。下面是候选技能编号列表：\n{}\n\n用户草稿：{}\n\n请只回复最相关的 0 到 3 个编号（按执行顺序，用逗号分隔），不要解释，不要回复编号以外的文字。",
            numbered.join("\n"),
            text.chars().take(1200).collect::<String>()
        );

        // 优先 L2：本机回环模型
        for p in providers {
            let Some(model) = p.selected_chat.as_ref() else {
                continue;
            };
            let reply = match p.kind {
                ProviderKind::Ollama => {
                    let url = format!("{}/api/generate", p.base_url.trim_end_matches('/'));
                    let payload = serde_json::json!({
                        "model": model,
                        "prompt": prompt,
                        "stream": false,
                        "options": { "temperature": 0, "num_predict": 24 }
                    });
                    self.agent
                        .post(&url)
                        .send_json(payload)
                        .ok()
                        .and_then(|r| r.into_json::<Value>().ok())
                        .and_then(|v| v.get("response").and_then(|s| s.as_str()).map(String::from))
                }
                ProviderKind::OpenAICompatLocal => {
                    self.call_openai_chat(&p.base_url, model, None, &prompt)
                }
                ProviderKind::ByokCloud => None,
            };
            if let Some(raw) = reply {
                let picked = parse_rerank_numbers(&raw, candidate_names);
                return Some((picked, ModelTier::L2LocalService));
            }
        }

        // L3：仅当显式开启 + 二次确认 + 运行时提供 Key
        if self.config.byok.enabled && self.config.byok.user_confirmed {
            if let Some(key) = byok_api_key.filter(|k| !k.trim().is_empty()) {
                if let Some(raw) = self.call_openai_chat(
                    &self.config.byok.base_url,
                    &self.config.byok.model,
                    Some(key),
                    &prompt,
                ) {
                    let picked = parse_rerank_numbers(&raw, candidate_names);
                    return Some((picked, ModelTier::L3ByokCloud));
                }
            }
        }

        None
    }

    fn call_openai_chat(
        &self,
        base_url: &str,
        model: &str,
        api_key: Option<&str>,
        prompt: &str,
    ) -> Option<String> {
        let base = base_url.trim_end_matches('/');
        let url = if base.ends_with("/v1") {
            format!("{}/chat/completions", base)
        } else {
            format!("{}/v1/chat/completions", base)
        };
        let payload = serde_json::json!({
            "model": model,
            "temperature": 0,
            "max_tokens": 24,
            "messages": [
                { "role": "user", "content": prompt }
            ]
        });
        let mut req = self.agent.post(&url);
        if let Some(k) = api_key {
            req = req.set("Authorization", &format!("Bearer {}", k));
        }
        let resp = req.send_json(payload).ok()?;
        let json: Value = resp.into_json().ok()?;
        json.pointer("/choices/0/message/content")
            .and_then(|v| v.as_str())
            .map(String::from)
    }
}
