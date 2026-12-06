//! MCP setup helpers: resolve the `rundock mcp` command for agent configs and
//! run a quick live stdio handshake (`initialize` + `tools/list` + `resources/list`)
//! so the desktop UI can verify the bundled MCP server works on this machine.

use std::io::{BufRead, BufReader, Write};
use std::path::PathBuf;
use std::process::{Command, Stdio};

use serde::Serialize;
use serde_json::Value;
use tauri::AppHandle;

use crate::engine;

const EXE: &str = if cfg!(windows) { "rundock.exe" } else { "rundock" };

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct McpSetupInfo {
    pub command: String,
    pub args: Vec<String>,
    pub on_path: bool,
    pub path_binary: Option<String>,
    pub resolved_binary: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct McpTestResult {
    pub ok: bool,
    pub command: String,
    pub server_name: Option<String>,
    pub server_version: Option<String>,
    pub protocol_version: Option<String>,
    pub tool_count: usize,
    pub resource_count: usize,
    pub tools: Vec<String>,
    pub resources: Vec<String>,
    pub error: Option<String>,
}

fn find_on_path() -> Option<PathBuf> {
    let path = std::env::var_os("PATH")?;
    for dir in std::env::split_paths(&path) {
        let candidate = dir.join(EXE);
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    None
}

fn setup_info_blocking(app: &AppHandle) -> McpSetupInfo {
    let path_bin = find_on_path();
    let resolved = engine::find_engine(app).or_else(|| path_bin.clone());
    let on_path = path_bin.is_some();
    let command = if on_path {
        "rundock".to_string()
    } else if let Some(ref p) = resolved {
        p.to_string_lossy().into_owned()
    } else {
        "rundock".to_string()
    };
    McpSetupInfo {
        command,
        args: vec!["mcp".to_string()],
        on_path,
        path_binary: path_bin.map(|p| p.to_string_lossy().into_owned()),
        resolved_binary: resolved.map(|p| p.to_string_lossy().into_owned()),
    }
}

/// Inspect how `rundock mcp` should be invoked by coding agents on this machine.
#[tauri::command]
pub async fn mcp_setup_info(app: AppHandle) -> Result<McpSetupInfo, String> {
    tauri::async_runtime::spawn_blocking(move || setup_info_blocking(&app))
        .await
        .map_err(|e| e.to_string())
}

fn test_mcp_blocking(app: &AppHandle) -> McpTestResult {
    let info = setup_info_blocking(app);
    let exe = match info.resolved_binary.as_deref() {
        Some(p) => PathBuf::from(p),
        None => {
            return McpTestResult {
                ok: false,
                command: format!("{} mcp", info.command),
                server_name: None,
                server_version: None,
                protocol_version: None,
                tool_count: 0,
                resource_count: 0,
                tools: Vec::new(),
                resources: Vec::new(),
                error: Some("Could not locate the rundock binary to test.".into()),
            };
        }
    };
    let display_cmd = format!("{} mcp", info.command);

    let mut cmd = Command::new(&exe);
    cmd.arg("mcp")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
    }

    let mut child = match cmd.spawn() {
        Ok(c) => c,
        Err(e) => {
            return McpTestResult {
                ok: false,
                command: display_cmd,
                server_name: None,
                server_version: None,
                protocol_version: None,
                tool_count: 0,
                resource_count: 0,
                tools: Vec::new(),
                resources: Vec::new(),
                error: Some(format!("Failed to launch {}: {e}", exe.display())),
            };
        }
    };

    if let Some(mut stdin) = child.stdin.take() {
        let requests = concat!(
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{},\"clientInfo\":{\"name\":\"rundock-desktop\",\"version\":\"",
            env!("CARGO_PKG_VERSION"),
            "\"}}}\n",
            "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n",
            "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}\n",
            "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"resources/list\"}\n"
        );
        let _ = stdin.write_all(requests.as_bytes());
        let _ = stdin.flush();
    }

    let mut server_name = None;
    let mut server_version = None;
    let mut protocol_version = None;
    let mut tools = Vec::new();
    let mut resources = Vec::new();

    if let Some(stdout) = child.stdout.take() {
        let reader = BufReader::new(stdout);
        for line in reader.lines().map_while(Result::ok) {
            let trimmed = line.trim();
            if trimmed.is_empty() {
                continue;
            }
            let Ok(v) = serde_json::from_str::<Value>(trimmed) else {
                continue;
            };
            let id = v.get("id").and_then(|x| x.as_i64());
            let Some(result) = v.get("result") else {
                continue;
            };
            match id {
                Some(1) => {
                    protocol_version = result.get("protocolVersion").and_then(|x| x.as_str()).map(String::from);
                    server_name = result.pointer("/serverInfo/name").and_then(|x| x.as_str()).map(String::from);
                    server_version = result.pointer("/serverInfo/version").and_then(|x| x.as_str()).map(String::from);
                }
                Some(2) => {
                    if let Some(arr) = result.get("tools").and_then(|x| x.as_array()) {
                        for t in arr {
                            if let Some(name) = t.get("name").and_then(|x| x.as_str()) {
                                tools.push(name.to_string());
                            }
                        }
                    }
                }
                Some(3) => {
                    if let Some(arr) = result.get("resources").and_then(|x| x.as_array()) {
                        for r in arr {
                            if let Some(uri) = r.get("uri").and_then(|x| x.as_str()) {
                                resources.push(uri.to_string());
                            }
                        }
                    }
                }
                _ => {}
            }
        }
    }

    let status = child.wait().ok();
    let ok = server_name.is_some() && !tools.is_empty() && status.map(|s| s.success()).unwrap_or(false);
    let error = if ok {
        None
    } else {
        let mut stderr_buf = String::new();
        if let Some(mut se) = child.stderr.take() {
            use std::io::Read;
            let _ = se.read_to_string(&mut stderr_buf);
        }
        let msg = stderr_buf.trim();
        Some(if msg.is_empty() {
            "The bundled rundock binary did not respond to the MCP handshake. Rebuild or update rundock.".into()
        } else {
            msg.to_string()
        })
    };

    McpTestResult {
        ok,
        command: display_cmd,
        server_name,
        server_version,
        protocol_version,
        tool_count: tools.len(),
        resource_count: resources.len(),
        tools,
        resources,
        error,
    }
}

/// Spawn `rundock mcp` headlessly and verify it answers MCP `initialize`, `tools/list`, and `resources/list`.
#[tauri::command]
pub async fn test_mcp_server(app: AppHandle) -> Result<McpTestResult, String> {
    tauri::async_runtime::spawn_blocking(move || test_mcp_blocking(&app))
        .await
        .map_err(|e| e.to_string())
}
