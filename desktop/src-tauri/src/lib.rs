//! Rundock desktop: a thin client of the Rundock engine (long-session-engines).
//!
//! The app never owns a docked process. It makes sure the engine runs (starting
//! the bundled `rundock.exe engine run` detached when nothing answers), relays
//! the engine's loopback HTTP API to the webview with the `X-Rundock-Client`
//! header, and turns the engine's SSE stream into Tauri events. Closing the
//! window stops nothing.

mod devcentr;
mod engine;
mod mcp;
mod tools;
mod widget;

use std::path::{Path, PathBuf};
use std::time::Duration;

use base64::Engine as _;
use serde_json::{json, Value};
use tauri::Manager;
use tauri_plugin_opener::OpenerExt;

pub(crate) const CLIENT: &str = "rundock-desktop";

pub(crate) fn port() -> u16 {
    std::env::var("RUNDOCK_HTTP_PORT")
        .ok()
        .and_then(|v| v.parse().ok())
        .filter(|p| *p != 0)
        .unwrap_or(17360)
}

pub(crate) fn base() -> String {
    format!("http://127.0.0.1:{}", port())
}

pub(crate) fn agent(read_timeout: Duration) -> ureq::Agent {
    ureq::AgentBuilder::new()
        .timeout_connect(Duration::from_millis(1500))
        .timeout_read(read_timeout)
        .build()
}

fn api_blocking(method: &str, path: &str, body: Option<Value>) -> Result<Value, String> {
    if !path.starts_with("/v1/") {
        return Err("API paths start with /v1/".into());
    }
    let url = format!("{}{}", base(), path);
    let req = agent(Duration::from_secs(60))
        .request(method, &url)
        .set("X-Rundock-Client", CLIENT);
    let res = match method {
        "POST" => req
            .set("Content-Type", "application/json")
            .send_string(&body.unwrap_or_else(|| json!({})).to_string()),
        "GET" => req.call(),
        _ => return Err(format!("unsupported method {method}")),
    };
    match res {
        Ok(r) => r.into_json::<Value>().map_err(|e| format!("bad engine response: {e}")),
        Err(ureq::Error::Status(code, r)) => {
            let v: Value = r.into_json().unwrap_or(Value::Null);
            Err(v
                .pointer("/error/message")
                .and_then(|m| m.as_str())
                .map(String::from)
                .unwrap_or_else(|| format!("engine answered HTTP {code}")))
        }
        Err(e) => Err(format!("The Rundock engine is not reachable ({e}).")),
    }
}

/// Relay one v1 API call to the engine.
#[tauri::command]
async fn api(method: String, path: String, body: Option<Value>) -> Result<Value, String> {
    tauri::async_runtime::spawn_blocking(move || api_blocking(&method, &path, body))
        .await
        .map_err(|e| e.to_string())?
}

fn is_web_url(u: &str) -> bool {
    let l = u.to_ascii_lowercase();
    l.starts_with("http://") || l.starts_with("https://")
}

/// Open a card's http(s) URL in the default browser.
#[tauri::command]
fn open_url(app: tauri::AppHandle, url: String) -> Result<(), String> {
    if !is_web_url(&url) {
        return Err(format!("not a web address: {url}"));
    }
    app.opener().open_url(url, None::<&str>).map_err(|e| e.to_string())
}

/// Open a file or folder with its default app (log files, working folders).
#[tauri::command]
fn open_path(app: tauri::AppHandle, path: String) -> Result<(), String> {
    if path.is_empty() || !Path::new(&path).exists() {
        return Err(format!("{path} does not exist (yet)"));
    }
    app.opener().open_path(path, None::<&str>).map_err(|e| e.to_string())
}

/// Reveal a file in Explorer / Finder / the file manager.
#[tauri::command]
fn reveal_path(app: tauri::AppHandle, path: String) -> Result<(), String> {
    if path.is_empty() || !Path::new(&path).exists() {
        return Err(format!("{path} does not exist (yet)"));
    }
    app.opener().reveal_item_in_dir(path).map_err(|e| e.to_string())
}

fn mime_for(p: &Path) -> Option<&'static str> {
    match p.extension()?.to_str()?.to_ascii_lowercase().as_str() {
        "png" => Some("image/png"),
        "svg" => Some("image/svg+xml"),
        "ico" => Some("image/x-icon"),
        "jpg" | "jpeg" => Some("image/jpeg"),
        "webp" => Some("image/webp"),
        "gif" => Some("image/gif"),
        _ => None,
    }
}

fn data_url(mime: &str, bytes: &[u8]) -> String {
    format!("data:{mime};base64,{}", base64::engine::general_purpose::STANDARD.encode(bytes))
}

const ICON_CAP: u64 = 1024 * 1024;

fn icon_from_file(icon: &str, cwd: &str) -> Option<String> {
    let mut p = PathBuf::from(icon);
    if p.is_relative() && !cwd.is_empty() {
        p = Path::new(cwd).join(p);
    }
    let mime = mime_for(&p)?;
    let meta = std::fs::metadata(&p).ok()?;
    if !meta.is_file() || meta.len() > ICON_CAP {
        return None;
    }
    Some(data_url(mime, &std::fs::read(&p).ok()?))
}

fn icon_from_web(url: &str) -> Option<String> {
    let r = agent(Duration::from_millis(1500)).get(url).call().ok()?;
    let ct = r.content_type().to_ascii_lowercase();
    if !ct.starts_with("image/") {
        return None;
    }
    let mut bytes = Vec::new();
    use std::io::Read;
    r.into_reader().take(ICON_CAP).read_to_end(&mut bytes).ok()?;
    if bytes.is_empty() {
        return None;
    }
    Some(data_url(&ct, &bytes))
}

fn is_loopback(url: &str) -> bool {
    let l = url.to_ascii_lowercase();
    ["http://localhost", "http://127.0.0.1", "http://[::1]", "https://localhost", "https://127.0.0.1"]
        .iter()
        .any(|p| l.starts_with(p))
        || l.split("://").nth(1).map(|h| h.split(['/', ':']).next().unwrap_or("").ends_with(".localhost")).unwrap_or(false)
}

/// Resolve a card icon as a data URL: the card's icon (file or URL), then the
/// live site's favicon (loopback only), else nothing (the UI draws a kind glyph).
#[tauri::command]
async fn load_icon(icon: String, cwd: String, url: String, live: bool) -> Option<String> {
    tauri::async_runtime::spawn_blocking(move || {
        if !icon.is_empty() {
            if is_web_url(&icon) {
                if is_loopback(&icon) {
                    if let Some(v) = icon_from_web(&icon) {
                        return Some(v);
                    }
                }
            } else if let Some(v) = icon_from_file(&icon, &cwd) {
                return Some(v);
            }
        }
        if live && is_loopback(&url) {
            let root = url.trim_end_matches('/');
            for p in ["/favicon.svg", "/favicon.ico", "/favicon.png"] {
                if let Some(v) = icon_from_web(&format!("{root}{p}")) {
                    return Some(v);
                }
            }
        }
        None
    })
    .await
    .ok()
    .flatten()
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let background = std::env::args().any(|a| a == "--background");
    widget::set_started_in_background(background);
    let Some(wake_handle) = widget::acquire_single_instance(background) else {
        return;
    };
    widget::ensure_toast_aumid();

    tauri::Builder::default()
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_dialog::init())
        .setup(move |app| {
            engine::start_event_relay(app.handle().clone());
            widget::start_wake_listener(app.handle().clone(), wake_handle);
            if let Some(w) = app.get_webview_window("main") {
                let _ = w.set_title("Rundock");
                if background {
                    let _ = w.set_skip_taskbar(true);
                    let _ = w.hide();
                }
            }
            Ok(())
        })
        .on_window_event(|window, event| {
            if let tauri::WindowEvent::CloseRequested { api, .. } = event {
                if !widget::allow_exit() {
                    api.prevent_close();
                    widget::hide_to_background(window.app_handle());
                }
            }
        })
        .invoke_handler(tauri::generate_handler![
            api,
            open_url,
            open_path,
            reveal_path,
            load_icon,
            engine::ensure_engine,
            mcp::mcp_setup_info,
            mcp::test_mcp_server,
            devcentr::devcentr_status,
            devcentr::open_in_devcentr,
            devcentr::install_devcentr,
            tools::uniconfig_status,
            tools::open_in_uniconfig,
            tools::docker_browse,
            tools::open_docker_desktop,
            widget::started_in_background,
            widget::is_fullscreen_active,
            widget::set_widget_presence,
            widget::notify_service,
            widget::autostart_status,
            widget::set_autostart,
            widget::quit_app,
        ])
        .run(tauri::generate_context!())
        .expect("error while running Rundock");
}
