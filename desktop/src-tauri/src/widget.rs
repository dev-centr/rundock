//! Persistent desktop widget lifecycle (no system tray):
//! - Modulates window visibility and taskbar presence (`set_skip_taskbar`).
//! - Never interrupts fullscreen / presentation apps (`SHQueryUserNotificationState`).
//! - Delivers native Windows toast notifications (registering AUMID in HKCU).
//! - Single-instance wake-up via a named Win32 event so re-launching Rundock
//!   brings back the hidden persistent window instead of spawning a duplicate.
//! - Optional Windows sign-in autostart (`HKCU\...\Run` with `--background`).

use std::sync::atomic::{AtomicBool, Ordering};

use serde::Serialize;
use tauri::{AppHandle, Emitter, Manager};

static ALLOW_EXIT: AtomicBool = AtomicBool::new(false);
static STARTED_IN_BACKGROUND: AtomicBool = AtomicBool::new(false);

pub fn allow_exit() -> bool {
    ALLOW_EXIT.load(Ordering::SeqCst)
}

pub fn set_started_in_background(v: bool) {
    STARTED_IN_BACKGROUND.store(v, Ordering::SeqCst);
}

#[tauri::command]
pub fn started_in_background() -> bool {
    STARTED_IN_BACKGROUND.load(Ordering::SeqCst)
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PresenceResult {
    pub visible: bool,
    pub skip_taskbar: bool,
    pub deferred_fullscreen: bool,
}

#[cfg(windows)]
mod win {
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;
    use std::os::windows::process::CommandExt;
    use std::process::{Command, Stdio};

    use winreg::enums::HKEY_CURRENT_USER;
    use winreg::RegKey;

    const QUNS_BUSY: i32 = 2;
    const QUNS_RUNNING_D3D_FULL_SCREEN: i32 = 3;
    const QUNS_PRESENTATION_MODE: i32 = 4;
    const SW_SHOWNOACTIVATE: i32 = 4;
    const ERROR_ALREADY_EXISTS: u32 = 183;
    const INFINITE: u32 = 0xFFFF_FFFF;
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;

    pub const AUMID: &str = "org.devcentr.rundock";
    const WAKE_EVENT_NAME: &str = "Local\\RundockDesktopWake";

    #[link(name = "shell32")]
    extern "system" {
        fn SHQueryUserNotificationState(pquns: *mut i32) -> i32;
    }

    #[link(name = "user32")]
    extern "system" {
        fn ShowWindow(hwnd: isize, nCmdShow: i32) -> i32;
    }

    #[link(name = "kernel32")]
    extern "system" {
        fn CreateEventW(
            lpEventAttributes: *mut core::ffi::c_void,
            bManualReset: i32,
            bInitialState: i32,
            lpName: *const u16,
        ) -> isize;
        fn SetEvent(hEvent: isize) -> i32;
        fn WaitForSingleObject(hHandle: isize, dwMilliseconds: u32) -> u32;
        fn CloseHandle(hObject: isize) -> i32;
        fn GetLastError() -> u32;
    }

    fn to_wide(s: &str) -> Vec<u16> {
        OsStr::new(s).encode_wide().chain(std::iter::once(0)).collect()
    }

    pub fn is_fullscreen_active() -> bool {
        let mut state: i32 = 0;
        let hr = unsafe { SHQueryUserNotificationState(&mut state) };
        if hr != 0 {
            return false;
        }
        matches!(state, QUNS_BUSY | QUNS_RUNNING_D3D_FULL_SCREEN | QUNS_PRESENTATION_MODE)
    }

    pub fn show_no_activate(hwnd: isize) {
        unsafe {
            ShowWindow(hwnd, SW_SHOWNOACTIVATE);
        }
    }

    /// Acquire the single-instance wake event.
    /// Returns `Some(handle)` if this process is the primary instance, or `None`
    /// if another instance is already running (signaling it when `!background`).
    pub fn acquire_single_instance(background: bool) -> Option<isize> {
        let name = to_wide(WAKE_EVENT_NAME);
        let h = unsafe { CreateEventW(core::ptr::null_mut(), 0, 0, name.as_ptr()) };
        if h == 0 {
            return Some(0);
        }
        let err = unsafe { GetLastError() };
        if err == ERROR_ALREADY_EXISTS {
            if !background {
                unsafe {
                    SetEvent(h);
                }
            }
            unsafe {
                CloseHandle(h);
            }
            return None;
        }
        Some(h)
    }

    pub fn wait_wake_event(handle: isize) -> bool {
        if handle == 0 {
            return false;
        }
        unsafe { WaitForSingleObject(handle, INFINITE) == 0 }
    }

    /// Ensure our AppUserModelID is registered under HKCU so Windows delivers toasts cleanly.
    pub fn ensure_toast_aumid() {
        let hkcu = RegKey::predef(HKEY_CURRENT_USER);
        let subkey = format!("Software\\Classes\\AppUserModelId\\{AUMID}");
        if let Ok((key, _)) = hkcu.create_subkey(&subkey) {
            let _ = key.set_value("DisplayName", &"Rundock");
        }
    }

    fn xml_escape(s: &str) -> String {
        s.replace('&', "&amp;")
            .replace('<', "&lt;")
            .replace('>', "&gt;")
            .replace('"', "&quot;")
            .replace('\'', "&apos;")
    }

    fn ps_single_quote(s: &str) -> String {
        s.replace('\'', "''")
    }

    pub fn show_toast(title: &str, body: &str) -> bool {
        if is_fullscreen_active() {
            return false;
        }
        ensure_toast_aumid();
        let xml = format!(
            "<toast><visual><binding template=\"ToastGeneric\"><text>{}</text><text>{}</text></binding></visual></toast>",
            xml_escape(title),
            xml_escape(body)
        );
        let script = format!(
            "$ErrorActionPreference='SilentlyContinue';\
             [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null;\
             [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null;\
             $doc = New-Object Windows.Data.Xml.Dom.XmlDocument;\
             $doc.LoadXml('{}');\
             $toast = New-Object Windows.UI.Notifications.ToastNotification $doc;\
             [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('{}').Show($toast);",
            ps_single_quote(&xml),
            ps_single_quote(AUMID),
        );
        Command::new("powershell.exe")
            .args(["-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-Command", &script])
            .creation_flags(CREATE_NO_WINDOW)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .is_ok()
    }

    const RUN_KEY: &str = "Software\\Microsoft\\Windows\\CurrentVersion\\Run";
    const RUN_VALUE: &str = "Rundock";

    pub fn autostart_status() -> bool {
        let hkcu = RegKey::predef(HKEY_CURRENT_USER);
        hkcu.open_subkey(RUN_KEY)
            .ok()
            .and_then(|k| k.get_value::<String, _>(RUN_VALUE).ok())
            .map(|v| !v.trim().is_empty())
            .unwrap_or(false)
    }

    pub fn set_autostart(enabled: bool) -> Result<bool, String> {
        let hkcu = RegKey::predef(HKEY_CURRENT_USER);
        let (key, _) = hkcu.create_subkey(RUN_KEY).map_err(|e| e.to_string())?;
        if enabled {
            let exe = std::env::current_exe().map_err(|e| e.to_string())?;
            let val = format!("\"{}\" --background", exe.display());
            key.set_value(RUN_VALUE, &val).map_err(|e| e.to_string())?;
            Ok(true)
        } else {
            let _ = key.delete_value(RUN_VALUE);
            Ok(false)
        }
    }
}

#[cfg(not(windows))]
mod win {
    pub fn is_fullscreen_active() -> bool {
        false
    }
    pub fn acquire_single_instance(_background: bool) -> Option<isize> {
        Some(0)
    }
    pub fn wait_wake_event(_handle: isize) -> bool {
        false
    }
    pub fn ensure_toast_aumid() {}
    pub fn show_toast(_title: &str, _body: &str) -> bool {
        false
    }
    pub fn autostart_status() -> bool {
        false
    }
    pub fn set_autostart(_enabled: bool) -> Result<bool, String> {
        Ok(false)
    }
}

pub fn acquire_single_instance(background: bool) -> Option<isize> {
    win::acquire_single_instance(background)
}

pub fn ensure_toast_aumid() {
    win::ensure_toast_aumid();
}

pub fn start_wake_listener(app: AppHandle, handle: isize) {
    if handle == 0 {
        return;
    }
    std::thread::spawn(move || {
        while win::wait_wake_event(handle) {
            reveal_and_focus(&app);
        }
    });
}

pub fn reveal_and_focus(app: &AppHandle) {
    if let Some(w) = app.get_webview_window("main") {
        let _ = w.set_skip_taskbar(false);
        let _ = w.show();
        let _ = w.unminimize();
        let _ = w.set_focus();
        let _ = app.emit("rundock://revealed", serde_json::json!({ "activated": true }));
    }
}

pub fn hide_to_background(app: &AppHandle) {
    if let Some(w) = app.get_webview_window("main") {
        let _ = w.set_skip_taskbar(true);
        let _ = w.hide();
        let _ = app.emit("rundock://hidden", serde_json::json!({}));
    }
}

#[tauri::command]
pub fn is_fullscreen_active() -> bool {
    win::is_fullscreen_active()
}

/// Show/hide the persistent window and modulate taskbar presence without stealing
/// focus or interrupting fullscreen apps when `activate == false`.
#[tauri::command]
pub fn set_widget_presence(
    app: AppHandle,
    visible: bool,
    skip_taskbar: bool,
    activate: bool,
) -> Result<PresenceResult, String> {
    let Some(w) = app.get_webview_window("main") else {
        return Err("main window not found".into());
    };
    if visible {
        if !activate && win::is_fullscreen_active() {
            return Ok(PresenceResult {
                visible: false,
                skip_taskbar: true,
                deferred_fullscreen: true,
            });
        }
        let _ = w.set_skip_taskbar(skip_taskbar);
        #[cfg(windows)]
        {
            if !activate {
                if let Ok(hwnd) = w.hwnd() {
                    win::show_no_activate(hwnd.0 as isize);
                    return Ok(PresenceResult {
                        visible: true,
                        skip_taskbar,
                        deferred_fullscreen: false,
                    });
                }
            }
        }
        let _ = w.show();
        if activate {
            let _ = w.unminimize();
            let _ = w.set_focus();
        }
        Ok(PresenceResult {
            visible: true,
            skip_taskbar,
            deferred_fullscreen: false,
        })
    } else {
        let _ = w.set_skip_taskbar(skip_taskbar);
        let _ = w.hide();
        Ok(PresenceResult {
            visible: false,
            skip_taskbar,
            deferred_fullscreen: false,
        })
    }
}

/// Show a native desktop toast notification unless a fullscreen app is active.
#[tauri::command]
pub async fn notify_service(title: String, body: String) -> Result<bool, String> {
    tauri::async_runtime::spawn_blocking(move || win::show_toast(&title, &body))
        .await
        .map_err(|e| e.to_string())
}

#[tauri::command]
pub fn autostart_status() -> bool {
    win::autostart_status()
}

#[tauri::command]
pub fn set_autostart(enabled: bool) -> Result<bool, String> {
    win::set_autostart(enabled)
}

/// Explicit quit from the Engine Status page (normal window close hides instead).
#[tauri::command]
pub fn quit_app(app: AppHandle) {
    ALLOW_EXIT.store(true, Ordering::SeqCst);
    app.exit(0);
}
