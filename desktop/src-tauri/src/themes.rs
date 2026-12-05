//! Save, open, and publish a named Rundock theme file (light and dark together).

use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use serde_json::{json, Value};
use tauri::Manager;
use tauri_plugin_dialog::DialogExt;

const OWNER: &str = "dev-centr";
const REPO: &str = "rundock";
/// Prefer a Themes category when the repo has one. GitHub's API cannot create
/// categories, so a fresh discussions setup posts under Show and tell.
const CATEGORY_CANDIDATES: &[&str] = &["Themes", "Show and tell", "General"];

fn quiet(cmd: &mut Command) -> &mut Command {
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x0800_0000);
    }
    cmd.stdin(Stdio::null())
}

fn on_path(names: &[&str]) -> Option<PathBuf> {
    let path = std::env::var_os("PATH")?;
    for dir in std::env::split_paths(&path) {
        for name in names {
            let candidate = dir.join(name);
            if candidate.is_file() {
                return Some(candidate);
            }
        }
    }
    None
}

fn find_gh() -> Option<PathBuf> {
    #[cfg(windows)]
    let names: &[&str] = &["gh.exe", "gh"];
    #[cfg(not(windows))]
    let names: &[&str] = &["gh"];
    if let Some(path) = on_path(names) {
        return Some(path);
    }
    #[cfg(windows)]
    if let Ok(program_files) = std::env::var("ProgramFiles") {
        let candidate = PathBuf::from(program_files).join("GitHub CLI").join("gh.exe");
        if candidate.is_file() {
            return Some(candidate);
        }
    }
    None
}

fn safe_file_name(name: &str) -> String {
    let raw = name.trim();
    let known = ["json5", "json", "css", "scss", "xaml", "xml", "swift", "d"];
    let mut ext = "json5";
    let mut stem = raw;
    for candidate in known {
        let suffix = format!(".{candidate}");
        if let Some(prefix) = raw.strip_suffix(&suffix) {
            ext = candidate;
            stem = prefix;
            break;
        }
    }
    let mut out = String::new();
    for c in stem.chars() {
        if c.is_alphanumeric() || c == '-' || c == '_' {
            out.push(c);
        } else if c.is_whitespace() || c == '.' || c == '/' || c == '\\' {
            if !out.ends_with('-') {
                out.push('-');
            }
        }
    }
    let trimmed = out.trim_matches('-');
    let mut base: String = if trimmed.is_empty() { "rundock-theme".into() } else { trimmed.into() };
    if base.chars().count() > 60 {
        base = base.chars().take(60).collect();
        base = base.trim_matches('-').to_string();
    }
    if base.is_empty() {
        base = "rundock-theme".into();
    }
    format!("{base}.{ext}")
}

fn parent_dialog(app: &tauri::AppHandle) -> tauri_plugin_dialog::FileDialogBuilder<tauri::Wry> {
    let builder = app.dialog().file();
    if let Some(window) = app.get_webview_window("main") {
        builder.set_parent(&window)
    } else {
        builder
    }
}

fn write_theme(path: &Path, contents: &str) -> Result<(), String> {
    if contents.len() > 1_000_000 {
        return Err("That theme is too large to write.".into());
    }
    if let Some(dir) = path.parent() {
        if !dir.as_os_str().is_empty() && !dir.is_dir() {
            return Err(format!("{} is not a folder.", dir.display()));
        }
    }
    std::fs::write(path, contents.as_bytes()).map_err(|e| format!("Could not write {}: {e}", path.display()))
}

/// Ask where to save, then write the theme document. `None` when the dialog is cancelled.
#[tauri::command]
pub async fn save_theme_file(app: tauri::AppHandle, suggested_name: String, contents: String) -> Result<Option<String>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let suggested = safe_file_name(&suggested_name);
        let picked = parent_dialog(&app)
            .set_title("Export theme")
            .add_filter("Rundock theme", &["json5", "json"])
            .add_filter("Stylesheet", &["css", "scss", "xaml", "xml", "swift", "d"])
            .set_file_name(&suggested)
            .blocking_save_file();
        let Some(file) = picked else {
            return Ok(None);
        };
        let path = file.into_path().map_err(|e| e.to_string())?;
        write_theme(&path, &contents)?;
        Ok(Some(path.to_string_lossy().into_owned()))
    })
    .await
    .map_err(|e| e.to_string())?
}

/// Ask for a theme file and return its text. `None` when the dialog is cancelled.
#[tauri::command]
pub async fn open_theme_file(app: tauri::AppHandle) -> Result<Option<String>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let picked = parent_dialog(&app)
            .set_title("Import theme")
            .add_filter("Rundock theme", &["json5", "json"])
            .blocking_pick_file();
        let Some(file) = picked else {
            return Ok(None);
        };
        let path = file.into_path().map_err(|e| e.to_string())?;
        let meta = std::fs::metadata(&path).map_err(|e| format!("Could not read {}: {e}", path.display()))?;
        if meta.len() > 1_000_000 {
            return Err("That file is too large to be a theme.".into());
        }
        let text = std::fs::read_to_string(&path).map_err(|e| format!("Could not read {}: {e}", path.display()))?;
        Ok(Some(text))
    })
    .await
    .map_err(|e| e.to_string())?
}

fn gh_api(gh: &Path, args: &[&str]) -> Result<String, String> {
    let output = quiet(&mut Command::new(gh))
        .args(args)
        .output()
        .map_err(|e| format!("Could not run GitHub CLI: {e}"))?;
    let stdout = String::from_utf8_lossy(&output.stdout).trim().to_string();
    if output.status.success() {
        return Ok(stdout);
    }
    let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
    Err(if stderr.is_empty() { stdout } else { stderr })
}

fn gh_graphql(gh: &Path, query: &str, variables: Value) -> Result<Value, String> {
    let file = std::env::temp_dir().join(format!("rundock-theme-gh-{}.json", std::process::id()));
    let payload = json!({ "query": query, "variables": variables });
    std::fs::write(&file, serde_json::to_vec(&payload).map_err(|e| e.to_string())?)
        .map_err(|e| format!("Could not prepare the discussion request ({e})."))?;
    let result = gh_api(gh, &["api", "graphql", "--input", &file.to_string_lossy()]);
    let _ = std::fs::remove_file(&file);
    let stdout = result?;
    let parsed: Value = serde_json::from_str(&stdout).map_err(|e| format!("GitHub returned an unexpected response ({e})."))?;
    if let Some(errors) = parsed.get("errors").and_then(|v| v.as_array()) {
        if let Some(message) = errors.first().and_then(|e| e.get("message")).and_then(|m| m.as_str()) {
            return Err(message.to_string());
        }
    }
    Ok(parsed)
}

fn repository(gh: &Path) -> Result<Value, String> {
    let parsed = gh_graphql(
        gh,
        r#"query($owner:String!, $name:String!) {
          repository(owner:$owner, name:$name) {
            id
            hasDiscussionsEnabled
            discussionCategories(first:30) { nodes { id name } }
          }
        }"#,
        json!({ "owner": OWNER, "name": REPO }),
    )?;
    parsed
        .pointer("/data/repository")
        .cloned()
        .ok_or_else(|| format!("Could not read {OWNER}/{REPO}."))
}

fn category_id(repo: &Value, name: &str) -> Option<String> {
    repo.pointer("/discussionCategories/nodes")?
        .as_array()?
        .iter()
        .find(|node| node.get("name").and_then(|v| v.as_str()) == Some(name))
        .and_then(|node| node.get("id").and_then(|v| v.as_str()).map(str::to_string))
}

fn ensure_discussions(gh: &Path) -> Result<Value, String> {
    let mut repo = repository(gh)?;
    if repo.get("hasDiscussionsEnabled").and_then(|v| v.as_bool()) != Some(true) {
        gh_api(
            gh,
            &["api", "--method", "PATCH", &format!("repos/{OWNER}/{REPO}"), "-F", "has_discussions=true"],
        )?;
        std::thread::sleep(std::time::Duration::from_millis(800));
        repo = repository(gh)?;
        if repo.get("hasDiscussionsEnabled").and_then(|v| v.as_bool()) != Some(true) {
            return Err(format!("Discussions are still off for {OWNER}/{REPO}."));
        }
    }
    Ok(repo)
}

fn pick_category(repo: &Value) -> Result<String, String> {
    for name in CATEGORY_CANDIDATES {
        if let Some(id) = category_id(repo, name) {
            return Ok(id);
        }
    }
    Err(format!(
        "No discussion category named {} on {OWNER}/{REPO}.",
        CATEGORY_CANDIDATES.join(", ")
    ))
}

/// Post the theme to the Rundock GitHub discussions. Returns the discussion URL.
#[tauri::command]
pub async fn publish_theme_discussion(title: String, body: String) -> Result<String, String> {
    tauri::async_runtime::spawn_blocking(move || {
        if body.len() > 100_000 {
            return Err("That theme is too large to publish.".into());
        }
        let gh = find_gh().ok_or("GitHub CLI (gh) is not installed, so this theme could not be published.")?;
        let repo = ensure_discussions(&gh)?;
        let repository_id = repo.get("id").and_then(|v| v.as_str()).ok_or("Missing repository id.")?;
        let category_id = pick_category(&repo)?;
        let clean_title: String = title.chars().filter(|c| *c != '\n' && *c != '\r').take(120).collect();
        let parsed = gh_graphql(
            &gh,
            r#"mutation($repositoryId:ID!, $categoryId:ID!, $title:String!, $body:String!) {
              createDiscussion(input: {
                repositoryId: $repositoryId, categoryId: $categoryId, title: $title, body: $body
              }) { discussion { url } }
            }"#,
            json!({
                "repositoryId": repository_id,
                "categoryId": category_id,
                "title": clean_title.trim(),
                "body": body
            }),
        )?;
        parsed
            .pointer("/data/createDiscussion/discussion/url")
            .and_then(|v| v.as_str())
            .map(str::to_string)
            .ok_or_else(|| "GitHub did not return a discussion link.".into())
    })
    .await
    .map_err(|e| e.to_string())?
}

#[cfg(test)]
mod tests {
    use super::safe_file_name;

    #[test]
    fn theme_file_name_is_a_json5_basename() {
        assert_eq!(safe_file_name("OLED"), "OLED.json5");
        assert_eq!(safe_file_name("My theme"), "My-theme.json5");
        assert_eq!(safe_file_name("../../nope"), "nope.json5");
        assert_eq!(safe_file_name("Leather.css"), "Leather.css");
        assert_eq!(safe_file_name("Leather.xaml"), "Leather.xaml");
    }
}
