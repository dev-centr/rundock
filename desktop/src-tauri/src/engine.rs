//! Finding, starting, and listening to the Rundock engine.

use std::io::{BufRead, BufReader};
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use serde::Serialize;
use serde_json::Value;
use tauri::{AppHandle, Emitter, Manager};

use crate::{agent, base, CLIENT};

#[derive(Serialize)]
pub struct EngineStatus {
    running: bool,
    started: bool,
    path: Option<String>,
    info: Option<Value>,
    error: Option<String>,
}

fn engine_info() -> Option<Value> {
    agent(Duration::from_secs(3))
        .get(&format!("{}/v1/engine", base()))
        .set("X-Rundock-Client", CLIENT)
        .call()
        .ok()?
        .into_json()
        .ok()
}

const EXE: &str = if cfg!(windows) { "rundock.exe" } else { "rundock" };

/// Engine binaries in preference order: `RUNDOCK_ENGINE`, the app's own install
/// (bundled resource), next to the app exe, `PATH`, then the source checkout
/// this app was built from (development).
fn candidates(app: &AppHandle) -> Vec<PathBuf> {
    let mut v = Vec::new();
    if let Ok(p) = std::env::var("RUNDOCK_ENGINE") {
        v.push(PathBuf::from(p));
    }
    if let Ok(dir) = app.path().resource_dir() {
        v.push(dir.join("engine").join(EXE));
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            v.push(dir.join("engine").join(EXE));
            v.push(dir.join(EXE));
        }
    }
    if let Some(path) = std::env::var_os("PATH") {
        for dir in std::env::split_paths(&path) {
            v.push(dir.join(EXE));
        }
    }
    v.push(PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("..").join("..").join(EXE));
    v
}

pub(crate) fn find_engine(app: &AppHandle) -> Option<PathBuf> {
    candidates(app).into_iter().find(|p| p.is_file()).map(|p| dunce(p))
}

/// Strip the `\\?\` prefix Windows canonical paths sometimes carry.
fn dunce(p: PathBuf) -> PathBuf {
    let s = p.to_string_lossy();
    match s.strip_prefix(r"\\?\") {
        Some(rest) => PathBuf::from(rest),
        None => p,
    }
}

fn spawn_detached(exe: &PathBuf) -> std::io::Result<()> {
    let mut cmd = Command::new(exe);
    cmd.args(["engine", "run"])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    if let Some(dir) = exe.parent() {
        cmd.current_dir(dir);
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        const CREATE_NEW_PROCESS_GROUP: u32 = 0x0000_0200;
        const CREATE_BREAKAWAY_FROM_JOB: u32 = 0x0100_0000;
        let base = CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP;
        cmd.creation_flags(base | CREATE_BREAKAWAY_FROM_JOB);
        match cmd.spawn() {
            Ok(_) => return Ok(()),
            Err(_) => {
                cmd.creation_flags(base);
            }
        }
    }
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        cmd.process_group(0);
    }
    cmd.spawn().map(|_| ())
}

fn ensure_blocking(app: &AppHandle) -> EngineStatus {
    if let Some(info) = engine_info() {
        return EngineStatus { running: true, started: false, path: None, info: Some(info), error: None };
    }
    let Some(exe) = find_engine(app) else {
        return EngineStatus {
            running: false,
            started: false,
            path: None,
            info: None,
            error: Some("Could not find rundock.exe (looked in the app folder, PATH, and the source checkout).".into()),
        };
    };
    let path = Some(exe.to_string_lossy().into_owned());
    if let Err(e) = spawn_detached(&exe) {
        return EngineStatus {
            running: false,
            started: false,
            path,
            info: None,
            error: Some(format!("Could not start {}: {e}", exe.display())),
        };
    }
    let deadline = Instant::now() + Duration::from_secs(8);
    while Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(200));
        if let Some(info) = engine_info() {
            return EngineStatus { running: true, started: true, path, info: Some(info), error: None };
        }
    }
    EngineStatus {
        running: false,
        started: true,
        path,
        info: None,
        error: Some(format!(
            "Started the engine but it did not answer on {} within 8 seconds.",
            base()
        )),
    }
}

/// Make sure an engine answers on the loopback API, starting one when needed.
#[tauri::command]
pub async fn ensure_engine(app: AppHandle) -> Result<EngineStatus, String> {
    tauri::async_runtime::spawn_blocking(move || ensure_blocking(&app))
        .await
        .map_err(|e| e.to_string())
}

static RELAY_STARTED: AtomicBool = AtomicBool::new(false);

fn current_seq() -> Option<i64> {
    let v: Value = agent(Duration::from_secs(10))
        .get(&format!("{}/v1/state", base()))
        .set("X-Rundock-Client", CLIENT)
        .call()
        .ok()?
        .into_json()
        .ok()?;
    v.get("seq").and_then(|s| s.as_i64())
}

/// One SSE session. Returns when the stream ends or fails.
fn stream_once(app: &AppHandle, since: &mut i64) -> Result<(), String> {
    // The engine pings every 15 s, so 45 s of silence means the link is dead.
    let resp = agent(Duration::from_secs(45))
        .get(&format!("{}/v1/events?since={}", base(), since))
        .set("X-Rundock-Client", CLIENT)
        .set("Accept", "text/event-stream")
        .set("Last-Event-ID", &since.to_string())
        .call()
        .map_err(|e| e.to_string())?;
    let _ = app.emit("rundock://connection", serde_json::json!({ "connected": true }));
    let reader = BufReader::new(resp.into_reader());
    let mut data = String::new();
    let mut id: Option<i64> = None;
    for line in reader.lines() {
        let line = line.map_err(|e| e.to_string())?;
        if line.is_empty() {
            if !data.is_empty() {
                if let Some(i) = id {
                    *since = i;
                }
                let payload: Value = serde_json::from_str(&data).unwrap_or(Value::String(data.clone()));
                let _ = app.emit("rundock://event", payload);
            }
            data.clear();
            id = None;
        } else if let Some(rest) = line.strip_prefix("data:") {
            if !data.is_empty() {
                data.push('\n');
            }
            data.push_str(rest.trim_start());
        } else if let Some(rest) = line.strip_prefix("id:") {
            id = rest.trim().parse().ok();
        }
    }
    Err("event stream closed".into())
}

/// Relay the engine's SSE stream as `rundock://event`, reconnecting forever.
pub fn start_event_relay(app: AppHandle) {
    if RELAY_STARTED.swap(true, Ordering::SeqCst) {
        return;
    }
    std::thread::spawn(move || {
        let mut since: Option<i64> = None;
        loop {
            let mut s = match since {
                Some(s) => s,
                None => match current_seq() {
                    Some(s) => s,
                    None => {
                        std::thread::sleep(Duration::from_millis(1500));
                        continue;
                    }
                },
            };
            let err = stream_once(&app, &mut s).err();
            since = Some(s);
            let _ = app.emit(
                "rundock://connection",
                serde_json::json!({ "connected": false, "error": err }),
            );
            std::thread::sleep(Duration::from_millis(1500));
            // A restarted engine starts a new sequence; resync from /v1/state.
            if let Some(cur) = current_seq() {
                if cur < s {
                    since = Some(cur);
                }
            }
        }
    });
}
