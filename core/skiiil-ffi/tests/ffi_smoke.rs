use std::ffi::{CStr, CString};
use std::path::PathBuf;

use skiiil_ffi::{
    skiiil_engine_free, skiiil_engine_new, skiiil_list_hosts, skiiil_plan_insertion,
    skiiil_resolve_mac_bundle, skiiil_resolve_win_process, skiiil_string_free,
};

fn take_c_json(ptr: *mut std::os::raw::c_char) -> serde_json::Value {
    assert!(!ptr.is_null());
    let text = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_string();
    skiiil_string_free(ptr);
    serde_json::from_str(&text).unwrap()
}

#[test]
fn ffi_roundtrip_hosts_and_plan_insertion() {
    let tmp = tempfile::tempdir().unwrap();
    let home = CString::new(tmp.path().to_str().unwrap()).unwrap();
    let state = CString::new(tmp.path().join("state").to_str().unwrap()).unwrap();
    let assets_path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .join("Center/assets");
    let assets = CString::new(assets_path.to_str().unwrap()).unwrap();

    let handle = skiiil_engine_new(home.as_ptr(), state.as_ptr(), assets.as_ptr());
    assert!(!handle.is_null());

    let hosts = take_c_json(skiiil_list_hosts(handle));
    assert_eq!(hosts.as_array().unwrap().len(), 4);

    let agy = CString::new("com.google.antigravity").unwrap();
    let resolved_mac = take_c_json(skiiil_resolve_mac_bundle(handle, agy.as_ptr()));
    assert_eq!(resolved_mac["id"], "antigravity");
    assert_eq!(resolved_mac["listen_scope"], "composer_only");

    let wb = CString::new("WorkBuddy.exe").unwrap();
    let resolved_win = take_c_json(skiiil_resolve_win_process(handle, wb.as_ptr()));
    assert_eq!(resolved_win["id"], "workbuddy");
    assert_eq!(resolved_win["syntax"], "slash_prefix");

    let req = serde_json::json!({
        "host_id": "claude",
        "window_key": "win-1",
        "draft": "帮我检查代码 🦊",
        "steps": [{ "id": "code-review", "title": "代码评审", "ambiguous": false }],
        "hold": false,
        "toggle": true
    });
    let req_c = CString::new(req.to_string()).unwrap();
    let plan = take_c_json(skiiil_plan_insertion(handle, req_c.as_ptr()));
    assert_eq!(plan["prefix"], "/code-review ");
    assert_eq!(plan["echo"], "/code-review 帮我检查代码 🦊");
    assert!(!plan["chunks"].as_array().unwrap().is_empty());

    skiiil_engine_free(handle);
}
