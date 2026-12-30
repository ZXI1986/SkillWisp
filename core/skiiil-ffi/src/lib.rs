use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::path::PathBuf;
use std::sync::Mutex;

use skiiil_core::insertion::InsertionPlan;
use skiiil_core::session::SessionKey;
use skiiil_core::{PlanInsertionRequest, RecommendRequest, SkiiilEngine};

#[derive(serde::Deserialize)]
struct CommitInsertionRequest {
    host_id: String,
    window_key: String,
    plan: InsertionPlan,
    #[serde(default)]
    pending_steps: Vec<String>,
}

pub struct SkiiilHandle {
    engine: Mutex<SkiiilEngine>,
}

fn cstr_to_str<'a>(ptr: *const c_char) -> Option<&'a str> {
    if ptr.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(ptr) }.to_str().ok()
}

fn into_c_json<T: serde::Serialize>(val: &T) -> *mut c_char {
    let text = serde_json::to_string(val).unwrap_or_else(|_| "{}".to_string());
    CString::new(text)
        .unwrap_or_else(|_| CString::new("{}").unwrap())
        .into_raw()
}

#[no_mangle]
pub extern "C" fn skiiil_engine_new(
    home_dir: *const c_char,
    state_dir: *const c_char,
    assets_dir: *const c_char,
) -> *mut SkiiilHandle {
    let Some(home) = cstr_to_str(home_dir) else {
        return std::ptr::null_mut();
    };
    let Some(state) = cstr_to_str(state_dir) else {
        return std::ptr::null_mut();
    };
    let Some(assets) = cstr_to_str(assets_dir) else {
        return std::ptr::null_mut();
    };
    let engine = SkiiilEngine::new(
        PathBuf::from(home),
        PathBuf::from(state),
        PathBuf::from(assets),
    );
    Box::into_raw(Box::new(SkiiilHandle {
        engine: Mutex::new(engine),
    }))
}

#[no_mangle]
pub extern "C" fn skiiil_engine_free(handle: *mut SkiiilHandle) {
    if !handle.is_null() {
        unsafe {
            drop(Box::from_raw(handle));
        }
    }
}

#[no_mangle]
pub extern "C" fn skiiil_string_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            drop(CString::from_raw(ptr));
        }
    }
}

#[no_mangle]
pub extern "C" fn skiiil_list_hosts(handle: *mut SkiiilHandle) -> *mut c_char {
    let Some(h) = (unsafe { handle.as_ref() }) else {
        return into_c_json(&serde_json::json!([]));
    };
    let Ok(guard) = h.engine.lock() else {
        return into_c_json(&serde_json::json!([]));
    };
    into_c_json(&guard.hosts.all())
}

#[no_mangle]
pub extern "C" fn skiiil_resolve_mac_bundle(
    handle: *mut SkiiilHandle,
    bundle_id: *const c_char,
) -> *mut c_char {
    let (Some(h), Some(bid)) = (unsafe { handle.as_ref() }, cstr_to_str(bundle_id)) else {
        return into_c_json(&serde_json::Value::Null);
    };
    let Ok(guard) = h.engine.lock() else {
        return into_c_json(&serde_json::Value::Null);
    };
    into_c_json(&guard.hosts.resolve_mac_bundle(bid))
}

#[no_mangle]
pub extern "C" fn skiiil_resolve_win_process(
    handle: *mut SkiiilHandle,
    process_name: *const c_char,
) -> *mut c_char {
    let (Some(h), Some(proc_name)) = (unsafe { handle.as_ref() }, cstr_to_str(process_name)) else {
        return into_c_json(&serde_json::Value::Null);
    };
    let Ok(guard) = h.engine.lock() else {
        return into_c_json(&serde_json::Value::Null);
    };
    into_c_json(&guard.hosts.resolve_win_process(proc_name))
}

#[no_mangle]
pub extern "C" fn skiiil_sync_all_hosts(handle: *mut SkiiilHandle) -> *mut c_char {
    let Some(h) = (unsafe { handle.as_ref() }) else {
        return into_c_json(&serde_json::json!({}));
    };
    let Ok(mut guard) = h.engine.lock() else {
        return into_c_json(&serde_json::json!({}));
    };
    let counts = guard.sync_all_hosts();
    into_c_json(&counts)
}

#[no_mangle]
pub extern "C" fn skiiil_probe_models(handle: *mut SkiiilHandle) -> *mut c_char {
    let Some(h) = (unsafe { handle.as_ref() }) else {
        return into_c_json(&serde_json::Value::Null);
    };
    let Ok(mut guard) = h.engine.lock() else {
        return into_c_json(&serde_json::Value::Null);
    };
    let report = guard.probe_models();
    into_c_json(&report)
}

#[no_mangle]
pub extern "C" fn skiiil_recommend(
    handle: *mut SkiiilHandle,
    request_json: *const c_char,
) -> *mut c_char {
    let (Some(h), Some(raw)) = (unsafe { handle.as_ref() }, cstr_to_str(request_json)) else {
        return into_c_json(&serde_json::Value::Null);
    };
    let Ok(req) = serde_json::from_str::<RecommendRequest>(raw) else {
        return into_c_json(&serde_json::Value::Null);
    };
    let Ok(mut guard) = h.engine.lock() else {
        return into_c_json(&serde_json::Value::Null);
    };
    let result = guard.recommend_for(&req);
    into_c_json(&result)
}

#[no_mangle]
pub extern "C" fn skiiil_plan_insertion(
    handle: *mut SkiiilHandle,
    request_json: *const c_char,
) -> *mut c_char {
    let (Some(h), Some(raw)) = (unsafe { handle.as_ref() }, cstr_to_str(request_json)) else {
        return into_c_json(&serde_json::Value::Null);
    };
    let Ok(req) = serde_json::from_str::<PlanInsertionRequest>(raw) else {
        return into_c_json(&serde_json::Value::Null);
    };
    let Ok(mut guard) = h.engine.lock() else {
        return into_c_json(&serde_json::Value::Null);
    };
    let plan = guard.plan_insertion_for(&req);
    into_c_json(&plan)
}

#[no_mangle]
pub extern "C" fn skiiil_session_clear(
    handle: *mut SkiiilHandle,
    host_id: *const c_char,
    window_key: *const c_char,
) -> bool {
    let (Some(h), Some(hid), Some(wkey)) = (
        unsafe { handle.as_ref() },
        cstr_to_str(host_id),
        cstr_to_str(window_key),
    ) else {
        return false;
    };
    let Ok(mut guard) = h.engine.lock() else {
        return false;
    };
    guard.sessions.clear_session(&SessionKey::new(hid, wkey))
}

#[no_mangle]
pub extern "C" fn skiiil_get_host_catalog(
    handle: *mut SkiiilHandle,
    host_id: *const c_char,
) -> *mut c_char {
    let Some(h) = (unsafe { handle.as_ref() }) else {
        return into_c_json(&serde_json::json!([]));
    };
    let hid = cstr_to_str(host_id).unwrap_or("all");
    let Ok(guard) = h.engine.lock() else {
        return into_c_json(&serde_json::json!([]));
    };
    into_c_json(&guard.get_host_rows(hid))
}

#[no_mangle]
pub extern "C" fn skiiil_commit_insertion(
    handle: *mut SkiiilHandle,
    request_json: *const c_char,
) -> bool {
    let (Some(h), Some(raw)) = (unsafe { handle.as_ref() }, cstr_to_str(request_json)) else {
        return false;
    };
    let Ok(req) = serde_json::from_str::<CommitInsertionRequest>(raw) else {
        return false;
    };
    let Ok(mut guard) = h.engine.lock() else {
        return false;
    };
    guard.commit_insertion(
        SessionKey::new(req.host_id, req.window_key),
        &req.plan,
        req.pending_steps,
    );
    true
}

#[no_mangle]
pub extern "C" fn skiiil_bind_project(
    handle: *mut SkiiilHandle,
    host_id: *const c_char,
    window_key: *const c_char,
    project_dir: *const c_char,
) -> bool {
    let (Some(h), Some(hid), Some(wkey), Some(dir)) = (
        unsafe { handle.as_ref() },
        cstr_to_str(host_id),
        cstr_to_str(window_key),
        cstr_to_str(project_dir),
    ) else {
        return false;
    };
    let Ok(mut guard) = h.engine.lock() else {
        return false;
    };
    guard.bind_project(SessionKey::new(hid, wkey), PathBuf::from(dir))
}

#[no_mangle]
pub extern "C" fn skiiil_reload_config(handle: *mut SkiiilHandle) -> bool {
    let Some(h) = (unsafe { handle.as_ref() }) else {
        return false;
    };
    let Ok(mut guard) = h.engine.lock() else {
        return false;
    };
    guard.reload_state();
    true
}

#[no_mangle]
pub extern "C" fn skiiil_warm_vectors(handle: *mut SkiiilHandle) -> *mut c_char {
    let Some(h) = (unsafe { handle.as_ref() }) else {
        return into_c_json(&serde_json::json!({}));
    };
    let Ok(mut guard) = h.engine.lock() else {
        return into_c_json(&serde_json::json!({}));
    };
    into_c_json(&guard.warm_local_vectors())
}
