//! Local developer tool helpers for Rundock desktop: UniConfig Config Panel
//! launch and Docker container browsing.

use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use serde::Serialize;
use serde_json::Value;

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
