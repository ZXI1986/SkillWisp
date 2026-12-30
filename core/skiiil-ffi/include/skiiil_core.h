#ifndef SKIIIL_CORE_H
#define SKIIIL_CORE_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SkiiilHandle SkiiilHandle;

/* 创建并初始化跨平台核心引擎（不启动任何网络或外部模型进程） */
SkiiilHandle *skiiil_engine_new(const char *home_dir,
                                const char *state_dir,
                                const char *assets_dir);

/* 释放引擎句柄 */
void skiiil_engine_free(SkiiilHandle *handle);

/* 释放所有返回 JSON 字符串的内存 */
void skiiil_string_free(char *ptr);

/* 返回全部宿主适配器配置 JSON 数组 */
char *skiiil_list_hosts(SkiiilHandle *handle);

/* 按 macOS Bundle ID 查找已启用的白名单宿主配置（未命中返回 null） */
char *skiiil_resolve_mac_bundle(SkiiilHandle *handle, const char *bundle_id);

/* 按 Windows 进程名查找已启用的白名单宿主配置（未命中返回 null） */
char *skiiil_resolve_win_process(SkiiilHandle *handle, const char *process_name);

/* 并发同步全部已启用宿主的隔离技能池，返回 { host_id: usable_count } JSON */
char *skiiil_sync_all_hosts(SkiiilHandle *handle);

/* 探测本机回环地址模型服务（Ollama / LM Studio / Foundry Local），不外联 */
char *skiiil_probe_models(SkiiilHandle *handle);

/* 执行推荐（支持草稿停顿、主输入框内划词、主动搜索），返回 RecommendResult JSON */
char *skiiil_recommend(SkiiilHandle *handle, const char *request_json);

/* 规划安全前缀写入与 ≤16 UTF-16 码元分块计划，返回 InsertionPlan JSON */
char *skiiil_plan_insertion(SkiiilHandle *handle, const char *request_json);

/* 清除指定 (host_id, window_key) 的独立窗口会话上下文 */
bool skiiil_session_clear(SkiiilHandle *handle,
                          const char *host_id,
                          const char *window_key);

/* 读取指定宿主（或 "all"）的隔离技能目录 JSON 数组 */
char *skiiil_get_host_catalog(SkiiilHandle *handle, const char *host_id);

/* 写入核验通过后提交当前窗口的独立会话状态 */
bool skiiil_commit_insertion(SkiiilHandle *handle, const char *request_json);

/* 为指定窗口会话绑定显式选中的项目目录 */
bool skiiil_bind_project(SkiiilHandle *handle,
                         const char *host_id,
                         const char *window_key,
                         const char *project_dir);

/* 热加载 preferences.json / workflows.json / recommendation.json */
bool skiiil_reload_config(SkiiilHandle *handle);

/* 为全部有技能的启用宿主增量预热本机向量缓存，返回 { host_id: ready_bool } */
char *skiiil_warm_vectors(SkiiilHandle *handle);

#ifdef __cplusplus
}
#endif

#endif /* SKIIIL_CORE_H */
