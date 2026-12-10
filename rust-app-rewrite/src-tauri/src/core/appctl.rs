//! Looking at and operating other apps (macOS only). The work is done by `kokoctl`, a small native helper that is started on
//! first use and spoken to in JSON lines (see native/macos/kokoctl.swift). It posts input straight to the target app, so the
//! user's own mouse and keyboard keep working, and it draws the AI's own cursor on top of the screen.
//!
//! Only the operations below are forwarded, and the helper stays alive until the app closes (it exits when its input does).
use super::{Res, ToolError};
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::mpsc::{channel, Receiver, RecvTimeoutError};
use std::sync::Mutex;
use std::time::Duration;

const OPS: &[&str] = &["status", "request", "apps", "windows", "window", "shot", "activate", "click", "hover", "drag", "scroll", "type", "key", "hideCursor"];

struct Helper {
    child: Child,
    stdin: ChildStdin,
    replies: Receiver<Value>,
    next: u64,
}

static HELPER: Mutex<Option<Helper>> = Mutex::new(None);

fn start(path: &Path) -> Result<Helper, ToolError> {
    if !path.is_file() {
        return Err(ToolError::new("APP", "The helper that controls other apps is missing from this build of Koko."));
    }
    let mut child = Command::new(path).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn().map_err(|e| ToolError::new("APP", format!("Could not start the app-control helper: {e}")))?;
    let stdin = child.stdin.take().ok_or_else(|| ToolError::new("APP", "Could not talk to the helper."))?;
    let out = child.stdout.take().ok_or_else(|| ToolError::new("APP", "Could not talk to the helper."))?;
    let (tx, replies) = channel();
    std::thread::spawn(move || {
        for line in BufReader::new(out).lines().map_while(Result::ok) {
            if let Ok(v) = serde_json::from_str::<Value>(&line) {
                if tx.send(v).is_err() {
                    break;
                }
            }
        }
    });
    Ok(Helper { child, stdin, replies, next: 1 })
}

/// Run one operation. Blocking: call it from a worker thread. Calls are made one at a time, in order.
pub fn call(helper: &Path, op: &str, args: &Value) -> Res {
    if !cfg!(target_os = "macos") {
        return Err(ToolError::new("APP", "Controlling other apps only works on macOS for now."));
    }
    if !OPS.contains(&op) {
        return Err(ToolError::new("APP", "Unknown operation."));
    }
    let mut guard = HELPER.lock().unwrap_or_else(|e| e.into_inner());
    // a helper that has exited (or was killed) is replaced
    if guard.as_mut().is_some_and(|h| h.child.try_wait().ok().flatten().is_some()) {
        *guard = None;
    }
    if guard.is_none() {
        *guard = Some(start(helper)?);
    }
    let h = guard.as_mut().unwrap();
    let id = h.next;
    h.next += 1;
    let line = json!({ "id": id, "op": op, "args": args }).to_string() + "\n";
    if h.stdin.write_all(line.as_bytes()).and_then(|_| h.stdin.flush()).is_err() {
        *guard = None;
        return Err(ToolError::new("APP", "The app-control helper stopped. Try again."));
    }
    // typing takes a moment per character
    let wait = Duration::from_secs(30 + args.get("text").and_then(Value::as_str).map_or(0, |t| t.chars().count() as u64 / 40));
    loop {
        match h.replies.recv_timeout(wait) {
            Ok(v) if v.get("id").and_then(Value::as_u64) == Some(id) => {
                return if v.get("ok").and_then(Value::as_bool) == Some(true) {
                    Ok(v.get("data").cloned().unwrap_or(Value::Null))
                } else {
                    Err(ToolError::new("APP", v.get("error").and_then(Value::as_str).unwrap_or("The operation failed.")))
                };
            }
            Ok(_) => continue, // a late answer to an earlier call that gave up
            Err(RecvTimeoutError::Timeout) => {
                let _ = h.child.kill();
                *guard = None;
                return Err(ToolError::new("APP", "The app did not respond in time."));
            }
            Err(RecvTimeoutError::Disconnected) => {
                *guard = None;
                return Err(ToolError::new("APP", "The app-control helper stopped. Try again."));
            }
        }
    }
}

/// Where the helper is in a built app, with a fallback for running from a source checkout.
pub fn bundled(resource_dir: Option<PathBuf>) -> PathBuf {
    resource_dir.map(|d| d.join("resources/kokoctl")).filter(|p| p.is_file()).unwrap_or_else(|| PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("resources/kokoctl"))
}

/// Stop the helper (and with it the AI's cursor).
pub fn stop() {
    if let Some(mut h) = HELPER.lock().unwrap_or_else(|e| e.into_inner()).take() {
        let _ = h.child.kill();
    }
}
