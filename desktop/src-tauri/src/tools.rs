//! Local developer tool helpers for Rundock desktop: UniConfig Config Panel
//! launch and Docker container browsing.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Mutex, OnceLock};

use base64::Engine as _;
use serde::Serialize;
use serde_json::Value;
use tauri_plugin_opener::OpenerExt;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ToolStatus {
    pub installed: bool,
    pub path: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DockerContainer {
    pub id: String,
    pub names: String,
    pub image: String,
    pub state: String,
    pub status: String,
    pub ports: String,
    pub compose_project: String,
    pub working_dir: String,
    pub matches_card: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DockerBrowseResult {
    pub installed: bool,
    pub running: bool,
    pub desktop_installed: bool,
    pub error: Option<String>,
    pub containers: Vec<DockerContainer>,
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

fn quiet(cmd: &mut Command) -> &mut Command {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
    }
    cmd.stdin(Stdio::null())
}

fn find_uniconfig() -> Option<PathBuf> {
    #[cfg(windows)]
    let names: &[&str] = &["uniconfig.exe", "UniConfig.exe"];
    #[cfg(not(windows))]
    let names: &[&str] = &["uniconfig"];
    if let Some(p) = on_path(names) {
        return Some(p);
    }
    #[cfg(windows)]
    {
        if let Ok(local) = std::env::var("LOCALAPPDATA") {
            let p = PathBuf::from(local).join("Programs").join("UniConfig").join("uniconfig.exe");
            if p.is_file() {
                return Some(p);
            }
        }
    }
    None
}

#[tauri::command]
pub fn uniconfig_status() -> ToolStatus {
    let path = find_uniconfig();
    ToolStatus {
        installed: path.is_some(),
        path: path.map(|p| p.to_string_lossy().into_owned()),
    }
}

/// Launch UniConfig Config Panel on a settings file.
#[tauri::command]
pub fn open_in_uniconfig(path: String) -> Result<(), String> {
    if path.is_empty() || !Path::new(&path).exists() {
        return Err(format!("{path} does not exist"));
    }
    let exe = find_uniconfig().ok_or("UniConfig is not installed on PATH")?;
    let mut cmd = Command::new(exe);
    quiet(&mut cmd)
        .arg(&path)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map(|_| ())
        .map_err(|e| e.to_string())
}

fn find_docker_cli() -> Option<PathBuf> {
    #[cfg(windows)]
    return on_path(&["docker.exe", "podman.exe"]);
    #[cfg(not(windows))]
    return on_path(&["docker", "podman"]);
}

fn find_docker_desktop() -> Option<PathBuf> {
    #[cfg(windows)]
    {
        for key in ["ProgramFiles", "LOCALAPPDATA"] {
            if let Ok(root) = std::env::var(key) {
                let p = PathBuf::from(root).join("Docker").join("Docker").join("Docker Desktop.exe");
                if p.is_file() {
                    return Some(p);
                }
            }
        }
    }
    #[cfg(target_os = "macos")]
    {
        let p = PathBuf::from("/Applications/Docker.app");
        if p.exists() {
            return Some(p);
        }
    }
    None
}

fn parse_label(labels: &str, wanted: &str) -> String {
    for part in labels.split(',') {
        if let Some((k, v)) = part.split_once('=') {
            if k.trim() == wanted {
                return v.trim().to_string();
            }
        }
    }
    String::new()
}

fn norm_cmp(p: &str) -> String {
    p.replace('\\', "/").trim_end_matches('/').to_ascii_lowercase()
}

fn docker_browse_blocking(cwd: String, worktree: String) -> DockerBrowseResult {
    let desktop_installed = find_docker_desktop().is_some();
    let Some(cli) = find_docker_cli() else {
        return DockerBrowseResult {
            installed: false,
            running: false,
            desktop_installed,
            error: Some("Docker CLI was not found on PATH.".into()),
            containers: Vec::new(),
        };
    };

    let mut cmd = Command::new(&cli);
    let out = quiet(&mut cmd)
        .args(["ps", "-a", "--no-trunc", "--format", "{{json .}}"])
        .output();

    let output = match out {
        Ok(o) => o,
        Err(e) => {
            return DockerBrowseResult {
                installed: true,
                running: false,
                desktop_installed,
                error: Some(format!("Could not run {}: {e}", cli.display())),
                containers: Vec::new(),
            };
        }
    };

    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
        return DockerBrowseResult {
            installed: true,
            running: false,
            desktop_installed,
            error: Some(if stderr.is_empty() {
                "Docker daemon does not appear to be running.".into()
            } else {
                stderr
            }),
            containers: Vec::new(),
        };
    }

    let cwd_norm = norm_cmp(&cwd);
    let wt_norm = norm_cmp(&worktree);
    let cwd_base = Path::new(&cwd)
        .file_name()
        .map(|s| s.to_string_lossy().to_ascii_lowercase())
        .unwrap_or_default();
    let wt_base = Path::new(&worktree)
        .file_name()
        .map(|s| s.to_string_lossy().to_ascii_lowercase())
        .unwrap_or_default();

    let stdout = String::from_utf8_lossy(&output.stdout);
    let mut containers = Vec::new();
    for line in stdout.lines() {
        let line = line.trim();
        if line.is_empty() {
            continue;
        }
        let Ok(v) = serde_json::from_str::<Value>(line) else {
            continue;
        };
        let get = |k: &str| v.get(k).and_then(|x| x.as_str()).unwrap_or("").to_string();
        let labels = get("Labels");
        let compose_project = parse_label(&labels, "com.docker.compose.project");
        let working_dir = parse_label(&labels, "com.docker.compose.project.working_dir");
        let wd_norm = norm_cmp(&working_dir);
        let cp_low = compose_project.to_ascii_lowercase();
        let matches_card = (!wd_norm.is_empty()
            && ((!cwd_norm.is_empty() && (wd_norm == cwd_norm || wd_norm.starts_with(&format!("{cwd_norm}/")) || cwd_norm.starts_with(&format!("{wd_norm}/"))))
                || (!wt_norm.is_empty() && (wd_norm == wt_norm || wd_norm.starts_with(&format!("{wt_norm}/")) || wt_norm.starts_with(&format!("{wd_norm}/"))))))
            || (!cp_low.is_empty() && (cp_low == cwd_base || (!wt_base.is_empty() && cp_low == wt_base)));

        let id = get("ID");
        let short_id = if id.len() > 12 { id[..12].to_string() } else { id };
        containers.push(DockerContainer {
            id: short_id,
            names: get("Names"),
            image: get("Image"),
            state: get("State"),
            status: get("Status"),
            ports: get("Ports"),
            compose_project,
            working_dir,
            matches_card,
        });
    }

    // Matching containers first, then running containers, then alphabetical by name.
    containers.sort_by(|a, b| {
        b.matches_card
            .cmp(&a.matches_card)
            .then_with(|| (b.state == "running").cmp(&(a.state == "running")))
            .then_with(|| a.names.cmp(&b.names))
    });

    DockerBrowseResult {
        installed: true,
        running: true,
        desktop_installed,
        error: None,
        containers,
    }
}

/// Inspect local Docker containers, flagging those tied to this card's directory or compose project.
#[tauri::command]
pub async fn docker_browse(cwd: String, worktree: String) -> Result<DockerBrowseResult, String> {
    tauri::async_runtime::spawn_blocking(move || docker_browse_blocking(cwd, worktree))
        .await
        .map_err(|e| e.to_string())
}

/// Launch Docker Desktop when installed.
#[tauri::command]
pub fn open_docker_desktop() -> Result<(), String> {
    let exe = find_docker_desktop().ok_or("Docker Desktop was not found on this machine.")?;
    #[cfg(target_os = "macos")]
    {
        Command::new("open")
            .arg("-a")
            .arg(exe)
            .spawn()
            .map(|_| ())
            .map_err(|e| e.to_string())
    }
    #[cfg(not(target_os = "macos"))]
    {
        Command::new(exe)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .map(|_| ())
            .map_err(|e| e.to_string())
    }
}

fn crc32(data: &[u8]) -> u32 {
    let mut crc = 0xffff_ffffu32;
    for &b in data {
        crc ^= b as u32;
        for _ in 0..8 {
            let mask = (crc & 1).wrapping_neg();
            crc = (crc >> 1) ^ (0xedb8_8320 & mask);
        }
    }
    !crc
}

fn adler32(data: &[u8]) -> u32 {
    const MOD_ADLER: u32 = 65521;
    let mut a = 1u32;
    let mut b = 0u32;
    for &byte in data {
        a = (a + byte as u32) % MOD_ADLER;
        b = (b + a) % MOD_ADLER;
    }
    (b << 16) | a
}

fn png_chunk(chunk_type: &[u8; 4], data: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(12 + data.len());
    out.extend_from_slice(&(data.len() as u32).to_be_bytes());
    out.extend_from_slice(chunk_type);
    out.extend_from_slice(data);
    let mut crc_buf = Vec::with_capacity(4 + data.len());
    crc_buf.extend_from_slice(chunk_type);
    crc_buf.extend_from_slice(data);
    out.extend_from_slice(&crc32(&crc_buf).to_be_bytes());
    out
}

/// Dependency-free uncompressed zlib/PNG encoder for RGBA icon bitmaps.
fn encode_rgba_png(width: u32, height: u32, rgba: &[u8]) -> Vec<u8> {
    let stride = (width as usize) * 4;
    let mut raw = Vec::with_capacity((stride + 1) * (height as usize));
    for y in 0..(height as usize) {
        raw.push(0); // filter type 0 (None)
        let row_start = y * stride;
        raw.extend_from_slice(&rgba[row_start..row_start + stride]);
    }

    // zlib header (CMF=0x78, FLG=0x01: deflate, 32K window, no dict, fastest)
    let mut zlib = Vec::with_capacity(raw.len() + 64);
    zlib.push(0x78);
    zlib.push(0x01);
    let mut pos = 0usize;
    while pos < raw.len() {
        let chunk_len = (raw.len() - pos).min(65535);
        let is_final = pos + chunk_len == raw.len();
        zlib.push(if is_final { 1 } else { 0 });
        let len16 = chunk_len as u16;
        zlib.extend_from_slice(&len16.to_le_bytes());
        zlib.extend_from_slice(&(!len16).to_le_bytes());
        zlib.extend_from_slice(&raw[pos..pos + chunk_len]);
        pos += chunk_len;
    }
    zlib.extend_from_slice(&adler32(&raw).to_be_bytes());

    let mut png = Vec::with_capacity(zlib.len() + 64);
    png.extend_from_slice(b"\x89PNG\r\n\x1a\n");
    let mut ihdr = Vec::with_capacity(13);
    ihdr.extend_from_slice(&width.to_be_bytes());
    ihdr.extend_from_slice(&height.to_be_bytes());
    ihdr.push(8); // bit depth
    ihdr.push(6); // color type RGBA
    ihdr.push(0); // compression
    ihdr.push(0); // filter
    ihdr.push(0); // interlace
    png.extend_from_slice(&png_chunk(b"IHDR", &ihdr));
    png.extend_from_slice(&png_chunk(b"IDAT", &zlib));
    png.extend_from_slice(&png_chunk(b"IEND", &[]));
    png
}

#[cfg(windows)]
#[allow(non_snake_case, non_camel_case_types)]
fn extract_exe_icon_win(exe_path: &str) -> Option<String> {
    use std::ffi::c_void;
    use std::os::windows::ffi::OsStrExt;

    type HWND = *mut c_void;
    type HDC = *mut c_void;
    type HICON = *mut c_void;
    type HBITMAP = *mut c_void;
    type HGDIOBJ = *mut c_void;

    #[repr(C)]
    struct SHFILEINFOW {
        hIcon: HICON,
        iIcon: i32,
        dwAttributes: u32,
        szDisplayName: [u16; 260],
        szTypeName: [u16; 80],
    }

    #[repr(C)]
    struct ICONINFO {
        fIcon: i32,
        xHotspot: u32,
        yHotspot: u32,
        hbmMask: HBITMAP,
        hbmColor: HBITMAP,
    }

    #[repr(C)]
    struct BITMAP {
        bmType: i32,
        bmWidth: i32,
        bmHeight: i32,
        bmWidthBytes: i32,
        bmPlanes: u16,
        bmBitsPixel: u16,
        bmBits: *mut c_void,
    }

    #[repr(C)]
    struct BITMAPINFOHEADER {
        biSize: u32,
        biWidth: i32,
        biHeight: i32,
        biPlanes: u16,
        biBitCount: u16,
        biCompression: u32,
        biSizeImage: u32,
        biXPelsPerMeter: i32,
        biYPelsPerMeter: i32,
        biClrUsed: u32,
        biClrImportant: u32,
    }

    #[link(name = "shell32")]
    extern "system" {
        fn SHGetFileInfoW(
            pszPath: *const u16,
            dwFileAttributes: u32,
            psfi: *mut SHFILEINFOW,
            cbFileInfo: u32,
            uFlags: u32,
        ) -> usize;
    }

    #[link(name = "user32")]
    extern "system" {
        fn GetIconInfo(hIcon: HICON, piconinfo: *mut ICONINFO) -> i32;
        fn DestroyIcon(hIcon: HICON) -> i32;
        fn GetDC(hWnd: HWND) -> HDC;
        fn ReleaseDC(hWnd: HWND, hDC: HDC) -> i32;
    }

    #[link(name = "gdi32")]
    extern "system" {
        fn GetObjectW(h: HGDIOBJ, c: i32, pv: *mut c_void) -> i32;
        fn GetDIBits(
            hdc: HDC,
            hbm: HBITMAP,
            start: u32,
            cLines: u32,
            lpvBits: *mut c_void,
            lpbmi: *mut BITMAPINFOHEADER,
            usage: u32,
        ) -> i32;
        fn DeleteObject(ho: HGDIOBJ) -> i32;
    }

    const SHGFI_ICON: u32 = 0x0000_0100;
    const SHGFI_LARGEICON: u32 = 0x0000_0000;
    const BI_RGB: u32 = 0;
    const DIB_RGB_COLORS: u32 = 0;

    let wide: Vec<u16> = std::ffi::OsStr::new(exe_path)
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();

    unsafe {
        let mut sfi: SHFILEINFOW = std::mem::zeroed();
        let ok = SHGetFileInfoW(
            wide.as_ptr(),
            0,
            &mut sfi,
            std::mem::size_of::<SHFILEINFOW>() as u32,
            SHGFI_ICON | SHGFI_LARGEICON,
        );
        if ok == 0 || sfi.hIcon.is_null() {
            return None;
        }
        let hicon = sfi.hIcon;

        let mut info: ICONINFO = std::mem::zeroed();
        let got_info = GetIconInfo(hicon, &mut info);
        if got_info == 0 {
            DestroyIcon(hicon);
            return None;
        }

        let mut result: Option<String> = None;
        if !info.hbmColor.is_null() {
            let mut bm: BITMAP = std::mem::zeroed();
            if GetObjectW(
                info.hbmColor,
                std::mem::size_of::<BITMAP>() as i32,
                &mut bm as *mut _ as *mut c_void,
            ) != 0
                && bm.bmWidth > 0
                && bm.bmHeight > 0
                && bm.bmWidth <= 256
                && bm.bmHeight <= 256
            {
                let width = bm.bmWidth as u32;
                let height = bm.bmHeight as u32;
                let mut bi = BITMAPINFOHEADER {
                    biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: bm.bmWidth,
                    biHeight: -bm.bmHeight, // top-down
                    biPlanes: 1,
                    biBitCount: 32,
                    biCompression: BI_RGB,
                    biSizeImage: 0,
                    biXPelsPerMeter: 0,
                    biYPelsPerMeter: 0,
                    biClrUsed: 0,
                    biClrImportant: 0,
                };
                let mut pixels = vec![0u8; (width as usize) * (height as usize) * 4];
                let hdc = GetDC(std::ptr::null_mut());
                if !hdc.is_null() {
                    let lines = GetDIBits(
                        hdc,
                        info.hbmColor,
                        0,
                        height,
                        pixels.as_mut_ptr() as *mut c_void,
                        &mut bi,
                        DIB_RGB_COLORS,
                    );
                    ReleaseDC(std::ptr::null_mut(), hdc);
                    if lines > 0 {
                        // Convert BGRA -> RGBA and check if alpha channel is entirely zero.
                        let mut any_alpha = false;
                        for px in pixels.chunks_exact_mut(4) {
                            px.swap(0, 2);
                            if px[3] != 0 {
                                any_alpha = true;
                            }
                        }
                        if !any_alpha {
                            for px in pixels.chunks_exact_mut(4) {
                                px[3] = 255;
                            }
                        }
                        let png = encode_rgba_png(width, height, &pixels);
                        let b64 = base64::engine::general_purpose::STANDARD.encode(png);
                        result = Some(format!("data:image/png;base64,{b64}"));
                    }
                }
            }
        }

        if !info.hbmColor.is_null() {
            DeleteObject(info.hbmColor);
        }
        if !info.hbmMask.is_null() {
            DeleteObject(info.hbmMask);
        }
        DestroyIcon(hicon);
        result
    }
}

fn exe_icon_cache() -> &'static Mutex<HashMap<String, Option<String>>> {
    static CACHE: OnceLock<Mutex<HashMap<String, Option<String>>>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

/// Extract an executable's icon as a PNG data URL (cached by path).
#[tauri::command]
pub async fn extract_exe_icon(exe_path: String) -> Option<String> {
    if exe_path.trim().is_empty() {
        return None;
    }
    let key = exe_path.replace('\\', "/").to_ascii_lowercase();
    if let Ok(cache) = exe_icon_cache().lock() {
        if let Some(hit) = cache.get(&key) {
            return hit.clone();
        }
    }
    let path_owned = exe_path.clone();
    let val = tauri::async_runtime::spawn_blocking(move || {
        if !Path::new(&path_owned).exists() {
            return None;
        }
        #[cfg(windows)]
        {
            extract_exe_icon_win(&path_owned)
        }
        #[cfg(not(windows))]
        {
            None
        }
    })
    .await
    .ok()
    .flatten();
    if let Ok(mut cache) = exe_icon_cache().lock() {
        cache.insert(key, val.clone());
    }
    val
}

fn find_agent_bus() -> Option<PathBuf> {
    #[cfg(windows)]
    let names: &[&str] = &["agent-bus.exe", "agent-bus"];
    #[cfg(not(windows))]
    let names: &[&str] = &["agent-bus"];
    if let Some(p) = on_path(names) {
        return Some(p);
    }
    #[cfg(windows)]
    {
        if let Ok(profile) = std::env::var("USERPROFILE") {
            let p = PathBuf::from(profile).join(".local").join("bin").join("agent-bus.exe");
            if p.is_file() {
                return Some(p);
            }
        }
    }
    None
}

fn find_agent_bus_profiles() -> Option<PathBuf> {
    if let Ok(p) = std::env::var("AGENT_BUS_PROFILES") {
        let pb = PathBuf::from(p);
        if pb.is_dir() {
            return Some(pb);
        }
    }
    for env_key in ["CODE_ROOT", "code"] {
        if let Ok(root) = std::env::var(env_key) {
            let pb = PathBuf::from(root)
                .join("github.com")
                .join("dev-centr")
                .join("agent-bus")
                .join("profiles");
            if pb.is_dir() {
                return Some(pb);
            }
        }
    }
    #[cfg(windows)]
    {
        let pb = PathBuf::from(r"Z:\code\github.com\dev-centr\agent-bus\profiles");
        if pb.is_dir() {
            return Some(pb);
        }
    }
    None
}

fn parse_semver_tuple(stem: &str) -> Option<(u32, u32, u32)> {
    let mut parts = stem.split('.');
    let major = parts.next()?.parse::<u32>().ok()?;
    let minor = parts.next().unwrap_or("0").parse::<u32>().ok()?;
    let patch = parts.next().unwrap_or("0").parse::<u32>().ok()?;
    Some((major, minor, patch))
}

fn newest_profile_version(profiles: &Path, app: &str) -> Option<String> {
    let dir = profiles.join(app);
    let entries = std::fs::read_dir(dir).ok()?;
    let mut best: Option<((u32, u32, u32), String)> = None;
    for entry in entries.flatten() {
        let path = entry.path();
        if path.extension().and_then(|e| e.to_str()) != Some("json") {
            continue;
        }
        let Some(stem) = path.file_stem().and_then(|s| s.to_str()) else {
            continue;
        };
        let Some(ver) = parse_semver_tuple(stem) else {
            continue;
        };
        if best.as_ref().map(|(b, _)| ver > *b).unwrap_or(true) {
            best = Some((ver, stem.to_string()));
        }
    }
    best.map(|(_, s)| s)
}

/// Forward a restart prompt to an agent chat via `agent-bus`.
#[tauri::command]
pub async fn send_agent_bus_prompt(
    harness: String,
    chat_id: String,
    prompt: String,
    cwd: Option<String>,
) -> Result<String, String> {
    let h = harness.trim().to_ascii_lowercase();
    let cid = chat_id.trim().to_string();
    if h.is_empty() || cid.is_empty() {
        return Err("Both harness and chat ID are required to send via agent-bus.".into());
    }
    if prompt.trim().is_empty() {
        return Err("Prompt text is empty.".into());
    }
    tauri::async_runtime::spawn_blocking(move || {
        let exe = find_agent_bus().ok_or("agent-bus CLI was not found on PATH or ~/.local/bin.")?;
        let profiles = find_agent_bus_profiles()
            .ok_or("agent-bus profiles directory was not found (set AGENT_BUS_PROFILES).")?;
        let (app, operation) = match h.as_str() {
            "agy" | "antigravity" => ("agy", "prompt-conversation"),
            "cursor" | "cursor-agent" => ("cursor", "prompt-cli-session"),
            "harness" | "devcentr-harness" => ("harness", "prompt-node"),
            other => {
                return Err(format!(
                    "Unsupported harness '{other}' for agent-bus delivery. Copy the prompt manually."
                ));
            }
        };
        let version = newest_profile_version(&profiles, app)
            .ok_or_else(|| format!("No agent-bus profile found for '{app}' under {}.", profiles.display()))?;
        let mut cmd = Command::new(exe);
        quiet(&mut cmd)
            .arg("--profiles")
            .arg(&profiles)
            .arg("submit")
            .arg("--app")
            .arg(app)
            .arg("--version")
            .arg(&version)
            .arg("--operation")
            .arg(operation)
            .arg("--chat-id")
            .arg(&cid)
            .arg("--text")
            .arg(&prompt)
            .arg("--run");
        if let Some(dir) = cwd.as_deref().map(str::trim).filter(|d| !d.is_empty()) {
            cmd.arg("--cwd").arg(dir);
        }
        let out = cmd.output().map_err(|e| format!("Failed to run agent-bus: {e}"))?;
        if !out.status.success() {
            let stderr = String::from_utf8_lossy(&out.stderr).trim().to_string();
            let stdout = String::from_utf8_lossy(&out.stdout).trim().to_string();
            let msg = if !stderr.is_empty() { stderr } else { stdout };
            return Err(if msg.is_empty() {
                format!("agent-bus exited with status {}", out.status)
            } else {
                format!("agent-bus error: {msg}")
            });
        }
        let stdout = String::from_utf8_lossy(&out.stdout).trim().to_string();
        Ok(if stdout.is_empty() {
            format!("Sent prompt to {app}:{cid} via agent-bus.")
        } else {
            format!("Sent prompt to {app}:{cid} via agent-bus ({})", stdout.lines().next().unwrap_or("ok"))
        })
    })
    .await
    .map_err(|e| e.to_string())?
}

/// Deep-link into a coding agent harness chat by URI scheme.
#[tauri::command]
pub fn open_harness_chat(app: tauri::AppHandle, harness: String, chat_id: String) -> Result<(), String> {
    let h = harness.trim().to_ascii_lowercase();
    let cid = chat_id.trim();
    if cid.is_empty() {
        return Err("Chat ID is empty.".into());
    }
    let uri = match h.as_str() {
        "agy" | "antigravity" => format!("antigravity://conversation/{cid}"),
        "cursor" | "cursor-agent" => format!("cursor://chat/{cid}"),
        "harness" | "devcentr-harness" => format!("devcentr-harness://node/{cid}"),
        other => return Err(format!("No deep-link scheme is registered for harness '{other}'.")),
    };
    app.opener()
        .open_url(uri, None::<&str>)
        .map_err(|e| format!("Could not open {h} chat {cid}: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encodes_valid_png_header() {
        let rgba = [255u8, 128, 64, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255];
        let png = encode_rgba_png(2, 2, &rgba);
        assert!(png.starts_with(b"\x89PNG\r\n\x1a\n"));
        assert_eq!(&png[12..16], b"IHDR");
        assert_eq!(u32::from_be_bytes([png[16], png[17], png[18], png[19]]), 2);
        assert_eq!(u32::from_be_bytes([png[20], png[21], png[22], png[23]]), 2);
        assert_eq!(png[24], 8); // 8-bit
        assert_eq!(png[25], 6); // RGBA
        assert!(png.windows(4).any(|w| w == b"IDAT"));
        assert!(png.ends_with(&png_chunk(b"IEND", &[])));
    }

    #[test]
    fn picks_newest_agent_bus_profile_version() {
        let root = std::env::temp_dir().join(format!("rundock-ab-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let app_dir = root.join("cursor");
        std::fs::create_dir_all(&app_dir).unwrap();
        std::fs::write(app_dir.join("3.29.15.json"), "{}").unwrap();
        std::fs::write(app_dir.join("3.33.23.json"), "{}").unwrap();
        std::fs::write(app_dir.join("3.9.2.json"), "{}").unwrap();
        std::fs::write(app_dir.join("notes.txt"), "skip").unwrap();
        assert_eq!(newest_profile_version(&root, "cursor").as_deref(), Some("3.33.23"));
        assert_eq!(newest_profile_version(&root, "missing"), None);
        let _ = std::fs::remove_dir_all(&root);
    }
}
