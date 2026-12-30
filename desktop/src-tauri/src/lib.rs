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
mod themes;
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

pub(crate) fn api_blocking(method: &str, path: &str, body: Option<Value>) -> Result<Value, String> {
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

/// Return this desktop host's PID and executable path so the D engine updater
/// can wait for the UI to exit before applying an installer and relaunch it.
#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
struct ClientIdentity {
    pid: u32,
    exe_path: String,
}

#[tauri::command]
fn client_identity() -> ClientIdentity {
    ClientIdentity {
        pid: std::process::id(),
        exe_path: std::env::current_exe()
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_default(),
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

/// Set the webview zoom factor (clamped to 0.5..=2.0).
#[tauri::command]
async fn set_zoom(window: tauri::WebviewWindow, scale: f64) -> Result<(), String> {
    if !scale.is_finite() {
        return Err("invalid zoom scale".into());
    }
    window.set_zoom(scale.clamp(0.5, 2.0)).map_err(|e| e.to_string())
}

fn initial_window_bg() -> tauri::window::Color {
    #[cfg(windows)]
    {
        use winreg::enums::HKEY_CURRENT_USER;
        use winreg::RegKey;
        let hkcu = RegKey::predef(HKEY_CURRENT_USER);
        if let Ok(key) = hkcu.open_subkey("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize") {
            if let Ok(val) = key.get_value::<u32, _>("AppsUseLightTheme") {
                if val == 1 {
                    return tauri::window::Color(246, 243, 237, 255);
                }
            }
        }
    }
    tauri::window::Color(23, 20, 18, 255)
}

fn should_sync_opaque_window_bg(label: &str) -> bool {
    label != "toast"
}

/// Sync the native WebView2 background color with the active theme to avoid white flashes.
#[tauri::command]
async fn set_window_bg(window: tauri::WebviewWindow, r: u8, g: u8, b: u8) -> Result<(), String> {
    if !should_sync_opaque_window_bg(window.label()) {
        return Ok(());
    }
    window
        .set_background_color(Some(tauri::window::Color(r, g, b, 255)))
        .map_err(|e| e.to_string())
}

/// Reveal the main window once the frontend has committed its first themed paint.
#[tauri::command]
async fn show_main_ready(app: tauri::AppHandle) {
    if widget::started_in_background() {
        return;
    }
    if widget::is_started_as_notice() {
        let _ = widget::raise_main(&app);
        return;
    }
    if let Some(w) = app.get_webview_window("main") {
        if !w.is_visible().unwrap_or(false) {
            let _ = w.show();
            let _ = w.set_focus();
        }
    }
}

#[tauri::command]
async fn window_minimize(window: tauri::WebviewWindow) -> Result<(), String> {
    if window.is_visible().unwrap_or(false) {
        let _ = window.show();
    }
    window.minimize().map_err(|e| e.to_string())
}

#[tauri::command]
async fn window_is_maximized(window: tauri::WebviewWindow) -> Result<bool, String> {
    window.is_maximized().map_err(|e| e.to_string())
}

#[tauri::command]
async fn window_toggle_maximize(window: tauri::WebviewWindow) -> Result<bool, String> {
    if window.is_visible().unwrap_or(false) {
        // Sync tao's internal WindowFlags::VISIBLE when the window was revealed via SW_SHOWNOACTIVATE (--notice);
        // otherwise tao's maximize() sees !VISIBLE and calls ShowWindow(SW_HIDE) instead of maximizing.
        let _ = window.show();
    }
    let was_max = window.is_maximized().map_err(|e| e.to_string())?;
    if was_max {
        window.unmaximize().map_err(|e| e.to_string())?;
        Ok(false)
    } else {
        window.maximize().map_err(|e| e.to_string())?;
        Ok(true)
    }
}

#[tauri::command]
async fn window_hide(app: tauri::AppHandle) {
    widget::hide_to_background(&app);
}

#[tauri::command]
async fn window_start_dragging(window: tauri::WebviewWindow) -> Result<(), String> {
    window.start_dragging().map_err(|e| e.to_string())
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
const HTML_HEAD_CAP: u64 = 64 * 1024;

const LOCAL_ICON_CANDIDATES: &[&str] = &[
    "public/favicon.svg",
    "public/favicon.png",
    "public/favicon.ico",
    "public/icon.svg",
    "public/icon.png",
    "public/logo.svg",
    "public/logo.png",
    "public/apple-touch-icon.png",
    "public/icon-192.png",
    "static/favicon.svg",
    "static/favicon.png",
    "static/favicon.ico",
    "static/icon.svg",
    "static/logo.svg",
    "src/app/icon.svg",
    "src/app/icon.png",
    "src/app/favicon.ico",
    "app/icon.svg",
    "app/icon.png",
    "app/favicon.ico",
    "src/favicon.svg",
    "src/favicon.png",
    "src/favicon.ico",
    "assets/favicon.svg",
    "assets/favicon.png",
    "assets/favicon.ico",
    "assets/logo.svg",
    "assets/icon.svg",
    "favicon.svg",
    "favicon.png",
    "favicon.ico",
    "src-tauri/icons/128x128.png",
    "src-tauri/icons/icon.png",
    "src-tauri/icons/32x32.png",
];

fn icon_from_path(p: &Path) -> Option<String> {
    let mime = mime_for(p)?;
    let meta = std::fs::metadata(p).ok()?;
    if !meta.is_file() || meta.len() > ICON_CAP {
        return None;
    }
    Some(data_url(mime, &std::fs::read(p).ok()?))
}

fn icon_from_file(icon: &str, base: &str) -> Option<String> {
    let mut p = PathBuf::from(icon);
    if p.is_relative() && !base.is_empty() {
        p = Path::new(base).join(p);
    }
    icon_from_path(&p)
}

fn search_roots(cwd: &str, worktree: Option<&str>) -> Vec<PathBuf> {
    let mut roots = Vec::new();
    let mut push_unique = |raw: &str| {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            return;
        }
        let norm = trimmed.replace('\\', "/").trim_end_matches('/').to_ascii_lowercase();
        let dup = roots.iter().any(|existing: &PathBuf| {
            existing
                .to_string_lossy()
                .replace('\\', "/")
                .trim_end_matches('/')
                .to_ascii_lowercase()
                == norm
        });
        if !dup {
            roots.push(PathBuf::from(trimmed));
        }
    };
    push_unique(cwd);
    if let Some(wt) = worktree {
        push_unique(wt);
    }
    roots
}

fn icon_from_project_dir(dir: &Path) -> Option<String> {
    if !dir.is_dir() {
        return None;
    }
    for rel in LOCAL_ICON_CANDIDATES {
        let candidate = dir.join(rel);
        if let Some(v) = icon_from_path(&candidate) {
            return Some(v);
        }
    }
    None
}

enum WebIcon {
    Found(String),
    NotFound,
    Unreachable,
}

fn icon_agent() -> ureq::Agent {
    ureq::AgentBuilder::new()
        .timeout_connect(Duration::from_millis(600))
        .timeout_read(Duration::from_millis(1000))
        .build()
}

fn fetch_web_icon(url: &str) -> WebIcon {
    match icon_agent().get(url).call() {
        Ok(r) => {
            let ct = r.content_type().to_ascii_lowercase();
            let mut bytes = Vec::new();
            use std::io::Read;
            if r.into_reader().take(ICON_CAP).read_to_end(&mut bytes).is_err() || bytes.is_empty() {
                return WebIcon::NotFound;
            }
            if ct.starts_with("image/") {
                return WebIcon::Found(data_url(&ct, &bytes));
            }
            if url.to_ascii_lowercase().ends_with(".ico") && bytes.starts_with(&[0, 0, 1, 0]) {
                return WebIcon::Found(data_url("image/x-icon", &bytes));
            }
            WebIcon::NotFound
        }
        Err(ureq::Error::Status(_, _)) => WebIcon::NotFound,
        Err(ureq::Error::Transport(_)) => WebIcon::Unreachable,
    }
}

fn html_attr_value(tag: &str, name: &str) -> Option<String> {
    let lower = tag.to_ascii_lowercase();
    let needle = format!("{name}=");
    let mut pos = 0;
    while let Some(found) = lower[pos..].find(&needle) {
        let start = pos + found;
        let boundary_ok = start == 0
            || lower.as_bytes()[start - 1].is_ascii_whitespace()
            || lower.as_bytes()[start - 1] == b'<';
        pos = start + needle.len();
        if !boundary_ok {
            continue;
        }
        let rest = tag[pos..].trim_start();
        if let Some(quote) = rest.chars().next().filter(|c| *c == '"' || *c == '\'') {
            let inner = &rest[quote.len_utf8()..];
            if let Some(end) = inner.find(quote) {
                return Some(inner[..end].trim().to_string());
            }
        } else {
            let end = rest
                .find(|c: char| c.is_ascii_whitespace() || c == '>' || c == '/')
                .unwrap_or(rest.len());
            if end > 0 {
                return Some(rest[..end].trim().to_string());
            }
        }
    }
    None
}

fn extract_html_icon_href(html: &str) -> Option<String> {
    let lower = html.to_ascii_lowercase();
    let mut pos = 0;
    while let Some(idx) = lower[pos..].find("<link") {
        let start = pos + idx;
        let Some(end_rel) = html[start..].find('>') else {
            break;
        };
        let tag = &html[start..=start + end_rel];
        pos = start + end_rel + 1;
        if let Some(rel) = html_attr_value(tag, "rel") {
            let rel_low = rel.to_ascii_lowercase();
            let is_icon = rel_low
                .split_whitespace()
                .any(|tok| tok == "icon" || tok == "apple-touch-icon");
            if is_icon {
                if let Some(href) = html_attr_value(tag, "href") {
                    if !href.is_empty() {
                        return Some(href);
                    }
                }
            }
        }
    }
    None
}

fn icon_from_html_page(root: &str) -> Option<String> {
    let r = icon_agent().get(&format!("{root}/")).call().ok()?;
    let ct = r.content_type().to_ascii_lowercase();
    if !ct.contains("html") {
        return None;
    }
    let mut bytes = Vec::new();
    use std::io::Read;
    r.into_reader().take(HTML_HEAD_CAP).read_to_end(&mut bytes).ok()?;
    let html = String::from_utf8_lossy(&bytes);
    let href = extract_html_icon_href(&html)?;
    if href.starts_with("data:image/") {
        return Some(href);
    }
    let resolved = if is_web_url(&href) {
        if !is_loopback(&href) {
            return None;
        }
        href
    } else if href.starts_with('/') {
        format!("{root}{href}")
    } else {
        format!("{root}/{href}")
    };
    match fetch_web_icon(&resolved) {
        WebIcon::Found(v) => Some(v),
        _ => None,
    }
}

fn is_loopback(url: &str) -> bool {
    let l = url.to_ascii_lowercase();
    ["http://localhost", "http://127.0.0.1", "http://[::1]", "https://localhost", "https://127.0.0.1"]
        .iter()
        .any(|p| l.starts_with(p))
        || l.split("://").nth(1).map(|h| h.split(['/', ':']).next().unwrap_or("").ends_with(".localhost")).unwrap_or(false)
}

fn resolve_icon(icon: &str, cwd: &str, worktree: Option<&str>, url: &str, live: bool) -> Option<String> {
    let roots = search_roots(cwd, worktree);

    if !icon.is_empty() {
        if is_web_url(icon) {
            if is_loopback(icon) {
                if let WebIcon::Found(v) = fetch_web_icon(icon) {
                    return Some(v);
                }
            }
        } else {
            for root in &roots {
                if let Some(v) = icon_from_file(icon, &root.to_string_lossy()) {
                    return Some(v);
                }
            }
            if let Some(v) = icon_from_file(icon, "") {
                return Some(v);
            }
        }
    }

    if live && is_loopback(url) {
        let root = url.trim_end_matches('/');
        let mut reachable = true;
        for p in ["/favicon.svg", "/favicon.ico", "/favicon.png"] {
            match fetch_web_icon(&format!("{root}{p}")) {
                WebIcon::Found(v) => return Some(v),
                WebIcon::NotFound => {}
                WebIcon::Unreachable => {
                    reachable = false;
                    break;
                }
            }
        }
        if reachable {
            if let Some(v) = icon_from_html_page(root) {
                return Some(v);
            }
        }
    }

    for root in &roots {
        if let Some(v) = icon_from_project_dir(root) {
            return Some(v);
        }
    }

    None
}

/// Resolve a card icon as a data URL: the card's icon (file or URL), then the
/// live site's favicon (loopback only), then conventional local project favicons,
/// else nothing (the UI draws a kind glyph).
#[tauri::command]
async fn load_icon(icon: String, cwd: String, worktree: Option<String>, url: String, live: bool) -> Option<String> {
    tauri::async_runtime::spawn_blocking(move || resolve_icon(&icon, &cwd, worktree.as_deref(), &url, live))
        .await
        .ok()
        .flatten()
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let background = std::env::args().any(|a| a == "--background");
    let notice = std::env::args().any(|a| a == "--notice");
    let effective_bg = background || (notice && widget::is_fullscreen_active());
    widget::set_started_in_background(effective_bg);
    widget::set_started_as_notice(notice && !effective_bg);
    let Some(wake_handle) = widget::acquire_single_instance(effective_bg) else {
        return;
    };
    widget::ensure_toast_aumid();
    widget::start_toast_expiry_watch();

    tauri::Builder::default()
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_dialog::init())
        .setup(move |app| {
            engine::start_event_relay(app.handle().clone());
            widget::start_wake_listener(app.handle().clone(), wake_handle);
            widget::ensure_autostart_default();
            if let Some(w) = app.get_webview_window("main") {
                let _ = w.set_title("Rundock");
                let _ = w.set_background_color(Some(initial_window_bg()));
                if effective_bg {
                    let _ = w.set_skip_taskbar(true);
                    let _ = w.hide();
                } else if !notice {
                    let app_handle = app.handle().clone();
                    std::thread::spawn(move || {
                        std::thread::sleep(Duration::from_millis(1500));
                        if !widget::started_in_background() {
                            if let Some(win) = app_handle.get_webview_window("main") {
                                if !win.is_visible().unwrap_or(false) {
                                    let _ = win.show();
                                }
                            }
                        }
                    });
                }
            }
            if notice && !effective_bg {
                let app_handle = app.handle().clone();
                std::thread::spawn(move || {
                    std::thread::sleep(Duration::from_millis(250));
                    let _ = widget::raise_main(&app_handle);
                });
            }
            app_essentials::tauri_commands::setup_app_essentials(
                app.handle(),
                app_essentials::AppEssentialsConfig {
                    app_id: "rundock".to_string(),
                    app_name: "Rundock".to_string(),
                    version: env!("CARGO_PKG_VERSION").to_string(),
                    build_id: option_env!("RUNDOCK_BUILD_ID").map(str::to_string),
                    commit_sha: option_env!("RUNDOCK_COMMIT_SHA").map(str::to_string),
                    repo_slug: "dev-centr/rundock".to_string(),
                    feed_url: None,
                    toolkit: "Tauri v2 / SolidJS".to_string(),
                    winget_id: Some("DevCentr.Rundock".to_string()),
                    ms_store_url: None,
                    homebrew_cask: Some("rundock".to_string()),
                    logs_dir: None,
                    config_dir: None,
                    data_dir: None,
                    executable_path: None,
                    daemon_status_provider: Some(std::sync::Arc::new(|| {
                        let addr = std::net::SocketAddr::from(([127, 0, 0, 1], port()));
                        if std::net::TcpStream::connect_timeout(&addr, Duration::from_millis(150)).is_ok() {
                            format!("listening on 127.0.0.1:{}", port())
                        } else {
                            "stopped".to_string()
                        }
                    })),
                    extra_fields_provider: None,
                    on_before_apply_update: Some(std::sync::Arc::new(|| {
                        let _ = api_blocking("POST", "/v1/engine/shutdown", None);
                    })),
                    on_request_quit: None,
                    quiet_installer_args: vec![],
                    relaunch_after_install: true,
                },
            );
            Ok(())
        })
        .on_window_event(|window, event| {
            if let tauri::WindowEvent::CloseRequested { api, .. } = event {
                if window.label() == "main" && !widget::allow_exit() {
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
            set_zoom,
            set_window_bg,
            show_main_ready,
            window_minimize,
            window_is_maximized,
            window_toggle_maximize,
            window_hide,
            window_start_dragging,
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
            tools::extract_exe_icon,
            tools::send_agent_bus_prompt,
            tools::open_harness_chat,
            widget::started_in_background,
            widget::is_fullscreen_active,
            widget::set_widget_presence,
            widget::notify_service,
            widget::autostart_status,
            widget::set_autostart,
            widget::surface_notice,
            widget::get_pending_toast,
            widget::show_toast_notice,
            widget::dismiss_toast_notice,
            widget::activate_toast_target,
            widget::quit_app,
            client_identity,
            themes::save_theme_file,
            themes::open_theme_file,
            themes::publish_theme_discussion,
            app_essentials::tauri_commands::app_essentials_get_snapshot,
            app_essentials::tauri_commands::app_essentials_check_for_updates,
            app_essentials::tauri_commands::app_essentials_install_update,
            app_essentials::tauri_commands::app_essentials_set_auto_check,
            app_essentials::tauri_commands::app_essentials_set_verbose_logging,
            app_essentials::tauri_commands::app_essentials_copy_debug_info,
            app_essentials::tauri_commands::app_essentials_export_debug_dump,
            app_essentials::tauri_commands::app_essentials_open_log_file,
            app_essentials::tauri_commands::app_essentials_open_logs_folder,
            app_essentials::tauri_commands::app_essentials_read_log_tail,
            app_essentials::tauri_commands::app_essentials_log_client_event,
        ])
        .run(tauri::generate_context!())
        .expect("error while running Rundock");
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extracts_html_link_icon_both_attr_orders() {
        let html1 = r#"<html><head><link rel="icon" type="image/svg+xml" href="/brand/mark.svg"></head></html>"#;
        assert_eq!(extract_html_icon_href(html1).as_deref(), Some("/brand/mark.svg"));

        let html2 = r#"<html><head><link href='/assets/logo.png' rel='shortcut icon' /></head></html>"#;
        assert_eq!(extract_html_icon_href(html2).as_deref(), Some("/assets/logo.png"));
    }

    #[test]
    fn resolves_local_project_favicon_and_worktree_fallback() {
        let root = std::env::temp_dir().join(format!("rundock-icon-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let sub = root.join("packages").join("api");
        std::fs::create_dir_all(root.join("public")).unwrap();
        std::fs::create_dir_all(&sub).unwrap();
        std::fs::write(root.join("public").join("favicon.svg"), "<svg></svg>").unwrap();

        let cwd_str = sub.to_string_lossy().into_owned();
        let wt_str = root.to_string_lossy().into_owned();

        // Explicit relative icon declared at worktree root resolves even when cwd is a subfolder.
        let explicit = resolve_icon("public/favicon.svg", &cwd_str, Some(&wt_str), "", false);
        assert!(explicit.as_deref().unwrap_or("").starts_with("data:image/svg+xml;base64,"));

        // Empty icon with non-live or non-HTTP service falls back to public/favicon.svg in worktree.
        let fallback = resolve_icon("", &cwd_str, Some(&wt_str), "http://localhost:1/", false);
        assert!(fallback.as_deref().unwrap_or("").starts_with("data:image/svg+xml;base64,"));

        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn skips_opaque_bg_sync_for_toast_window() {
        assert!(!should_sync_opaque_window_bg("toast"));
        assert!(should_sync_opaque_window_bg("main"));
    }
}
