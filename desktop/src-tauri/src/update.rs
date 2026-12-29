//! Windows update path from the desktop product essentials.
//!
//! Stable feed: the `latest.json` asset on GitHub Releases
//! (`.../releases/latest/download/latest.json`). Check and download run in
//! this process. Apply is a one-shot helper that waits until this process
//! has exited, then runs the NSIS setup. Winget and per-machine installs
//! are not replaced in place.

use std::fs::{self, File};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde::Deserialize;
use serde::Serialize;
use sha2::{Digest, Sha256};

const FEED_URL: &str = "https://github.com/dev-centr/rundock/releases/latest/download/latest.json";

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateStatus {
    pub policy: String,
    pub install_channel: String,
    pub current_version: String,
    pub latest_version: Option<String>,
    pub notes_url: Option<String>,
    pub mandatory: bool,
    pub update_available: bool,
    pub can_apply: bool,
    pub message: String,
    pub feed_url: String,
}

#[derive(Debug, Deserialize)]
struct Feed {
    version: String,
    #[serde(default = "default_channel")]
    channel: String,
    #[serde(default, rename = "minOs")]
    #[allow(dead_code)]
    min_os: Option<String>,
    #[serde(default)]
    notes: Option<String>,
    #[serde(default)]
    mandatory: bool,
    #[serde(default)]
    artifacts: Vec<Artifact>,
}

fn default_channel() -> String {
    "stable".into()
}

#[derive(Debug, Deserialize, Clone)]
struct Artifact {
    os: String,
    arch: String,
    url: String,
    sha256: String,
    #[serde(default)]
    kind: String,
}

fn updates_disabled() -> bool {
    for key in ["RUNDOCK_UPDATE_POLICY", "UpdatePolicy"] {
        if let Ok(v) = std::env::var(key) {
            if v.eq_ignore_ascii_case("disabled") {
                return true;
            }
        }
    }
    false
}

fn current_exe() -> PathBuf {
    std::env::current_exe().unwrap_or_default()
}

fn install_channel(exe: &Path) -> &'static str {
    let norm = exe.to_string_lossy().replace('/', "\\").to_ascii_lowercase();
    if norm.contains("\\src-tauri\\target\\") {
        return "dev";
    }
    if norm.contains("\\winget\\") {
        return "winget";
    }
    if norm.contains("\\program files\\") || norm.contains("\\program files (x86)\\") {
        return "machine";
    }
    "direct"
}

fn parse_version(raw: &str) -> Option<(u64, u64, u64)> {
    let trimmed = raw.trim().trim_start_matches('v');
    let mut parts = trimmed.split('.');
    let major = parts.next()?.split(['-', '+']).next()?.parse().ok()?;
    let minor = parts.next()?.split(['-', '+']).next()?.parse().ok()?;
    let patch = parts.next()?.split(['-', '+']).next()?.parse().ok()?;
    Some((major, minor, patch))
}

fn is_newer(latest: &str, current: &str) -> bool {
    match (parse_version(latest), parse_version(current)) {
        (Some(l), Some(c)) => l > c,
        _ => false,
    }
}

fn artifact_url_ok(url: &str) -> bool {
    let lower = url.to_ascii_lowercase();
    lower.starts_with("https://github.com/dev-centr/rundock/releases/download/v")
        && lower.contains("_x64-setup.exe")
        && !url.contains("..")
        && !url.contains('\\')
}

fn pick_windows_nsis(feed: &Feed) -> Option<&Artifact> {
    feed.artifacts.iter().find(|a| {
        a.os.eq_ignore_ascii_case("windows")
            && (a.arch.eq_ignore_ascii_case("x64") || a.arch.eq_ignore_ascii_case("amd64"))
            && (a.kind.eq_ignore_ascii_case("nsis") || a.url.to_ascii_lowercase().contains("_x64-setup.exe"))
            && artifact_url_ok(&a.url)
            && !a.sha256.trim().is_empty()
    })
}

fn update_agent(read: Duration) -> ureq::Agent {
    ureq::AgentBuilder::new()
        .timeout_connect(Duration::from_secs(10))
        .timeout_read(read)
        .build()
}

fn fetch_feed() -> Result<Feed, String> {
    let resp = update_agent(Duration::from_secs(30))
        .get(FEED_URL)
        .set("Accept", "application/json")
        .set("User-Agent", &format!("rundock-desktop/{}", env!("CARGO_PKG_VERSION")))
        .call()
        .map_err(|e| format!("Could not reach the update feed ({e})."))?;
    resp.into_json::<Feed>()
        .map_err(|e| format!("The update feed was not valid ({e})."))
}

fn status_from(feed: Option<&Feed>, fetch_error: Option<&str>) -> UpdateStatus {
    let current = env!("CARGO_PKG_VERSION").to_string();
    let channel = install_channel(&current_exe());
    if updates_disabled() {
        return UpdateStatus {
            policy: "disabled".into(),
            install_channel: channel.into(),
            current_version: current,
            latest_version: None,
            notes_url: None,
            mandatory: false,
            update_available: false,
            can_apply: false,
            message: "Updates disabled by policy.".into(),
            feed_url: FEED_URL.into(),
        };
    }
    let Some(feed) = feed else {
        return UpdateStatus {
            policy: "enabled".into(),
            install_channel: channel.into(),
            current_version: current,
            latest_version: None,
            notes_url: None,
            mandatory: false,
            update_available: false,
            can_apply: false,
            message: fetch_error.unwrap_or("Could not check for updates.").to_string(),
            feed_url: FEED_URL.into(),
        };
    };

    let newer = is_newer(&feed.version, &current);
    let artifact = pick_windows_nsis(feed);
    let mut message = if newer {
        format!("Update {} is available.", feed.version)
    } else {
        format!("Up to date ({current}, {}).", feed.channel)
    };
    if newer && feed.mandatory {
        message.push_str(" This update is required.");
    }
    match channel {
        "winget" if newer => {
            message = format!("Update {} is available. Updates arrive via winget upgrade DevCentr.Rundock.", feed.version);
        }
        "machine" if newer => {
            message = format!(
                "Update {} is available. A per-machine install updates via winget upgrade DevCentr.Rundock.",
                feed.version
            );
        }
        "dev" if newer => {
            message = format!("Update {} is available. This build is not an installed copy, so it will not replace itself.", feed.version);
        }
        _ => {}
    }
    #[cfg(not(windows))]
    if newer {
        message = format!("Update {} is available. This build applies Windows installers only.", feed.version);
    }

    let can_apply = cfg!(windows) && channel == "direct" && newer && artifact.is_some();
    UpdateStatus {
        policy: "enabled".into(),
        install_channel: channel.into(),
        current_version: current,
        latest_version: Some(feed.version.clone()),
        notes_url: feed.notes.clone(),
        mandatory: feed.mandatory,
        update_available: newer,
        can_apply,
        message,
        feed_url: FEED_URL.into(),
    }
}

fn check_blocking() -> UpdateStatus {
    if updates_disabled() {
        return status_from(None, None);
    }
    match fetch_feed() {
        Ok(feed) => status_from(Some(&feed), None),
        Err(e) => status_from(None, Some(&e)),
    }
}

fn to_hex(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut s = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        s.push(HEX[(b >> 4) as usize] as char);
        s.push(HEX[(b & 0xf) as usize] as char);
    }
    s
}

fn download_verified(artifact: &Artifact, dest: &Path) -> Result<(), String> {
    if dest.is_file() {
        if let Ok(existing) = fs::read(dest) {
            if hash_bytes(&existing) == artifact.sha256.trim().to_ascii_lowercase() {
                return Ok(());
            }
        }
    }
    if let Some(parent) = dest.parent() {
        fs::create_dir_all(parent).map_err(|e| format!("Could not create the update folder ({e})."))?;
    }
    let resp = update_agent(Duration::from_secs(180))
        .get(&artifact.url)
        .set("User-Agent", &format!("rundock-desktop/{}", env!("CARGO_PKG_VERSION")))
        .call()
        .map_err(|e| format!("Could not download the installer ({e})."))?;
    let mut reader = resp.into_reader();
    let mut file = File::create(dest).map_err(|e| format!("Could not save the installer ({e})."))?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = reader
            .read(&mut buf)
            .map_err(|e| format!("The installer download stopped ({e})."))?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
        file.write_all(&buf[..n])
            .map_err(|e| format!("Could not write the installer ({e})."))?;
    }
    file.flush().ok();
    let got = to_hex(hasher.finalize().as_slice());
    if got != artifact.sha256.trim().to_ascii_lowercase() {
        let _ = fs::remove_file(dest);
        return Err("The installer hash does not match the update feed.".into());
    }
    Ok(())
}

fn hash_bytes(bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    to_hex(hasher.finalize().as_slice())
}

#[cfg(windows)]
fn relaunch_hint(current: &Path) -> PathBuf {
    let norm = current.to_string_lossy().replace('/', "\\").to_ascii_lowercase();
    if (norm.ends_with("\\rundock-desktop.exe") || norm.ends_with("\\rundock.exe"))
        && !norm.contains("\\src-tauri\\target\\")
    {
        return current.to_path_buf();
    }
    if let Ok(local) = std::env::var("LOCALAPPDATA") {
        return PathBuf::from(local).join("Rundock").join("rundock-desktop.exe");
    }
    current.to_path_buf()
}

#[cfg(windows)]
fn write_oneshot(dir: &Path, installer: &Path, relaunch: &Path) -> Result<PathBuf, String> {
    let pending = dir.join("pending.json");
    let pending_body = format!(
        "{{\n  \"installer\": \"{}\",\n  \"relaunch\": \"{}\",\n  \"pid\": {}\n}}\n",
        installer.display().to_string().replace('\\', "\\\\").replace('"', "\\\""),
        relaunch.display().to_string().replace('\\', "\\\\").replace('"', "\\\""),
        std::process::id()
    );
    fs::write(&pending, pending_body).map_err(|e| format!("Could not write the update-pending flag ({e})."))?;

    let script = dir.join("apply-once.ps1");
    let body = r#"$ErrorActionPreference = 'Stop'
$targetPid = [int]$env:RUNDOCK_UPDATE_PID
$installer = $env:RUNDOCK_UPDATE_INSTALLER
$relaunch = $env:RUNDOCK_UPDATE_RELAUNCH
$log = Join-Path (Split-Path -Parent $installer) 'apply-once.log'
function Log([string]$m) { Add-Content -LiteralPath $log -Value ((Get-Date -Format o) + ' ' + $m) }
Log "waiting for $targetPid"
$deadline = (Get-Date).AddMinutes(3)
while ((Get-Process -Id $targetPid -ErrorAction SilentlyContinue) -and ((Get-Date) -lt $deadline)) {
  Start-Sleep -Milliseconds 300
}
if (Get-Process -Id $targetPid -ErrorAction SilentlyContinue) {
  Log 'pid still running'
  exit 3
}
Log "install $installer"
$p = Start-Process -FilePath $installer -ArgumentList '/S' -Wait -PassThru
Log "installer exit $($p.ExitCode)"
if ($p.ExitCode -ne 0) { exit $p.ExitCode }
$candidates = @($relaunch)
if ($env:LOCALAPPDATA) {
  $candidates += (Join-Path $env:LOCALAPPDATA 'Rundock\rundock-desktop.exe')
  $candidates += (Join-Path $env:LOCALAPPDATA 'org.devcentr.rundock\rundock-desktop.exe')
  $candidates += (Join-Path $env:LOCALAPPDATA 'Rundock\Rundock.exe')
  $candidates += (Join-Path $env:LOCALAPPDATA 'org.devcentr.rundock\Rundock.exe')
}
foreach ($c in $candidates) {
  if ($c -and (Test-Path -LiteralPath $c)) {
    Log "relaunch $c"
    Start-Process -FilePath $c | Out-Null
    exit 0
  }
}
Log 'relaunch target missing'
exit 4
"#;
    fs::write(&script, body.replace("\r\n", "\n")).map_err(|e| format!("Could not write the one-shot updater ({e})."))?;
    Ok(script)
}

#[cfg(windows)]
fn spawn_oneshot(script: &Path, installer: &Path, relaunch: &Path) -> Result<(), String> {
    use std::os::windows::process::CommandExt;
    use std::process::Command;
    const CREATE_NO_WINDOW: u32 = 0x08000000;
    const CREATE_NEW_PROCESS_GROUP: u32 = 0x00000200;
    const CREATE_BREAKAWAY_FROM_JOB: u32 = 0x01000000;

    let mut cmd = Command::new("powershell.exe");
    cmd.args(["-NoProfile", "-ExecutionPolicy", "Bypass", "-File"])
        .arg(script)
        .env("RUNDOCK_UPDATE_PID", std::process::id().to_string())
        .env("RUNDOCK_UPDATE_INSTALLER", installer)
        .env("RUNDOCK_UPDATE_RELAUNCH", relaunch)
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null());
    let spawned = cmd
        .creation_flags(CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP | CREATE_BREAKAWAY_FROM_JOB)
        .spawn();
    if spawned.is_ok() {
        return Ok(());
    }
    cmd.creation_flags(CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP)
        .spawn()
        .map(|_| ())
        .map_err(|e| format!("Could not start the one-shot updater ({e})."))
}

fn prepare_apply() -> Result<(), String> {
    let status = check_blocking();
    if !status.can_apply {
        return Err(status.message);
    }
    #[cfg(not(windows))]
    {
        return Err("This build applies Windows installers only.".into());
    }
    #[cfg(windows)]
    {
        let feed = fetch_feed()?;
        let artifact = pick_windows_nsis(&feed)
            .cloned()
            .ok_or_else(|| "The update feed has no Windows installer.".to_string())?;
        let dir = std::env::temp_dir().join("rundock-update").join(&feed.version);
        fs::create_dir_all(&dir).map_err(|e| format!("Could not create the update folder ({e})."))?;
        let installer = dir.join("Rundock-setup.exe");
        download_verified(&artifact, &installer)?;
        let relaunch = relaunch_hint(&current_exe());
        let script = write_oneshot(&dir, &installer, &relaunch)?;
        let _ = crate::api_blocking("POST", "/v1/engine/shutdown", Some(serde_json::json!({ "stopCards": false })));
        spawn_oneshot(&script, &installer, &relaunch)?;
        Ok(())
    }
}

#[tauri::command]
pub async fn update_check() -> Result<UpdateStatus, String> {
    tauri::async_runtime::spawn_blocking(check_blocking)
        .await
        .map_err(|e| e.to_string())
}

#[tauri::command]
pub async fn update_apply(app: tauri::AppHandle) -> Result<(), String> {
    tauri::async_runtime::spawn_blocking(prepare_apply)
        .await
        .map_err(|e| e.to_string())??;
    crate::widget::quit_app(app).await;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn newer_version_is_numeric() {
        assert!(is_newer("0.1.4", "0.1.3"));
        assert!(!is_newer("0.1.3", "0.1.3"));
        assert!(!is_newer("0.1.3", "0.1.4"));
        assert!(is_newer("v0.2.0", "0.1.9"));
    }

    #[test]
    fn artifact_url_stays_on_the_rundock_release() {
        assert!(artifact_url_ok(
            "https://github.com/dev-centr/rundock/releases/download/v0.1.4/Rundock_0.1.4_x64-setup.exe"
        ));
        assert!(!artifact_url_ok("https://example.com/Rundock_0.1.4_x64-setup.exe"));
        assert!(!artifact_url_ok(
            "https://github.com/dev-centr/rundock/releases/download/v0.1.4/../other.exe"
        ));
    }

    #[cfg(windows)]
    #[test]
    fn relaunch_hint_uses_rundock_desktop_exe() {
        let installed = PathBuf::from(r"C:\Users\me\AppData\Local\Rundock\rundock-desktop.exe");
        assert_eq!(relaunch_hint(&installed), installed);

        let dev = PathBuf::from(r"Z:\code\rundock\desktop\src-tauri\target\release\rundock-desktop.exe");
        let hint = relaunch_hint(&dev);
        assert!(hint.to_string_lossy().to_ascii_lowercase().ends_with(r"rundock\rundock-desktop.exe"));
        assert!(!hint.to_string_lossy().to_ascii_lowercase().contains(r"\src-tauri\target\"));
    }

    #[test]
    fn parses_app_essentials_feed_and_picks_nsis() {
        let raw = r#"{
            "schema": "devcentr/update-feed/1",
            "app": "rundock",
            "version": "99.0.0",
            "channel": "stable",
            "minOs": "10.0.17763",
            "notes": "https://github.com/dev-centr/rundock/releases/tag/v99.0.0",
            "releaseNotesUrl": "https://github.com/dev-centr/rundock/releases/tag/v99.0.0",
            "mandatory": false,
            "artifacts": [
                {
                    "os": "windows",
                    "arch": "x64",
                    "kind": "nsis",
                    "name": "Rundock_99.0.0_x64-setup.exe",
                    "url": "https://github.com/dev-centr/rundock/releases/download/v99.0.0/Rundock_99.0.0_x64-setup.exe",
                    "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
                    "size": 12345678
                }
            ]
        }"#;
        let feed: Feed = serde_json::from_str(raw).expect("feed parses");
        assert!(pick_windows_nsis(&feed).is_some());

        let newer = status_from(Some(&feed), None);
        assert!(newer.update_available);
        assert_eq!(newer.latest_version.as_deref(), Some("99.0.0"));

        let same_feed = Feed {
            version: env!("CARGO_PKG_VERSION").to_string(),
            channel: "stable".into(),
            min_os: None,
            notes: None,
            mandatory: false,
            artifacts: vec![],
        };
        let same = status_from(Some(&same_feed), None);
        assert!(!same.update_available);
    }
}
