use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::io::{Read, Write};
use std::net::TcpListener;
use std::path::PathBuf;
use std::thread;

use skiiil_core::catalog::{parse_skill_front_matter, scan_host_catalog, scan_project_skills, SkillRow};
use skiiil_core::host::{HostProfile, HostRegistry, InsertSyntax, ListenScope};
use skiiil_core::insertion::{format_instruction, plan_insertion, split_utf16_chunks, OwnedInsertion, StepDescriptor};
use skiiil_core::match_engine::{
    allowed_skills, bm25_semantic_fallback, recommend, ModelWorker, NoopWorker, Preferences,
    ProjectContext, RecommendOptions, TriggerKind,
};
use skiiil_core::model_router::{
    classify_local_models, is_loopback_url, parse_rerank_numbers, pick_best_chat,
    pick_best_embedding, ModelRouter, ModelRouterConfig, ModelTier, ProviderKind, SemanticHit,
};
use skiiil_core::session::SessionKey;
use skiiil_core::{PlanInsertionRequest, RecommendRequest, SkiiilEngine};

fn assets_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .join("Center/assets")
}

fn load_rules() -> HashMap<String, Vec<String>> {
    let raw = fs::read_to_string(assets_dir().join("intents.json")).expect("intents.json");
    serde_json::from_str(&raw).expect("parse intents.json")
}

fn load_examples() -> HashMap<String, Vec<String>> {
    let raw = fs::read_to_string(assets_dir().join("examples.json")).expect("examples.json");
    serde_json::from_str(&raw).expect("parse examples.json")
}

fn make_row(id: &str, title: &str, status: &str) -> SkillRow {
    SkillRow {
        id: id.into(),
        host_id: "codex".into(),
        title: title.into(),
        cat: "测试".into(),
        desc: String::new(),
        kind: "技能".into(),
        source: "本机".into(),
        status: status.into(),
        manual: status == "手动调用",
        ambiguous: false,
        is_new: false,
        prompt_hint: String::new(),
    }
}

struct MockWorker {
    embed: Option<Vec<SemanticHit>>,
    rerank: Option<Vec<String>>,
    rerank_calls: usize,
    forbid_any_call: bool,
}

impl ModelWorker for MockWorker {
    fn embed_match(&mut self, _queries: &[String]) -> Option<Vec<SemanticHit>> {
        if self.forbid_any_call {
            panic!("worker must not be called for sensitive/light input");
        }
        self.embed.clone()
    }
    fn rerank(&mut self, _text: &str, _names: &[String]) -> Option<(Vec<String>, ModelTier)> {
        if self.forbid_any_call {
            panic!("worker must not be called for sensitive/light input");
        }
        self.rerank_calls += 1;
        self.rerank
            .clone()
            .map(|v| (v, ModelTier::L2LocalService))
    }
}

/// 1. 完整对拍 0.4.0 Tests/MatchTests.m 的全部 11 项匹配检查。
#[test]
fn parity_040_match_tests_11() {
    let rules = load_rules();
    let examples = HashMap::new();
    let mut rows = BTreeMap::new();
    for k in [
        "grill-me",
        "prototype",
        "impeccable",
        "spreadsheets:Spreadsheets",
        "pdf:pdf",
        "x:diagnosing-bugs",
        "presentations:Presentations",
        "my-skill",
    ] {
        let title = if k == "my-skill" { "合同审批" } else { k };
        let status = if k == "grill-me" { "手动调用" } else { "已注册" };
        rows.insert(k.to_string(), make_row(k, title, status));
    }

    let opts = RecommendOptions {
        mode: "light".into(),
        ..Default::default()
    };
    let mut noop = NoopWorker;
    let empty_prefs = Preferences::default();

    let question = "我想做一个关于 Codex 管理的后台，你帮我想一想";
    let res = recommend(question, &rows, &empty_prefs, &rules, &examples, &opts, &mut noop);
    assert_eq!(res.steps.len(), 3);
    assert_eq!(res.steps[0].id, "grill-me");

    let res = recommend("帮我分析 Excel 里的毛利", &rows, &empty_prefs, &rules, &examples, &opts, &mut noop);
    assert!(res.steps[0].id.starts_with("spreadsheets"));

    assert!(recommend("好的，继续", &rows, &empty_prefs, &rules, &examples, &opts, &mut noop).steps.is_empty());
    assert!(recommend("用 grill-me 梳理需求", &rows, &empty_prefs, &rules, &examples, &opts, &mut noop).steps.is_empty());
    assert!(recommend("请使用技能「prototype」协助我。做个后台", &rows, &empty_prefs, &rules, &examples, &opts, &mut noop).steps.is_empty());

    let mut mute_prefs = Preferences::default();
    mute_prefs.rules.insert("pdf:pdf".into(), "mute".into());
    assert!(recommend("帮我合并 PDF", &rows, &mute_prefs, &rules, &examples, &opts, &mut noop).steps.is_empty());

    let res = recommend("合并 PDF", &rows, &empty_prefs, &rules, &examples, &opts, &mut noop);
    assert_eq!(res.steps[0].id, "pdf:pdf");

    let res = recommend("整理成合同审批清单", &rows, &empty_prefs, &rules, &examples, &opts, &mut noop);
    assert_eq!(res.steps[0].id, "my-skill");

    let res = recommend("帮忙看一下这个 bug", &rows, &empty_prefs, &rules, &examples, &opts, &mut noop);
    assert_eq!(res.steps[0].id, "x:diagnosing-bugs");

    let res = recommend("汇报材料做成PPT", &rows, &empty_prefs, &rules, &examples, &opts, &mut noop);
    assert_eq!(res.steps[0].id, "presentations:Presentations");

    rows.insert("prototype".into(), make_row("prototype", "prototype", "已停用"));
    let res = recommend(question, &rows, &empty_prefs, &rules, &examples, &opts, &mut noop);
    assert_eq!(res.steps.len(), 2);
}

/// 2. 完整对拍 0.4.0 Tests/WorkflowTests.m 的核心 49 项工作流、否定、长文、讨论锁与复核检查。
#[test]
fn parity_040_workflow_tests() {
    let rules = load_rules();
    let examples = HashMap::new();
    let mut pool = BTreeMap::new();
    for name in [
        "grill-me",
        "grill-with-docs",
        "spreadsheets",
        "presentations",
        "imagegen",
        "domain-modeling",
        "prototype",
        "impeccable",
        "code-review",
        "tdd",
        "diagnosing-bugs",
        "dashboard-design",
        "studio-finance-dashboard",
        "studio-product-review",
        "plan",
    ] {
        pool.insert(name.to_string(), make_row(name, name, "已注册"));
    }

    let prefs = Preferences::default();
    let verify = |text: &str, opts: &RecommendOptions, worker: &mut dyn ModelWorker, expected: &str, p: &BTreeMap<String, SkillRow>| {
        let plan = recommend(text, p, &prefs, &rules, &examples, opts, worker);
        let ids: Vec<&str> = plan.steps.iter().map(|s| s.id.as_str()).collect();
        assert_eq!(ids.join(","), expected, "failed for input: {}", &text.chars().take(40).collect::<String>());
    };

    let def = RecommendOptions::default();
    let mut noop = NoopWorker;

    verify("我要做一个图标", &def, &mut noop, "imagegen", &pool);
    verify("我想做一个应用图标", &def, &mut noop, "imagegen", &pool);
    verify("我刚才只是在测试悬浮推荐，先别画图标，先讨论需求", &def, &mut noop, "grill-me", &pool);
    verify("我已经用过表格了，不要做 PPT，先讨论需求", &def, &mut noop, "grill-me", &pool);
    verify("先读 Excel，汇总分析后再给老板做一份汇报", &def, &mut noop, "spreadsheets,presentations", &pool);
    verify("先做 PPT，再处理 Excel", &def, &mut noop, "presentations,spreadsheets", &pool);
    verify("先讨论需求，先别写代码，之后出原型，最后界面设计", &def, &mut noop, "grill-me,prototype,impeccable", &pool);

    let flow_opts = RecommendOptions {
        flows: vec![[
            "财务驾驶舱改版".into(),
            "grill-me studio-finance-dashboard studio-product-review plan".into(),
        ]],
        ..Default::default()
    };
    verify(
        "我要做一套财务驾驶舱改版",
        &flow_opts,
        &mut noop,
        "grill-me,studio-finance-dashboard,studio-product-review,plan",
        &pool,
    );
    verify("先不做图标，改成做一份汇报", &def, &mut noop, "presentations", &pool);
    verify("讨论需求并记录需求沉淀", &def, &mut noop, "grill-with-docs", &pool);
    verify("合同已签", &def, &mut noop, "", &pool);
    verify("不要推荐，帮我做PPT", &def, &mut noop, "", &pool);
    verify("先用 $imagegen 设计一个图标", &def, &mut noop, "", &pool);
    verify("请使用技能「imagegen」协助我。做图标", &def, &mut noop, "", &pool);
    verify("建议流程「imagegen → presentations」。做图标再做 PPT", &def, &mut noop, "", &pool);
    verify("排查闪退问题，给我完整工作流", &def, &mut noop, "diagnosing-bugs,tdd,code-review", &pool);
    verify("先把产品需求理清，再出原型，再做界面设计", &def, &mut noop, "grill-me,prototype,impeccable", &pool);

    let long_text = format!("{}。先把表格汇总分析，再做一份PPT", "这是一些背景。".repeat(1400));
    verify(&long_text, &def, &mut noop, "spreadsheets,presentations", &pool);

    let prior_opts = RecommendOptions {
        prior: vec!["spreadsheets".into(), "presentations".into()],
        ..Default::default()
    };
    verify("继续", &prior_opts, &mut noop, "spreadsheets,presentations", &pool);
    verify("下一步", &prior_opts, &mut noop, "presentations", &pool);
    verify("这步完成了", &prior_opts, &mut noop, "presentations", &pool);
    verify("下一步", &def, &mut noop, "", &pool);
    verify("换个任务，我要做一个图标", &prior_opts, &mut noop, "imagegen", &pool);

    let hold_opts = RecommendOptions {
        prior: vec!["grill-me".into(), "prototype".into()],
        hold: true,
        ..Default::default()
    };
    verify("继续", &hold_opts, &mut noop, "grill-me,prototype", &pool);
    verify("下一步", &hold_opts, &mut noop, "grill-me,prototype", &pool);
    verify("需求已确认，下一步", &hold_opts, &mut noop, "prototype", &pool);

    let fin_opts = RecommendOptions {
        project: ProjectContext {
            tags: vec!["finance".into()],
            discuss: false,
        },
        ..Default::default()
    };
    verify("这个项目的看板", &fin_opts, &mut noop, "studio-finance-dashboard", &pool);
    verify("这个项目的看板", &def, &mut noop, "dashboard-design", &pool);

    let mut embed_worker = MockWorker {
        embed: Some(vec![SemanticHit {
            name: "imagegen".into(),
            score: 0.9,
            margin: 0.3,
        }]),
        rerank: None,
        rerank_calls: 0,
        forbid_any_call: false,
    };
    verify("给软件换个小标志", &def, &mut embed_worker, "imagegen", &pool);

    let deep_opts = RecommendOptions {
        mode: "deep".into(),
        ..Default::default()
    };
    let mut deep_worker = MockWorker {
        embed: None,
        rerank: Some(vec!["missing".into(), "presentations".into(), "presentations".into()]),
        rerank_calls: 0,
        forbid_any_call: false,
    };
    verify("看看这批材料应该用什么", &deep_opts, &mut deep_worker, "presentations", &pool);

    let mut never = MockWorker {
        embed: None,
        rerank: None,
        rerank_calls: 0,
        forbid_any_call: true,
    };
    verify("我的验证码是示例，请给我做PPT", &def, &mut never, "", &pool);
    verify("先不用做", &def, &mut never, "", &pool);
    verify("API_KEY=example，先梳理需求", &def, &mut never, "", &pool);
    verify("$grill-me 想做一个系统", &def, &mut never, "", &pool);

    for name in ["ui-ux-pro-max", "make-interfaces-feel-better", "skill-creator"] {
        pool.insert(name.to_string(), make_row(name, name, "已注册"));
    }
    let light = RecommendOptions {
        mode: "light".into(),
        ..Default::default()
    };
    verify("我觉得现在的命令中心和 skill 智能提示的ui 还不够优秀，不够优雅", &light, &mut noop, "impeccable,ui-ux-pro-max", &pool);
    verify("这个软件的外观看着真老气", &light, &mut noop, "impeccable,ui-ux-pro-max", &pool);
    verify("这套界面的层级看着太挤，视觉上总有点别扭", &light, &mut noop, "impeccable,ui-ux-pro-max", &pool);
    verify("不要做 PPT，先讨论需求", &light, &mut noop, "grill-me", &pool);
    verify("给软件弄个小标志", &light, &mut noop, "imagegen", &pool);
    verify("把这批数字按月加总，再整理几页给老板讲", &light, &mut noop, "spreadsheets,presentations", &pool);
    verify("比如要做 PPT，现在帮我画图标", &light, &mut noop, "imagegen", &pool);
    verify("PPT 已经做完了，这次要做图标", &light, &mut noop, "imagegen", &pool);

    let mut middle = String::new();
    for n in 0..220 {
        if n == 103 {
            middle.push_str("请帮我设计一个图标。");
        } else {
            middle.push_str(&format!("这里是第{}条参考信息。", n));
        }
    }
    verify(&middle, &light, &mut noop, "imagegen", &pool);

    let mut gated_worker = MockWorker {
        embed: None,
        rerank: Some(vec!["imagegen".into(), "unknown".into()]),
        rerank_calls: 0,
        forbid_any_call: false,
    };
    let smart_no = RecommendOptions {
        mode: "smart".into(),
        allow_rerank: false,
        ..Default::default()
    };
    verify("有件事情让我有点不太对劲", &smart_no, &mut gated_worker, "", &pool);
    assert_eq!(gated_worker.rerank_calls, 0);

    let smart_yes = RecommendOptions {
        mode: "smart".into(),
        allow_rerank: true,
        ..Default::default()
    };
    verify("有件事情让我有点不太对劲", &smart_yes, &mut gated_worker, "imagegen", &pool);
    assert_eq!(gated_worker.rerank_calls, 1);

    // 歧义同名测试
    pool.insert("other:imagegen".into(), make_row("other:imagegen", "imagegen", "已注册"));
    verify("我要做一个图标", &light, &mut noop, "", &pool);
    let allowed = allowed_skills(&pool, &prefs);
    assert!(allowed.iter().any(|r| r.id == "other:imagegen" && r.ambiguous));
}

/// 3. 完整对拍 0.4.0 Tests/InsertionTests.m 的 14 项检查 + 多宿主语法 + Unicode 分块检查。
#[test]
fn parity_040_insertion_and_multihost_chunking() {
    let a = StepDescriptor { id: "source:grill-me".into(), title: "需求访谈".into(), ambiguous: false, prompt_hint: "用提问厘清需求".into() };
    let b = StepDescriptor { id: "prototype".into(), title: "原型验证".into(), ambiguous: false, prompt_hint: "做可交互原型".into() };
    let c = StepDescriptor { id: "impeccable".into(), title: "界面设计".into(), ambiguous: false, prompt_hint: "优化视觉层次".into() };
    let text = "我的草稿\n保留这一行 🦊\n";

    let first = plan_insertion(text, None, &[a.clone()], false, None, true, &InsertSyntax::DollarPrefix).unwrap();
    assert_eq!(first.echo, format!("$grill-me {}", text));

    let owned1 = OwnedInsertion {
        prefix: first.prefix.clone(),
        echo: first.echo.clone(),
        steps: first.steps.clone(),
        hold: first.hold,
    };
    let next = plan_insertion(&first.echo, None, &[b.clone(), c.clone(), c.clone()], false, Some(&owned1), true, &InsertSyntax::DollarPrefix).unwrap();
    assert!(next.prefix.starts_with("$grill-me $prototype $impeccable "));
    assert!(next.echo.ends_with(text));
    assert_eq!(next.replace, "$grill-me ");

    let owned2 = OwnedInsertion {
        prefix: next.prefix.clone(),
        echo: next.echo.clone(),
        steps: next.steps.clone(),
        hold: next.hold,
    };
    let removed = plan_insertion(&next.echo, None, &[b.clone()], false, Some(&owned2), true, &InsertSyntax::DollarPrefix).unwrap();
    assert!(removed.prefix.starts_with("$grill-me $impeccable "));

    let undo_all = plan_insertion(&first.echo, None, &[a.clone()], false, Some(&owned1), true, &InsertSyntax::DollarPrefix).unwrap();
    assert_eq!(undo_all.echo, text);

    assert!(plan_insertion("$grill-me 手写", None, &[a.clone()], false, None, true, &InsertSyntax::DollarPrefix).unwrap().unchanged);
    assert!(plan_insertion("$grill-me 已修改", None, &[a.clone()], false, Some(&owned1), true, &InsertSyntax::DollarPrefix).unwrap().unchanged);
    assert_eq!(plan_insertion("\n", Some("选中原文"), &[b.clone()], false, None, true, &InsertSyntax::DollarPrefix).unwrap().echo, "$prototype 选中原文\n");
    assert_eq!(plan_insertion("已有", Some("选中原文"), &[b.clone()], false, None, true, &InsertSyntax::DollarPrefix).unwrap().echo, "$prototype 已有");
    assert!(plan_insertion(text, None, &[a.clone(), b.clone()], true, None, false, &InsertSyntax::DollarPrefix).unwrap().prefix.contains("等我确认"));
    assert!(plan_insertion("", Some("我的密码"), &[a.clone()], false, None, false, &InsertSyntax::DollarPrefix).is_none());
    assert!(plan_insertion("", None, &[StepDescriptor { id: "bad\nname".into(), title: "".into(), ambiguous: false, prompt_hint: "".into() }], false, None, false, &InsertSyntax::DollarPrefix).is_none());

    let dup = StepDescriptor { id: "another:prototype".into(), title: "原型".into(), ambiguous: true, prompt_hint: "".into() };
    assert_eq!(plan_insertion("$prototype x", None, &[dup], false, None, false, &InsertSyntax::DollarPrefix).unwrap().prefix, "$another:prototype ");

    // 多宿主语法：Claude/WorkBuddy `/skill`、Antigravity 自然语言、自定义模板
    assert_eq!(format_instruction(&[a.clone()], false, &InsertSyntax::SlashPrefix), "/grill-me ");
    assert!(format_instruction(&[a.clone(), b.clone()], false, &InsertSyntax::AntigravityPrompt).contains("「grill-me」 → 「prototype」"));
    assert!(format_instruction(&[a.clone()], false, &InsertSyntax::TemplatePrompt).contains("需求访谈（用提问厘清需求）"));

    // 安全分块测试：超长多选前缀 + Emoji，每块 ≤ 16 UTF-16 码元且拼接严格还原
    let sample = "请按顺序使用技能 「grill-me」 → 「prototype」 → 「impeccable」 🦊 只讨论需求，不改代码。 ";
    let chunks = split_utf16_chunks(sample, 16);
    assert!(chunks.len() > 2);
    for ch in &chunks {
        assert!(ch.encode_utf16().count() <= 16);
    }
    assert_eq!(chunks.concat(), sample);
}

/// 4. 多智能体并行混合监听 + 严格技能池隔离 + 输入框内划词推荐测试。
#[test]
fn multihost_concurrent_listening_isolation_and_in_composer_selection() {
    let tmp = tempfile::tempdir().unwrap();
    let home = tmp.path().join("home");
    let state = tmp.path().join("state");
    fs::create_dir_all(&home).unwrap();
    fs::create_dir_all(&state).unwrap();

    // 1) 为共享目录 ~/.agents/skills 创建共享技能 `shared-review`
    let shared_dir = home.join(".agents/skills/shared-review");
    fs::create_dir_all(&shared_dir).unwrap();
    fs::write(
        shared_dir.join("SKILL.md"),
        "---\r\nname: shared-review\r\ndescription: \"代码审查与风险检查\"\r\n---\r\nbody",
    )
    .unwrap();

    // 2) 为 Antigravity 创建软链指向 ~/.agents/skills/shared-review + 专属技能 `impeccable`、`grill-me`
    let agy_skills = home.join(".gemini/config/skills");
    fs::create_dir_all(agy_skills.join("impeccable")).unwrap();
    fs::write(
        agy_skills.join("impeccable/SKILL.md"),
        "---\nname: impeccable\ndescription: 界面设计与布局优化\n---\n",
    )
    .unwrap();
    fs::create_dir_all(agy_skills.join("grill-me")).unwrap();
    fs::write(
        agy_skills.join("grill-me/SKILL.md"),
        "---\nname: grill-me\ndescription: 需求访谈与讨论梳理\n---\n",
    )
    .unwrap();
    #[cfg(unix)]
    std::os::unix::fs::symlink(&shared_dir, agy_skills.join("shared-review")).unwrap();

    // 3) 为 WorkBuddy 创建专属技能 `wb-invoice`（绝不能串味到 Antigravity 或 Claude）
    let wb_dir = home.join(".workbuddy/skills/wb-invoice");
    fs::create_dir_all(&wb_dir).unwrap();
    fs::write(
        wb_dir.join("SKILL.md"),
        "---\nname: wb-invoice\ndescription: 发票核对与报销清单整理\n---\n",
    )
    .unwrap();

    // 4) 为 Claude 创建旧式 commands + 新式 skills
    let claude_cmd = home.join(".claude/commands");
    fs::create_dir_all(&claude_cmd).unwrap();
    fs::write(
        claude_cmd.join("presentations.md"),
        "---\nname: presentations\ndescription: 把研究结果整理成演示文稿汇报给老板\n---\n",
    )
    .unwrap();

    // 5) 写入自定义桌面宿主（如 DeepSeek 桌面套壳），验证 ComposerOnly 强约束与共享模板回退
    let custom_hosts = serde_json::json!([{
        "id": "custom:deepseek-desktop",
        "display_name": "DeepSeek Desktop",
        "enabled": true,
        "builtin": false,
        "mac_bundle_ids": ["com.example.deepseek"],
        "win_process_names": ["DeepSeek.exe"],
        "listen_scope": "composer_only",
        "syntax": "template_prompt",
        "composer": {
            "mac_roles": ["AXTextArea"],
            "mac_dom_classes": ["chat-input"],
            "min_sibling_buttons": 1,
            "min_width": 200,
            "win_control_types": ["Edit"],
            "win_automation_id_hints": ["chat-input"],
            "forbid_password_or_readonly": false,
            "allow_in_composer_selection": true
        },
        "skill_roots": [],
        "project_skill_dirs": [],
        "fallback_shared_prompt_pool": true
    }]);
    fs::write(state.join("hosts.json"), custom_hosts.to_string()).unwrap();

    let mut engine = SkiiilEngine::new(home.clone(), state, assets_dir());
    // 关闭 codex CLI 查询以避免依赖外部进程（其余宿主直接扫描目录）
    engine.hosts.set_enabled("codex", false);

    // 验证自定义宿主被强制锁死 forbid_password_or_readonly = true & ComposerOnly
    let ds = engine.hosts.resolve_win_process("DeepSeek.exe").unwrap();
    assert_eq!(ds.listen_scope, ListenScope::ComposerOnly);
    assert!(ds.composer.forbid_password_or_readonly);
    assert!(engine.hosts.resolve_mac_bundle("com.google.antigravity").is_some());
    assert!(engine.hosts.resolve_mac_bundle("com.tencent.workbuddy.mac").is_some());
    assert!(engine.hosts.resolve_mac_bundle("com.apple.Notes").is_none());

    let counts = engine.sync_all_hosts();
    assert!(counts["antigravity"] >= 2);
    assert_eq!(counts["workbuddy"], 1);
    assert_eq!(counts["claude"], 1);
    assert_eq!(counts["custom:deepseek-desktop"], 1);

    // 验证严格技能池隔离：WorkBuddy 命中发票，Antigravity 绝不出现 wb-invoice
    let wb_res = engine.recommend_for(&RecommendRequest {
        host_id: "workbuddy".into(),
        window_key: "wb-win-1".into(),
        draft: "帮我整理这批发票与报销单".into(),
        trigger: TriggerKind::DraftPause,
        selection_text: None,
        byok_api_key: None,
    });
    assert_eq!(wb_res.steps.len(), 1);
    assert_eq!(wb_res.steps[0].id, "wb-invoice");

    let agy_invoice = engine.recommend_for(&RecommendRequest {
        host_id: "antigravity".into(),
        window_key: "agy-win-1".into(),
        draft: "帮我整理这批发票与报销单".into(),
        trigger: TriggerKind::DraftPause,
        selection_text: None,
        byok_api_key: None,
    });
    assert!(!agy_invoice.steps.iter().any(|s| s.id == "wb-invoice"));

    // 并行多边混合监听会话保活：
    // 1) 在 Antigravity 窗口 1 提交步骤并打开讨论锁
    let agy_plan = engine
        .plan_insertion_for(&PlanInsertionRequest {
            host_id: "antigravity".into(),
            window_key: "agy-win-1".into(),
            draft: "这个页面不够优雅".into(),
            quote: None,
            steps: vec![StepDescriptor {
                id: "impeccable".into(),
                title: "界面设计".into(),
                ambiguous: false,
                prompt_hint: "".into(),
            }],
            hold: true,
            toggle: true,
        })
        .unwrap();
    assert_eq!(agy_plan.prefix, "/impeccable 只讨论需求，不改代码。实施前先给计划，等我确认。 ");
    engine.commit_insertion(
        SessionKey::new("antigravity", "agy-win-1"),
        &agy_plan,
        vec!["impeccable".into(), "shared-review".into()],
    );

    // 2) 同时切到 Claude 窗口 1 与 WorkBuddy 窗口 1 工作
    let claude_res = engine.recommend_for(&RecommendRequest {
        host_id: "claude".into(),
        window_key: "claude-win-1".into(),
        draft: "把这些材料做成演示文稿给老板汇报".into(),
        trigger: TriggerKind::DraftPause,
        selection_text: None,
        byok_api_key: None,
    });
    assert_eq!(claude_res.steps[0].id, "presentations");
    let claude_plan = engine
        .plan_insertion_for(&PlanInsertionRequest {
            host_id: "claude".into(),
            window_key: "claude-win-1".into(),
            draft: "做汇报".into(),
            quote: None,
            steps: vec![StepDescriptor {
                id: "presentations".into(),
                title: "演示文稿".into(),
                ambiguous: false,
                prompt_hint: "".into(),
            }],
            hold: false,
            toggle: true,
        })
        .unwrap();
    assert_eq!(claude_plan.prefix, "/presentations ");

    // 3) 切回 Antigravity 窗口 1 说「需求已确认，下一步」，上下文完好无损地推进到 shared-review！
    let agy_resume = engine.recommend_for(&RecommendRequest {
        host_id: "antigravity".into(),
        window_key: "agy-win-1".into(),
        draft: "需求已确认，下一步".into(),
        trigger: TriggerKind::DraftPause,
        selection_text: None,
        byok_api_key: None,
    });
    assert!(agy_resume.resume);
    assert!(!agy_resume.hold);
    assert_eq!(agy_resume.steps[0].id, "shared-review");
    assert!(engine.sessions.active_count() >= 3);

    // 4) 主输入框内划词推荐测试：
    // 4a. 普通划词：长背景中划词选中界面吐槽句 → 精准命中 impeccable
    let sel_plain = engine.recommend_for(&RecommendRequest {
        host_id: "antigravity".into(),
        window_key: "agy-win-2".into(),
        draft: "这是一段很长的无关背景信息。另外这个界面太丑不够优雅。".into(),
        trigger: TriggerKind::ComposerSelection,
        selection_text: Some("这个界面太丑不够优雅".into()),
        byok_api_key: None,
    });
    assert!(sel_plain.used_selection);
    assert!(!sel_plain.hold);
    assert_eq!(sel_plain.steps[0].id, "impeccable");

    // 4b. 整段草稿里带「先讨论，不改代码」，仅划词选中界面吐槽句 → 继承讨论护栏并前置 grill-me
    let sel_res = engine.recommend_for(&RecommendRequest {
        host_id: "antigravity".into(),
        window_key: "agy-win-2".into(),
        draft: "先讨论，不改代码。背景很长。另外这个界面太丑不够优雅。".into(),
        trigger: TriggerKind::ComposerSelection,
        selection_text: Some("这个界面太丑不够优雅".into()),
        byok_api_key: None,
    });
    assert!(sel_res.used_selection);
    assert!(sel_res.hold);
    assert_eq!(sel_res.steps[0].id, "grill-me");

    // 4c. 当划词或整段草稿含敏感密码时必须强阻断
    let sel_blocked = engine.recommend_for(&RecommendRequest {
        host_id: "antigravity".into(),
        window_key: "agy-win-2".into(),
        draft: "password=123456 这个界面太丑不够优雅".into(),
        trigger: TriggerKind::ComposerSelection,
        selection_text: Some("这个界面太丑不够优雅".into()),
        byok_api_key: None,
    });
    assert!(sel_blocked.steps.is_empty());

    // 5) 项目技能隔离与 CRLF 解析验证
    let proj = tmp.path().join("my-proj");
    fs::create_dir_all(proj.join(".agents/skills/local-only")).unwrap();
    fs::write(
        proj.join(".agents/skills/local-only/SKILL.md"),
        "---\r\nname: local-only\r\ndescription: \"项目内部专用检查\"\r\n---\r\n",
    )
    .unwrap();
    let parsed = parse_skill_front_matter("---\r\nname: local-only\r\ndescription: \"引号测试\"\r\n---\r\n");
    assert_eq!(parsed.description, "引号测试");
    let agy_profile = engine.hosts.get("antigravity").unwrap();
    let proj_skills = scan_project_skills(&proj, agy_profile);
    assert_eq!(proj_skills.len(), 1);
    assert_eq!(proj_skills["local-only"].status, "待确认");
}

fn read_http_request(stream: &mut std::net::TcpStream) -> String {
    let _ = stream.set_read_timeout(Some(std::time::Duration::from_millis(200)));
    let mut data = Vec::new();
    let mut buf = [0u8; 4096];
    let mut header_end: Option<usize> = None;
    let mut content_len: usize = 0;
    while let Ok(n) = stream.read(&mut buf) {
        if n == 0 {
            break;
        }
        data.extend_from_slice(&buf[..n]);
        if header_end.is_none() {
            if let Some(pos) = data.windows(4).position(|w| w == b"\r\n\r\n") {
                header_end = Some(pos + 4);
                let head = String::from_utf8_lossy(&data[..pos]).to_lowercase();
                for line in head.lines() {
                    if let Some(val) = line.strip_prefix("content-length:") {
                        content_len = val.trim().parse().unwrap_or(0);
                    }
                }
            }
        }
        if let Some(end) = header_end {
            if data.len() >= end + content_len {
                break;
            }
        }
    }
    String::from_utf8_lossy(&data).into_owned()
}

/// 5. Windows 无本地模型（L0 BM25）vs 有本地模型（Mock Ollama & Mock LM Studio）三级路由测试。
#[test]
fn windows_no_model_and_local_model_discovery_routing() {
    // A. 验证回环地址白名单与模型自动分类（复用本机已有任意模型名）
    assert!(is_loopback_url("http://127.0.0.1:11434"));
    assert!(is_loopback_url("http://localhost:1234/v1"));
    assert!(!is_loopback_url("https://api.deepseek.com/v1"));
    assert!(!is_loopback_url("http://192.168.1.5:11434"));

    let (embeds, chats) = classify_local_models(&[
        "bge-m3:latest".into(),
        "deepseek-r1:8b".into(),
        "nomic-embed-text".into(),
    ]);
    assert_eq!(pick_best_embedding(&embeds, "").as_deref(), Some("bge-m3:latest"));
    assert_eq!(pick_best_chat(&chats, "").as_deref(), Some("deepseek-r1:8b"));
    assert_eq!(
        parse_rerank_numbers("选 2, 1, 99, 2", &["a".into(), "b".into(), "c".into()]),
        vec!["b".to_string(), "a".to_string()]
    );

    // B. 纯无模型 Windows 场景：探测空端口列表 → 自动降级 L0BuiltinRulesBm25
    let tmp = tempfile::tempdir().unwrap();
    let router = ModelRouter::new(ModelRouterConfig::default(), tmp.path().to_path_buf());
    let report = router.probe_local_providers(Some(&[]));
    assert_eq!(report.active_tier, ModelTier::L0BuiltinRulesBm25);
    assert!(!report.byok_active);

    // L0 BM25 零依赖语义兜底（无任何本地大模型，直接匹配长句）
    let examples = load_examples();
    let pool = vec![
        make_row("spreadsheets", "表格处理", "已注册"),
        make_row("imagegen", "图像生成", "已注册"),
        make_row("presentations", "演示文稿", "已注册"),
    ];
    let hit = bm25_semantic_fallback("算出各个门店赚了多少钱并分析一下这几张表", &pool, &examples);
    assert_eq!(hit.as_deref(), Some("spreadsheets"));
    // 闲聊句子被 `_none` 拦截不误报
    assert!(bm25_semantic_fallback("今天天气怎么样谢谢你", &pool, &examples).is_none());

    // C. Mock 本机 Ollama 服务（使用非固定模型 bge-m3 与 deepseek-r1:8b）
    let ollama_listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let ollama_addr = ollama_listener.local_addr().unwrap();
    let handle = thread::spawn(move || {
        for _ in 0..4 {
            let Ok((mut stream, _)) = ollama_listener.accept() else {
                break;
            };
            let req = read_http_request(&mut stream);
            let body = if req.starts_with("GET /api/tags") {
                r#"{"models":[{"name":"bge-m3:latest"},{"name":"deepseek-r1:8b"}]}"#
            } else if req.starts_with("POST /api/embed") {
                // 返回固定维度向量（根据是否含 "图片" 给不同方向）
                let count = req.matches("\",\"").count() + 1;
                let mut vecs = Vec::new();
                for _ in 0..count {
                    vecs.push("[1.0, 0.0]");
                }
                let resp_body = format!(r#"{{"embeddings":[{}]}}"#, vecs.join(","));
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                    resp_body.len(),
                    resp_body
                );
                let _ = stream.write_all(resp.as_bytes());
                continue;
            } else if req.starts_with("POST /api/generate") {
                r#"{"response":"2, 1"}"#
            } else {
                "{}"
            };
            let resp = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                body.len(),
                body
            );
            let _ = stream.write_all(resp.as_bytes());
        }
    });

    let ollama_url = format!("http://{}", ollama_addr);
    let report = router.probe_local_providers(Some(&[(
        "Mock Ollama",
        ProviderKind::Ollama,
        &ollama_url,
    )]));
    assert_eq!(report.active_tier, ModelTier::L2LocalService);
    assert_eq!(
        report.providers[0].selected_embedding.as_deref(),
        Some("bge-m3:latest")
    );
    assert_eq!(
        report.providers[0].selected_chat.as_deref(),
        Some("deepseek-r1:8b")
    );

    // 验证本地复核与敏感词拦截
    assert!(router
        .rerank(&report.providers, None, "API_KEY=secret123456", &["imagegen".into()])
        .is_none());
    let (picked, tier) = router
        .rerank(
            &report.providers,
            None,
            "有件事不太对劲帮我看看",
            &["grill-me".into(), "imagegen".into()],
        )
        .unwrap();
    assert_eq!(tier, ModelTier::L2LocalService);
    assert_eq!(picked, vec!["imagegen".to_string(), "grill-me".to_string()]);

    // 验证 LM Studio / OpenAI 兼容本地服务探测与复核
    let lms_listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let lms_addr = lms_listener.local_addr().unwrap();
    let lms_handle = thread::spawn(move || {
        for _ in 0..2 {
            let Ok((mut stream, _)) = lms_listener.accept() else {
                break;
            };
            let req = read_http_request(&mut stream);
            let body = if req.starts_with("GET /v1/models") {
                r#"{"data":[{"id":"qwen2.5-7b-instruct"}]}"#
            } else {
                r#"{"choices":[{"message":{"content":"1"}}]}"#
            };
            let resp = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                body.len(),
                body
            );
            let _ = stream.write_all(resp.as_bytes());
        }
    });
    let lms_url = format!("http://{}", lms_addr);
    let lms_report = router.probe_local_providers(Some(&[(
        "Mock LM Studio",
        ProviderKind::OpenAICompatLocal,
        &lms_url,
    )]));
    assert_eq!(lms_report.active_tier, ModelTier::L2LocalService);
    let (lms_picked, _) = router
        .rerank(&lms_report.providers, None, "帮我看看材料", &["presentations".into()])
        .unwrap();
    assert_eq!(lms_picked, vec!["presentations".to_string()]);

    drop(ollama_url);
    let _ = lms_handle.join();
    // 关闭未消费的 mock ollama 连接（不影响测试结果）
    let _ = std::net::TcpStream::connect(ollama_addr);
    let _ = std::net::TcpStream::connect(ollama_addr);
    let _ = handle.join();

    // 确认 scan_host_catalog 对不存在目录不会 panic
    let reg = HostRegistry::with_builtins();
    let claude: &HostProfile = reg.get("claude").unwrap();
    let empty_cat = scan_host_catalog(claude, tmp.path(), &HashMap::new(), None);
    assert!(empty_cat.rows.is_empty());
}

/// 6. 回归测试：Antigravity 生态下 brainstorming 讨论护栏命中 & impeccable / ui-ux-pro-max 标题不撞名。
#[test]
fn antigravity_brainstorming_discuss_and_distinct_ui_titles() {
    let tmp = tempfile::tempdir().unwrap();
    let home = tmp.path().join("home");
    let state = tmp.path().join("state");
    fs::create_dir_all(home.join(".gemini/config/plugins/superpowers/skills/brainstorming")).unwrap();
    fs::create_dir_all(home.join(".gemini/config/skills/impeccable")).unwrap();
    fs::create_dir_all(home.join(".gemini/config/skills/ui-ux-pro-max")).unwrap();
    fs::create_dir_all(&state).unwrap();

    fs::write(
        home.join(".gemini/config/plugins/superpowers/skills/brainstorming/SKILL.md"),
        "---\nname: brainstorming\ndescription: You MUST use this before any creative work\n---\n",
    ).unwrap();
    fs::write(
        home.join(".gemini/config/skills/impeccable/SKILL.md"),
        "---\nname: impeccable\ndescription: Frontend interface design review\n---\n",
    ).unwrap();
    fs::write(
        home.join(".gemini/config/skills/ui-ux-pro-max/SKILL.md"),
        "---\nname: ui-ux-pro-max\ndescription: UI/UX design intelligence\n---\n",
    ).unwrap();

    let mut engine = SkiiilEngine::new(home, state, assets_dir());
    engine.hosts.set_enabled("codex", false);
    engine.sync_all_hosts();

    let rows = engine.get_host_rows("antigravity");
    let imp_title = &rows.iter().find(|r| r.id == "impeccable").unwrap().title;
    let ux_title = &rows.iter().find(|r| r.id == "ui-ux-pro-max").unwrap().title;
    assert_ne!(imp_title, ux_title);

    let discuss = engine.recommend_for(&RecommendRequest {
        host_id: "antigravity".into(),
        window_key: "agy-discuss".into(),
        draft: "先别改代码，先讨论一下需求和架构".into(),
        trigger: TriggerKind::DraftPause,
        selection_text: None,
        byok_api_key: None,
    });
    assert!(discuss.hold);
    assert_eq!(discuss.steps.len(), 1);
    assert_eq!(discuss.steps[0].id, "superpowers:brainstorming");

    // 回归：口语「我觉得ui 有问题」直接命中 impeccable + ui-ux-pro-max
    let ui_issue = engine.recommend_for(&RecommendRequest {
        host_id: "antigravity".into(),
        window_key: "agy-ui".into(),
        draft: "我觉得ui 有问题".into(),
        trigger: TriggerKind::DraftPause,
        selection_text: None,
        byok_api_key: None,
    });
    assert!(ui_issue.visual);
    assert_eq!(ui_issue.steps.len(), 2);
    assert_eq!(ui_issue.steps[0].id, "impeccable");
    assert_eq!(ui_issue.steps[1].id, "ui-ux-pro-max");
}
