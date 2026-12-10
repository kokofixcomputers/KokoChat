//! Quick check of the app-control helper against a running app: cargo run --example appctl -- Calculator
use koko_tauri::core::appctl::{bundled, call};
use serde_json::{json, Value};

fn main() {
    let name = std::env::args().nth(1).unwrap_or_else(|| "Calculator".into());
    let helper = bundled(None);
    let show = |label: &str, v: Value| println!("{label}: {}", v.to_string().chars().take(300).collect::<String>());
    show("status", call(&helper, "status", &json!({})).unwrap());
    let apps = call(&helper, "apps", &json!({})).unwrap();
    let app = apps.as_array().unwrap().iter().find(|a| a["name"] == name.as_str()).expect("app not running").clone();
    let pid = app["pid"].clone();
    let wins = call(&helper, "windows", &json!({ "pid": pid })).unwrap();
    show("windows", wins.clone());
    let wid = wins[0]["id"].clone();
    let shot = call(&helper, "shot", &json!({ "pid": pid, "windowId": wid, "maxWidth": 500 })).unwrap();
    println!("shot: {}x{} px for {}x{} points, {} bytes", shot["width"], shot["height"], shot["pointWidth"], shot["pointHeight"], shot["dataUrl"].as_str().unwrap().len());
    show("click", call(&helper, "click", &json!({ "pid": pid, "windowId": wid, "x": 34, "y": 330 })).unwrap());
    println!("bad key: {:?}", call(&helper, "key", &json!({ "pid": pid, "windowId": wid, "key": "cmd+nope" })).err().map(|e| e.message));
    println!("unknown op: {:?}", call(&helper, "rm", &json!({})).err().map(|e| e.message));
}
