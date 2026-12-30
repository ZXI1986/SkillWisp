use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::PathBuf;
use std::time::{SystemTime, UNIX_EPOCH};

use crate::catalog::SkillRow;
use crate::insertion::OwnedInsertion;
use crate::match_engine::ProjectContext;

/// 多智能体并发监听会话键：按 (宿主 ID, 窗口/输入框指纹) 严格隔离。
/// 用户同时打开 Codex、Antigravity、WorkBuddy、Claude Desktop 时，
/// 每个窗口会话独立保活、互不清空、切窗即时热路由。
#[derive(Debug, Clone, Hash, PartialEq, Eq, Serialize, Deserialize)]
pub struct SessionKey {
    pub host_id: String,
    pub window_key: String,
}

impl SessionKey {
    pub fn new(host_id: impl Into<String>, window_key: impl Into<String>) -> Self {
        Self {
            host_id: host_id.into(),
            window_key: window_key.into(),
        }
    }
}

/// 单个智能体对话框窗口的独立上下文状态（仅存于内存，最长闲置 30 分钟）。
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct SessionContext {
    /// 上次采纳/待续接的步骤技能 ID 列表。
    pub prior_steps: Vec<String>,
    /// 讨论模式护栏（需要用户明确“需求已确认，下一步”才能推进）。
    pub hold: bool,
    /// 本助手在当前输入框中写入并验证过的受控前缀，用于去重与二次点击移除。
    pub owned: Option<OwnedInsertion>,
    /// 用户为当前对话框显式绑定的项目目录。
    pub project_dir: Option<PathBuf>,
    /// 项目上下文标签（最多 64 KiB 指定文本提取，不保存正文）。
    pub project_hints: ProjectContext,
    /// 项目独有技能（仅驻留内存，标为待确认，不混入全局缓存）。
    pub project_skills: HashMap<String, SkillRow>,
    /// 最近活跃时间戳（Unix 秒）。
    pub last_active_secs: u64,
}

/// 并发多宿主会话管理器。
#[derive(Debug, Clone)]
pub struct SessionManager {
    sessions: HashMap<SessionKey, SessionContext>,
    ttl_secs: u64,
}

impl Default for SessionManager {
    fn default() -> Self {
        Self::new(1800)
    }
}

impl SessionManager {
    pub fn new(ttl_secs: u64) -> Self {
        Self {
            sessions: HashMap::new(),
            ttl_secs,
        }
    }

    fn now_secs() -> u64 {
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(0)
    }

    /// 清理超过闲置期限的过期会话，保留所有仍活跃的多宿主会话。
    pub fn prune_expired(&mut self, now_secs: u64) {
        let ttl = self.ttl_secs;
        self.sessions
            .retain(|_, ctx| now_secs.saturating_sub(ctx.last_active_secs) <= ttl);
    }

    pub fn get(&self, key: &SessionKey) -> Option<&SessionContext> {
        let now = Self::now_secs();
        self.sessions
            .get(key)
            .filter(|ctx| now.saturating_sub(ctx.last_active_secs) <= self.ttl_secs)
    }

    pub fn get_or_create(&mut self, key: SessionKey) -> &mut SessionContext {
        let now = Self::now_secs();
        self.prune_expired(now);
        let entry = self.sessions.entry(key).or_default();
        entry.last_active_secs = now;
        entry
    }

    pub fn touch(&mut self, key: &SessionKey, now_secs: u64) {
        if let Some(ctx) = self.sessions.get_mut(key) {
            ctx.last_active_secs = now_secs;
        }
    }

    pub fn clear_session(&mut self, key: &SessionKey) -> bool {
        self.sessions.remove(key).is_some()
    }

    pub fn clear_host(&mut self, host_id: &str) -> usize {
        let before = self.sessions.len();
        self.sessions.retain(|k, _| k.host_id != host_id);
        before - self.sessions.len()
    }

    pub fn active_count(&self) -> usize {
        self.sessions.len()
    }

    pub fn active_hosts(&self) -> Vec<String> {
        let mut hosts: Vec<String> = self
            .sessions
            .keys()
            .map(|k| k.host_id.clone())
            .collect();
        hosts.sort();
        hosts.dedup();
        hosts
    }
}
