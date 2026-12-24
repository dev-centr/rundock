//! "Open in DevCentr": detect DevCentr, open a repo in it, or help install it.
//!
//! Detection checks the `devcentr://` URL protocol, `devcentr` on PATH, the
//! usual install folders, and the Windows uninstall registry. Install uses the
//! platform's package manager when the package is published there, and
//! otherwise points to the Download page. (When the Platonic protocol's
//! platform descriptor lands, install resolution should come from it instead.)

use std::path::PathBuf;
use std::process::{Command, Stdio};

use serde::Serialize;
use tauri::AppHandle;
use tauri_plugin_opener::OpenerExt;

pub const DOWNLOAD_URL: &str = "https://devcentr.org/download";
pub const WINGET_ID: &str = "DevCentr.DevCentr";
pub const BREW_CASK: &str = "devcentr";

#[derive(Serialize)]
pub struct DevCentrStatus {
    installed: bool,
    path: Option<String>,
    protocol: bool,
}

#[derive(Serialize)]
pub struct InstallResult {
    method: String,
    started: bool,
    command: Option<String>,
    message: String,
    url: String,
}

fn on_path(names: &[&str]) -> Option<PathBuf> {
    let path = std::env::var_os("PATH")?;
    for dir in std::env::split_paths(&path) {
        for n in names {
            let p = dir.join(n);
            if p.is_file() {
                return Some(p);
            }
        }
    }
    None
}

#[cfg(windows)]
fn has_protocol() -> bool {
    use winreg::enums::{HKEY_CLASSES_ROOT, HKEY_CURRENT_USER};
    use winreg::RegKey;
    RegKey::predef(HKEY_CURRENT_USER).open_subkey(r"Software\Classes\devcentr\shell\open\command").is_ok()
        || RegKey::predef(HKEY_CLASSES_ROOT).open_subkey(r"devcentr\shell\open\command").is_ok()
}

#[cfg(not(windows))]
fn has_protocol() -> bool {
    false
}

#[cfg(windows)]
fn find_installed() -> Option<PathBuf> {
    use winreg::enums::{HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE};
    use winreg::RegKey;

    if let Some(p) = on_path(&["DevHome.exe", "devhome.exe", "devcentr.exe", "DevCentr.exe"]) {
        return Some(p);
    }
    let env = |k: &str| std::env::var(k).ok().map(PathBuf::from);
    let mut dirs: Vec<PathBuf> = Vec::new();
    if let Some(l) = env("LOCALAPPDATA") {
        dirs.push(l.join("Programs").join("DevCentr"));
        dirs.push(l.join("DevCentr").join("app"));
        dirs.push(l.join("DevCentr"));
    }
    for k in ["ProgramFiles", "ProgramFiles(x86)"] {
        if let Some(p) = env(k) {
            dirs.push(p.join("DevCentr"));
        }
    }
    for d in &dirs {
        for n in ["DevHome.exe", "devhome.exe", "DevCentr.exe", "devcentr.exe"] {
            let p = d.join(n);
            if p.is_file() {
                return Some(p);
            }
        }
    }
    let roots = [
        (HKEY_CURRENT_USER, r"Software\Microsoft\Windows\CurrentVersion\Uninstall"),
        (HKEY_LOCAL_MACHINE, r"Software\Microsoft\Windows\CurrentVersion\Uninstall"),
        (HKEY_LOCAL_MACHINE, r"Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall"),
    ];
    for (hive, sub) in roots {
        let Ok(key) = RegKey::predef(hive).open_subkey(sub) else { continue };
        for name in key.enum_keys().flatten() {
            let Ok(app) = key.open_subkey(&name) else { continue };
            let display: String = app.get_value("DisplayName").unwrap_or_default();
            let d = display.to_ascii_lowercase();
            if !(d == "devcentr" || d.starts_with("devcentr ")) {
                continue;
            }
            let icon: String = app.get_value("DisplayIcon").unwrap_or_default();
            let icon = icon.split(',').next().unwrap_or("").trim_matches('"').to_string();
            if icon.to_ascii_lowercase().ends_with(".exe") && PathBuf::from(&icon).is_file() {
                return Some(PathBuf::from(icon));
            }
            let loc: String = app.get_value("InstallLocation").unwrap_or_default();
            for n in ["DevHome.exe", "devhome.exe", "DevCentr.exe", "devcentr.exe"] {
                let p = PathBuf::from(&loc).join(n);
                if !loc.is_empty() && p.is_file() {
                    return Some(p);
                }
            }
        }
    }
    None
}

#[cfg(not(windows))]
fn find_installed() -> Option<PathBuf> {
    if let Some(p) = on_path(&["devhome", "DevHome", "devcentr", "DevCentr"]) {
        return Some(p);
    }
    let mac = PathBuf::from("/Applications/DevCentr.app/Contents/MacOS/DevCentr");
    mac.is_file().then_some(mac)
}

#[tauri::command]
pub fn devcentr_status() -> DevCentrStatus {
    let path = find_installed();
    let protocol = has_protocol();
    DevCentrStatus { installed: path.is_some() || protocol, path: path.map(|p| p.to_string_lossy().into_owned()), protocol }
}

fn pct_encode(s: &str) -> String {
    let mut out = String::new();
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => out.push(b as char),
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}

fn find_router() -> Option<PathBuf> {
    if let Some(inst) = find_installed() {
        if let Some(dir) = inst.parent() {
            let cand = dir.join(if cfg!(windows) { "DevRouter.exe" } else { "devrouter" });
            if cand.is_file() {
                return Some(cand);
            }
        }
    }
    #[cfg(windows)]
    {
        if let Ok(local) = std::env::var("LOCALAPPDATA") {
            let cand = PathBuf::from(local).join("Programs").join("DevCentr").join("DevRouter.exe");
            if cand.is_file() {
                return Some(cand);
            }
        }
    }
    None
}

/// Open a repository folder via the DevCentr Ecosystem App Router (`DevRouter.exe`),
/// falling back to `devcentr://` or `DevHome.exe` if the router is not installed.
#[tauri::command]
pub fn open_in_devcentr(app: AppHandle, path: String) -> Result<(), String> {
    if let Some(router) = find_router() {
        return Command::new(router)
            .args(["--entity", "project", "--id", &path, "--source", "rundock"])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .map(|_| ())
            .map_err(|e| e.to_string());
    }
    if has_protocol() {
        let url = format!("devcentr://open?path={}", pct_encode(&path));
        return app.opener().open_url(url, None::<&str>).map_err(|e| e.to_string());
    }
    let exe = find_installed().ok_or("DevCentr is not installed")?;
    Command::new(exe)
        .arg(&path)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map(|_| ())
        .map_err(|e| e.to_string())
}

fn quiet(cmd: &mut Command) -> &mut Command {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
    }
    cmd.stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null())
}

fn download(message: &str) -> InstallResult {
    InstallResult {
        method: "download".into(),
        started: false,
        command: None,
        message: message.into(),
        url: DOWNLOAD_URL.into(),
    }
}

fn install_blocking() -> InstallResult {
    if cfg!(windows) {
        if on_path(&["winget.exe"]).is_none() {
            return download("winget isn't available on this PC. Download the DevCentr installer from the Download page.");
        }
        let published = quiet(Command::new("winget").args([
            "show",
            "--id",
            WINGET_ID,
            "-e",
            "--accept-source-agreements",
            "--disable-interactivity",
        ]))
        .status()
        .map(|s| s.success())
        .unwrap_or(false);
        if !published {
            return download(&format!(
                "DevCentr isn't published to winget yet (looked for {WINGET_ID}). Grab the installer from the Download page."
            ));
        }
        let cmdline = format!("winget install --id {WINGET_ID} -e --scope user --accept-package-agreements --accept-source-agreements");
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            const CREATE_NEW_CONSOLE: u32 = 0x0000_0010;
            let started = Command::new("winget")
                .args(["install", "--id", WINGET_ID, "-e", "--scope", "user", "--accept-package-agreements", "--accept-source-agreements"])
                .creation_flags(CREATE_NEW_CONSOLE)
                .spawn()
                .is_ok();
            if started {
                return InstallResult {
                    method: "winget".into(),
                    started: true,
                    command: Some(cmdline),
                    message: "Installing DevCentr with winget in a new window. Click Open in DevCentr again when it finishes.".into(),
                    url: DOWNLOAD_URL.into(),
                };
            }
        }
        return download("Could not start winget. Download the DevCentr installer from the Download page.");
    }
    if cfg!(target_os = "macos") {
        if on_path(&["brew"]).is_some() {
            let published = quiet(Command::new("brew").args(["info", "--cask", BREW_CASK])).status().map(|s| s.success()).unwrap_or(false);
            if published {
                let cmdline = format!("brew install --cask {BREW_CASK}");
                let started = Command::new("brew").args(["install", "--cask", BREW_CASK]).spawn().is_ok();
                if started {
                    return InstallResult {
                        method: "brew".into(),
                        started: true,
                        command: Some(cmdline),
                        message: "Installing DevCentr with Homebrew. Click Open in DevCentr again when it finishes.".into(),
                        url: DOWNLOAD_URL.into(),
                    };
                }
            }
        }
        return download("Download DevCentr for macOS from the Download page.");
    }
    download("Rundock doesn't recognise a package manager for this platform yet. Download DevCentr from the Download page.")
}

/// Install DevCentr with the platform's package manager, or point to the Download page.
#[tauri::command]
pub async fn install_devcentr() -> Result<InstallResult, String> {
    tauri::async_runtime::spawn_blocking(install_blocking).await.map_err(|e| e.to_string())
}
