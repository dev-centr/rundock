//! Persistent desktop widget lifecycle (no system tray):
//! - Modulates window visibility and taskbar presence (`set_skip_taskbar`).
//! - Never interrupts fullscreen / presentation apps (`SHQueryUserNotificationState`).
//! - Delivers native Windows toast notifications (registering AUMID in HKCU)
//!   and expires every notice after five hours.
//! - Single-instance wake-up via a named Win32 event so re-launching Rundock
//!   brings back the hidden persistent window instead of spawning a duplicate.
//! - Windows sign-in autostart (`HKCU\...\Run` with `--background`), on until turned off.

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use tauri::{AppHandle, Emitter, Manager, WebviewUrl, WebviewWindowBuilder};

static PENDING_TOAST: Mutex<Option<ToastPayload>> = Mutex::new(None);
static TOAST_GEN: AtomicU64 = AtomicU64::new(0);

const TOAST_WIDTH: f64 = 360.0;
const TOAST_HEIGHT: f64 = 86.0;

#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct AccentPolicy {
    pub accent_state: u32,
    pub accent_flags: u32,
    pub gradient_color: u32,
    pub animation_id: u32,
}

pub(crate) fn toast_acrylic_policy() -> AccentPolicy {
    AccentPolicy {
        accent_state: 4, // ACCENT_ENABLE_ACRYLICBLURBEHIND
        accent_flags: 2,
        // Non-zero alpha is required so Windows 10/11 keeps Acrylic blur active;
        // the CSS surface tint in ToastView controls the visible glass color.
        gradient_color: 0x0100_0000,
        animation_id: 0,
    }
}

pub(crate) fn toast_macos_effects() -> tauri::utils::config::WindowEffectsConfig {
    tauri::window::EffectsBuilder::new()
        .effects([
            tauri::window::Effect::LiquidGlassRegular,
            tauri::window::Effect::HudWindow,
        ])
        .state(tauri::window::EffectState::Active)
        .radius(8.0)
        .build()
}

#[cfg(target_os = "linux")]
fn linux_apply_kde_blur_hint() {
    if std::env::var_os("DISPLAY").is_none() {
        return;
    }
    let kde = std::env::var("KDE_FULL_SESSION").is_ok()
        || std::env::var("XDG_CURRENT_DESKTOP")
            .map(|v| v.to_ascii_lowercase().contains("kde"))
            .unwrap_or(false);
    if !kde {
        return;
    }
    let _ = std::process::Command::new("xprop")
        .args([
            "-name",
            "Rundock notice",
            "-f",
            "_KDE_NET_WM_BLUR_BEHIND_REGION",
            "32c",
            "-set",
            "_KDE_NET_WM_BLUR_BEHIND_REGION",
            "0",
        ])
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .spawn();
}

/// Notices must not linger past five hours, including Action Center history.
pub const NOTICE_MAX_AGE_SECS: u64 = 5 * 60 * 60;

pub fn unix_now_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

pub fn notice_is_expired(issued_unix: u64, now_unix: u64) -> bool {
    now_unix.saturating_sub(issued_unix) >= NOTICE_MAX_AGE_SECS
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ToastPayload {
    pub id: String,
    pub title: String,
    pub body: String,
    pub card_key: String,
    #[serde(default)]
    pub kind: String,
    #[serde(default)]
    pub project: String,
    #[serde(default)]
    pub port: u16,
    #[serde(default)]
    pub badge: String,
    #[serde(default)]
    pub issued_at_unix: u64,
}

static ALLOW_EXIT: AtomicBool = AtomicBool::new(false);
static STARTED_IN_BACKGROUND: AtomicBool = AtomicBool::new(false);
static STARTED_AS_NOTICE: AtomicBool = AtomicBool::new(false);

pub fn allow_exit() -> bool {
    ALLOW_EXIT.load(Ordering::SeqCst)
}

pub fn set_started_in_background(v: bool) {
    STARTED_IN_BACKGROUND.store(v, Ordering::SeqCst);
}

pub fn set_started_as_notice(v: bool) {
    STARTED_AS_NOTICE.store(v, Ordering::SeqCst);
}

pub fn is_started_as_notice() -> bool {
    STARTED_AS_NOTICE.load(Ordering::SeqCst)
}

/// Missing preference means on. Only an explicit 0 turns sign-in start off.
pub fn start_with_windows_from_pref(stored: Option<u32>) -> bool {
    !matches!(stored, Some(0))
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
    const SW_HIDE: i32 = 0;
    const SW_SHOWNOACTIVATE: i32 = 4;
    const HWND_TOPMOST: isize = -1;
    const HWND_NOTOPMOST: isize = -2;
    const SWP_NOSIZE: u32 = 0x0001;
    const SWP_NOMOVE: u32 = 0x0002;
    const SWP_NOACTIVATE: u32 = 0x0010;
    const GWL_EXSTYLE: i32 = -20;
    const WS_EX_TOOLWINDOW: isize = 0x0000_0080;
    const WS_EX_NOACTIVATE: isize = 0x0800_0000;
    const DWMWA_WINDOW_CORNER_PREFERENCE: u32 = 33;
    const DWMWCP_ROUND: u32 = 2;
    const DWMWA_BORDER_COLOR: u32 = 34;
    const DWMWA_COLOR_NONE: u32 = 0xFFFF_FFFE;
    const DWMWA_SYSTEMBACKDROP_TYPE: u32 = 38;
    const DWMSBT_TRANSIENTWINDOW: u32 = 3;
    const WCA_ACCENT_POLICY: u32 = 19;
    const SPI_GETWORKAREA: u32 = 0x0030;
    const ERROR_ACCESS_DENIED: u32 = 5;
    const ERROR_ALREADY_EXISTS: u32 = 183;
    const INFINITE: u32 = 0xFFFF_FFFF;
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;

    pub const AUMID: &str = "org.devcentr.rundock";
    const WAKE_EVENT_NAME: &str = "Local\\RundockDesktopWake";

    #[repr(C)]
    #[derive(Default)]
    struct Rect {
        left: i32,
        top: i32,
        right: i32,
        bottom: i32,
    }

    #[repr(C)]
    struct Margins {
        cx_left_width: i32,
        cx_right_width: i32,
        cy_top_height: i32,
        cy_bottom_height: i32,
    }

    #[repr(C)]
    struct WindowCompositionAttribData {
        attrib: u32,
        pv_data: *mut core::ffi::c_void,
        cb_data: usize,
    }

    type SetWindowCompositionAttributeFn =
        unsafe extern "system" fn(hwnd: isize, data: *mut WindowCompositionAttribData) -> i32;

    #[link(name = "shell32")]
    extern "system" {
        fn SHQueryUserNotificationState(pquns: *mut i32) -> i32;
    }

    #[link(name = "dwmapi")]
    extern "system" {
        fn DwmSetWindowAttribute(
            hwnd: isize,
            dw_attribute: u32,
            pv_attribute: *const core::ffi::c_void,
            cb_attribute: u32,
        ) -> i32;
        fn DwmExtendFrameIntoClientArea(hwnd: isize, p_mar_inset: *const Margins) -> i32;
    }

    #[link(name = "user32")]
    extern "system" {
        fn ShowWindow(hwnd: isize, nCmdShow: i32) -> i32;
        fn SetWindowPos(
            hwnd: isize,
            hWndInsertAfter: isize,
            x: i32,
            y: i32,
            cx: i32,
            cy: i32,
            uFlags: u32,
        ) -> i32;
        fn GetWindowLongPtrW(hwnd: isize, nIndex: i32) -> isize;
        fn SetWindowLongPtrW(hwnd: isize, nIndex: i32, dwNewLong: isize) -> isize;
        fn SystemParametersInfoW(
            uiAction: u32,
            uiParam: u32,
            pvParam: *mut core::ffi::c_void,
            fWinIni: u32,
        ) -> i32;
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
        fn GetModuleHandleW(lp_module_name: *const u16) -> isize;
        fn GetProcAddress(h_module: isize, lp_proc_name: *const u8) -> *const core::ffi::c_void;
    }

    fn to_wide(s: &str) -> Vec<u16> {
        OsStr::new(s).encode_wide().chain(std::iter::once(0)).collect()
    }

    const FLASHW_ALL: u32 = 0x0000_0003;
    const FLASHW_TIMERNOFG: u32 = 0x0000_000C;

    #[repr(C)]
    struct FlashWinfo {
        cb_size: u32,
        hwnd: isize,
        dw_flags: u32,
        u_count: u32,
        dw_timeout: u32,
    }

    #[link(name = "user32")]
    extern "system" {
        fn FlashWindowEx(pfwi: *mut FlashWinfo) -> i32;
    }

    /// Slow taskbar flash until the window is in front. The in-app glow is separate.
    pub fn flash_slow(hwnd: isize) {
        if hwnd == 0 {
            return;
        }
        let mut info = FlashWinfo {
            cb_size: std::mem::size_of::<FlashWinfo>() as u32,
            hwnd,
            dw_flags: FLASHW_ALL | FLASHW_TIMERNOFG,
            u_count: 4,
            dw_timeout: 1400,
        };
        unsafe {
            FlashWindowEx(&mut info);
        }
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

    pub fn hide_window(hwnd: isize) {
        if hwnd != 0 {
            unsafe {
                ShowWindow(hwnd, SW_HIDE);
            }
        }
    }

    /// Raise a window above other windows temporarily WITHOUT stealing keyboard focus.
    pub fn raise_no_activate(hwnd: isize, topmost: bool) {
        if hwnd == 0 {
            return;
        }
        unsafe {
            ShowWindow(hwnd, SW_SHOWNOACTIVATE);
            SetWindowPos(
                hwnd,
                if topmost { HWND_TOPMOST } else { HWND_NOTOPMOST },
                0,
                0,
                0,
                0,
                SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE,
            );
        }
    }

    /// Mark the secondary toast window as non-activating, hidden from Alt+Tab,
    /// rounded natively by Windows 11, and backed by live desktop Acrylic blur.
    pub fn make_toast_non_activating(hwnd: isize) {
        if hwnd == 0 {
            return;
        }
        unsafe {
            let cur = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
            SetWindowLongPtrW(hwnd, GWL_EXSTYLE, cur | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW);

            let margins = Margins {
                cx_left_width: -1,
                cx_right_width: -1,
                cy_top_height: -1,
                cy_bottom_height: -1,
            };
            let _ = DwmExtendFrameIntoClientArea(hwnd, &margins);

            // Native Windows 11 rounded corners match CSS `rounded-lg` (8px) so
            // DWM clips Acrylic blur and shadow cleanly to the card edges.
            let corner_pref: u32 = DWMWCP_ROUND;
            let _ = DwmSetWindowAttribute(
                hwnd,
                DWMWA_WINDOW_CORNER_PREFERENCE,
                &corner_pref as *const u32 as *const core::ffi::c_void,
                std::mem::size_of::<u32>() as u32,
            );
            // Suppress the OS border stroke so our theme-matched CSS hairline is the only border.
            let border_none: u32 = DWMWA_COLOR_NONE;
            let _ = DwmSetWindowAttribute(
                hwnd,
                DWMWA_BORDER_COLOR,
                &border_none as *const u32 as *const core::ffi::c_void,
                std::mem::size_of::<u32>() as u32,
            );

            // Resolve SetWindowCompositionAttribute dynamically (not exported in user32.lib).
            // Unlike DWMWA_SYSTEMBACKDROP_TYPE, ACCENT_ENABLE_ACRYLICBLURBEHIND keeps live
            // desktop blur active even when the toast window is unfocused (WS_EX_NOACTIVATE).
            let mut applied = false;
            let user32 = GetModuleHandleW(to_wide("user32.dll").as_ptr());
            if user32 != 0 {
                let proc = GetProcAddress(user32, b"SetWindowCompositionAttribute\0".as_ptr());
                if !proc.is_null() {
                    let set_wca: SetWindowCompositionAttributeFn = core::mem::transmute(proc);
                    let mut policy = super::toast_acrylic_policy();
                    let mut data = WindowCompositionAttribData {
                        attrib: WCA_ACCENT_POLICY,
                        pv_data: &mut policy as *mut super::AccentPolicy as *mut core::ffi::c_void,
                        cb_data: std::mem::size_of::<super::AccentPolicy>(),
                    };
                    applied = set_wca(hwnd, &mut data) != 0;
                }
            }
            if !applied {
                let backdrop: u32 = DWMSBT_TRANSIENTWINDOW;
                let _ = DwmSetWindowAttribute(
                    hwnd,
                    DWMWA_SYSTEMBACKDROP_TYPE,
                    &backdrop as *const u32 as *const core::ffi::c_void,
                    std::mem::size_of::<u32>() as u32,
                );
            }
        }
    }

    /// Primary monitor work area `(left, top, right, bottom)` in physical pixels.
    pub fn primary_work_area() -> Option<(i32, i32, i32, i32)> {
        let mut r = Rect::default();
        let ok = unsafe {
            SystemParametersInfoW(
                SPI_GETWORKAREA,
                0,
                &mut r as *mut Rect as *mut core::ffi::c_void,
                0,
            )
        };
        if ok != 0 {
            Some((r.left, r.top, r.right, r.bottom))
        } else {
            None
        }
    }

    /// Acquire the single-instance wake event.
    /// Returns `Some(handle)` if this process is the primary instance, or `None`
    /// if another instance is already running (signaling it when `!background`).
    pub fn acquire_single_instance(background: bool) -> Option<isize> {
        let name = to_wide(WAKE_EVENT_NAME);
        let h = unsafe { CreateEventW(core::ptr::null_mut(), 0, 0, name.as_ptr()) };
        if h == 0 {
            if unsafe { GetLastError() } == ERROR_ACCESS_DENIED {
                return None;
            }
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

    fn run_toast_ps(script: &str, wait: bool) -> bool {
        let mut cmd = Command::new("powershell.exe");
        cmd.args(["-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-Command", script])
            .creation_flags(CREATE_NO_WINDOW)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        if wait {
            cmd.status().map(|s| s.success()).unwrap_or(false)
        } else {
            cmd.spawn().is_ok()
        }
    }

    /// Drop Action Center items that are older than five hours, or that never
    /// received an ExpirationTime (legacy toasts stayed until the user dismissed them).
    pub fn purge_expired_toasts() {
        ensure_toast_aumid();
        let script = format!(
            "$ErrorActionPreference='SilentlyContinue';\
             [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null;\
             $aumid = '{}';\
             $history = [Windows.UI.Notifications.ToastNotificationManager]::History;\
             $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds();\
             $maxAge = {};\
             $kept = 0;\
             foreach ($n in @($history.GetHistory($aumid))) {{\
               $remove = $false;\
               if ($null -ne $n.ExpirationTime -and $n.ExpirationTime -lt [DateTimeOffset]::Now) {{ $remove = $true }}\
               $issued = 0L;\
               if ([int64]::TryParse([string]$n.Tag, [ref]$issued) -and $issued -gt 0) {{\
                 if (($now - $issued) -ge $maxAge) {{ $remove = $true }}\
               }} elseif ($null -eq $n.ExpirationTime) {{\
                 $remove = $true;\
               }}\
               if ($remove) {{\
                 $group = [string]$n.Group;\
                 if ([string]::IsNullOrEmpty($group)) {{ $group = 'rundock' }}\
                 try {{ $history.Remove([string]$n.Tag, $group, $aumid) }} catch {{ }}\
               }} else {{\
                 $kept++;\
               }}\
             }}\
             if ($kept -eq 0 -and @($history.GetHistory($aumid)).Count -gt 0) {{\
               $history.Clear($aumid);\
             }}",
            ps_single_quote(AUMID),
            super::NOTICE_MAX_AGE_SECS,
        );
        let _ = run_toast_ps(&script, true);
    }

    pub fn show_toast(title: &str, body: &str) -> bool {
        if is_fullscreen_active() {
            return false;
        }
        ensure_toast_aumid();
        purge_expired_toasts();
        let issued = super::unix_now_secs();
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
             $toast.Tag = '{}';\
             $toast.Group = 'rundock';\
             $toast.ExpirationTime = [DateTimeOffset]::FromUnixTimeSeconds({}).AddSeconds({});\
             [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('{}').Show($toast);",
            ps_single_quote(&xml),
            issued,
            issued,
            super::NOTICE_MAX_AGE_SECS,
            ps_single_quote(AUMID),
        );
        run_toast_ps(&script, false)
    }

    const RUN_KEY: &str = "Software\\Microsoft\\Windows\\CurrentVersion\\Run";
    const RUN_VALUE: &str = "Rundock";
    const PREF_KEY: &str = "Software\\DevCentr\\Rundock";
    const PREF_VALUE: &str = "StartWithWindows";

    fn read_pref() -> Option<u32> {
        let hkcu = RegKey::predef(HKEY_CURRENT_USER);
        hkcu.open_subkey(PREF_KEY)
            .ok()
            .and_then(|k| k.get_value::<u32, _>(PREF_VALUE).ok())
    }

    fn write_pref(enabled: bool) -> Result<(), String> {
        let hkcu = RegKey::predef(HKEY_CURRENT_USER);
        let (key, _) = hkcu.create_subkey(PREF_KEY).map_err(|e| e.to_string())?;
        key.set_value(PREF_VALUE, &if enabled { 1u32 } else { 0u32 })
            .map_err(|e| e.to_string())
    }

    fn apply_run_key(enabled: bool) -> Result<(), String> {
        let hkcu = RegKey::predef(HKEY_CURRENT_USER);
        let (key, _) = hkcu.create_subkey(RUN_KEY).map_err(|e| e.to_string())?;
        if enabled {
            let exe = std::env::current_exe().map_err(|e| e.to_string())?;
            let val = format!("\"{}\" --background", exe.display());
            key.set_value(RUN_VALUE, &val).map_err(|e| e.to_string())?;
        } else {
            let _ = key.delete_value(RUN_VALUE);
        }
        Ok(())
    }

    pub fn autostart_status() -> bool {
        super::start_with_windows_from_pref(read_pref())
    }

    pub fn set_autostart(enabled: bool) -> Result<bool, String> {
        write_pref(enabled)?;
        apply_run_key(enabled)?;
        Ok(enabled)
    }

    /// First launch, and every launch until the user turns it off, registers sign-in start.
    pub fn ensure_autostart_default() {
        let stored = read_pref();
        let enabled = super::start_with_windows_from_pref(stored);
        if stored.is_none() {
            let _ = write_pref(true);
        }
        let _ = apply_run_key(enabled);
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
    pub fn purge_expired_toasts() {}
    pub fn show_toast(_title: &str, _body: &str) -> bool {
        false
    }
    pub fn autostart_status() -> bool {
        false
    }
    pub fn set_autostart(_enabled: bool) -> Result<bool, String> {
        Ok(false)
    }
    pub fn ensure_autostart_default() {}
    pub fn flash_slow(_hwnd: isize) {}
    pub fn raise_no_activate(_hwnd: isize, _topmost: bool) {}
    pub fn hide_window(_hwnd: isize) {}
    pub fn make_toast_non_activating(_hwnd: isize) {}
    pub fn primary_work_area() -> Option<(i32, i32, i32, i32)> {
        None
    }
}

pub fn acquire_single_instance(background: bool) -> Option<isize> {
    win::acquire_single_instance(background)
}

pub fn ensure_toast_aumid() {
    win::ensure_toast_aumid();
}

pub fn purge_expired_toasts() {
    win::purge_expired_toasts();
}

/// Purge leftover Action Center items now, then hourly while Rundock stays up.
pub fn start_toast_expiry_watch() {
    std::thread::spawn(|| {
        loop {
            purge_expired_toasts();
            std::thread::sleep(Duration::from_secs(60 * 60));
        }
    });
}

fn hide_toast_window(app: &AppHandle) {
    if let Ok(mut g) = PENDING_TOAST.lock() {
        *g = None;
    }
    TOAST_GEN.fetch_add(1, Ordering::SeqCst);
    if let Some(w) = app.get_webview_window("toast") {
        force_hide_window(&w);
    }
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

fn force_hide_window(w: &tauri::WebviewWindow) {
    let _ = w.hide();
    #[cfg(windows)]
    if let Ok(hwnd) = w.hwnd() {
        win::hide_window(hwnd.0 as isize);
    }
}

/// Bring the window above other windows WITHOUT stealing keyboard focus.
/// Fullscreen apps wait.
pub(crate) fn raise_main(app: &AppHandle) -> Result<PresenceResult, String> {
    if win::is_fullscreen_active() {
        return Ok(PresenceResult {
            visible: false,
            skip_taskbar: true,
            deferred_fullscreen: true,
        });
    }
    let Some(w) = app.get_webview_window("main") else {
        return Err("main window not found".into());
    };
    let _ = w.set_skip_taskbar(false);
    #[cfg(windows)]
    {
        if let Ok(hwnd) = w.hwnd() {
            let h = hwnd.0 as isize;
            win::raise_no_activate(h, true);
            win::flash_slow(h);
            let app2 = app.clone();
            std::thread::spawn(move || {
                std::thread::sleep(std::time::Duration::from_millis(450));
                if let Some(w2) = app2.get_webview_window("main") {
                    if let Ok(hwnd2) = w2.hwnd() {
                        win::raise_no_activate(hwnd2.0 as isize, false);
                    }
                }
            });
        }
    }
    #[cfg(not(windows))]
    {
        let _ = w.show();
        let _ = w.unminimize();
    }
    let _ = app.emit("rundock://revealed", serde_json::json!({ "activated": false, "notice": true }));
    Ok(PresenceResult {
        visible: true,
        skip_taskbar: false,
        deferred_fullscreen: false,
    })
}

/// Show the window above others without stealing focus. Used when a server is noticed.
#[tauri::command]
pub async fn surface_notice(app: AppHandle) -> Result<PresenceResult, String> {
    raise_main(&app)
}

#[tauri::command]
pub fn get_pending_toast() -> Option<ToastPayload> {
    let pending = PENDING_TOAST.lock().ok().and_then(|g| g.clone())?;
    if pending.issued_at_unix > 0 && notice_is_expired(pending.issued_at_unix, unix_now_secs()) {
        if let Ok(mut g) = PENDING_TOAST.lock() {
            *g = None;
        }
        return None;
    }
    Some(pending)
}

fn position_toast_window(w: &tauri::WebviewWindow) {
    let scale = w.scale_factor().unwrap_or(1.0);
    let win_w = (TOAST_WIDTH * scale) as i32;
    let win_h = (TOAST_HEIGHT * scale) as i32;
    let margin = (16.0 * scale) as i32;
    let work_area = win::primary_work_area().or_else(|| {
        w.primary_monitor().ok().flatten().map(|mon| {
            let area = mon.work_area();
            (
                area.position.x,
                area.position.y,
                area.position.x + area.size.width as i32,
                area.position.y + area.size.height as i32,
            )
        })
    });
    if let Some((_l, _t, right, bottom)) = work_area {
        let x = (right - win_w - margin).max(0);
        let y = (bottom - win_h - margin).max(0);
        let _ = w.set_position(tauri::PhysicalPosition::new(x, y));
    }
}

/// Show or update the non-activating clickable toast notification window (hidden during fullscreen).
/// Runs as an `async` Tauri command so `WebviewWindowBuilder::build()` does not deadlock WebView2 IPC on Windows.
#[tauri::command]
pub async fn show_toast_notice(app: AppHandle, mut payload: ToastPayload) -> Result<bool, String> {
    if win::is_fullscreen_active() {
        return Ok(false);
    }
    if payload.issued_at_unix == 0 {
        payload.issued_at_unix = unix_now_secs();
    }
    if notice_is_expired(payload.issued_at_unix, unix_now_secs()) {
        hide_toast_window(&app);
        return Ok(false);
    }
    if let Ok(mut g) = PENDING_TOAST.lock() {
        *g = Some(payload.clone());
    }
    let gen = TOAST_GEN.fetch_add(1, Ordering::SeqCst) + 1;
    let issued = payload.issued_at_unix;
    let app_timer = app.clone();
    std::thread::spawn(move || {
        let now = unix_now_secs();
        let wait = NOTICE_MAX_AGE_SECS.saturating_sub(now.saturating_sub(issued));
        if wait > 0 {
            std::thread::sleep(Duration::from_secs(wait));
        }
        if TOAST_GEN.load(Ordering::SeqCst) == gen {
            hide_toast_window(&app_timer);
        }
    });
    let w = if let Some(existing) = app.get_webview_window("toast") {
        existing
    } else {
        #[allow(unused_mut)]
        let mut builder =
            WebviewWindowBuilder::new(&app, "toast", WebviewUrl::App("index.html?view=toast".into()))
                .title("Rundock notice")
                .decorations(false)
                .transparent(true)
                .shadow(true)
                .resizable(false)
                .maximizable(false)
                .minimizable(false)
                .always_on_top(true)
                .skip_taskbar(true)
                .focused(false)
                .visible(false)
                .inner_size(TOAST_WIDTH, TOAST_HEIGHT);
        #[cfg(target_os = "macos")]
        {
            builder = builder.effects(toast_macos_effects());
        }
        builder.build().map_err(|e| e.to_string())?
    };
    let _ = w.set_background_color(Some(tauri::window::Color(0, 0, 0, 0)));
    #[cfg(windows)]
    if let Ok(hwnd) = w.hwnd() {
        win::make_toast_non_activating(hwnd.0 as isize);
    }
    position_toast_window(&w);
    #[cfg(windows)]
    if let Ok(hwnd) = w.hwnd() {
        win::show_no_activate(hwnd.0 as isize);
    }
    #[cfg(not(windows))]
    {
        let _ = w.show();
    }
    #[cfg(target_os = "linux")]
    linux_apply_kde_blur_hint();
    let _ = w.emit("rundock://toast-update", payload);
    Ok(true)
}

#[tauri::command]
pub async fn dismiss_toast_notice(app: AppHandle) {
    hide_toast_window(&app);
}

#[tauri::command]
pub async fn activate_toast_target(app: AppHandle, card_key: String) {
    hide_toast_window(&app);
    reveal_and_focus(&app);
    let _ = app.emit("rundock://focus-card", serde_json::json!({ "cardKey": card_key }));
}

pub fn ensure_autostart_default() {
    win::ensure_autostart_default();
}

pub fn hide_to_background(app: &AppHandle) {
    if let Some(w) = app.get_webview_window("main") {
        let _ = w.set_skip_taskbar(true);
        force_hide_window(&w);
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
pub async fn set_widget_presence(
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
        force_hide_window(&w);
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

#[cfg(test)]
mod tests {
    use super::start_with_windows_from_pref;

    #[test]
    fn sign_in_start_is_on_until_turned_off() {
        assert!(start_with_windows_from_pref(None));
        assert!(start_with_windows_from_pref(Some(1)));
        assert!(!start_with_windows_from_pref(Some(0)));
    }

    #[test]
    fn notices_expire_after_five_hours() {
        let issued = 1_700_000_000;
        assert!(!super::notice_is_expired(issued, issued + super::NOTICE_MAX_AGE_SECS - 1));
        assert!(super::notice_is_expired(issued, issued + super::NOTICE_MAX_AGE_SECS));
        assert_eq!(super::NOTICE_MAX_AGE_SECS, 18_000);
    }

    #[test]
    fn toast_window_fits_native_acrylic_card() {
        assert_eq!(super::TOAST_WIDTH, 360.0);
        assert_eq!(super::TOAST_HEIGHT, 86.0);
    }

    #[test]
    fn toast_acrylic_policy_keeps_nonzero_alpha() {
        let policy = super::toast_acrylic_policy();
        assert_eq!(policy.accent_state, 4);
        assert!((policy.gradient_color >> 24) > 0);
    }

    #[test]
    fn toast_macos_effects_uses_liquid_glass_with_hud_fallback() {
        let cfg = super::toast_macos_effects();
        assert_eq!(
            cfg.effects,
            vec![
                tauri::window::Effect::LiquidGlassRegular,
                tauri::window::Effect::HudWindow,
            ]
        );
        assert_eq!(cfg.state, Some(tauri::window::EffectState::Active));
        assert_eq!(cfg.radius, Some(8.0));
    }
}

/// Explicit quit from the Settings page (normal window close hides instead).
#[tauri::command]
pub async fn quit_app(app: AppHandle) {
    ALLOW_EXIT.store(true, Ordering::SeqCst);
    app.exit(0);
}
