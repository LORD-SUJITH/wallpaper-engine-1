$repo = "C:\dev\wallpaper-engine-1"
$dist = "C:\Apps\WallpaperEngine1"
$data = "$env:LOCALAPPDATA\WallpaperEngine1"
Set-Location $repo
$u = [System.Text.UTF8Encoding]::new($false)

function WriteUtf8($relPath, $content) {
    [System.IO.File]::WriteAllText((Join-Path $repo $relPath), $content, $u)
}

function PatchExact($relPath, $oldText, $newText) {
    $full = Join-Path $repo $relPath
    $c = [System.IO.File]::ReadAllText($full)
    if ($c.Contains($newText)) { return }
    $oldCrlf = $oldText.Replace("`r`n", "`n").Replace("`n", "`r`n")
    $oldLf   = $oldText.Replace("`r`n", "`n")
    if ($c.Contains($oldCrlf)) {
        $c = $c.Replace($oldCrlf, $newText)
    } elseif ($c.Contains($oldLf)) {
        $c = $c.Replace($oldLf, $newText)
    } else {
        Write-Host "NOTE: anchor skipped in $relPath" -ForegroundColor DarkYellow
        return
    }
    [System.IO.File]::WriteAllText($full, $c, $u)
}

Write-Host "[1/6] Adding animated Optical Prism refraction helper to search_hub.rs..." -ForegroundColor Cyan
$shPath = Join-Path $repo "crates\litewall-win\src\search_hub.rs"
$sh = [IO.File]::ReadAllText($shPath)
if (-not $sh.Contains("pub(crate) fn draw_optical_prism_animated")) {
    $oldFn = "pub(crate) fn draw_optical_prism_effects("
    $newFn = @'
pub(crate) fn draw_optical_prism_animated(
    target: &ID2D1DCRenderTarget,
    brush: &ID2D1SolidColorBrush,
    rect: D2D_RECT_F,
    radius: f32,
    alpha: f32,
    cursor_norm: f32,
    phase: f32,
) {
    let w = (rect.right - rect.left).max(1.0);
    let h = (rect.bottom - rect.top).max(1.0);
    let wave = (phase * 1.4).sin() * 0.08;
    let shift = ((cursor_norm.clamp(0.0, 1.0) - 0.5) + wave) * (w * 0.28);

    // 1. Clipped angled prismatic light rays + crystal caustics
    let inner = D2D_RECT_F {
        left: rect.left + 1.5,
        top: rect.top + 1.5,
        right: rect.right - 1.5,
        bottom: rect.bottom - 1.5,
    };
    unsafe { target.PushAxisAlignedClip(&inner, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE); }
    let rays: [(f32, f32, u32, f32); 5] = [
        (0.14, 26.0, 0xFF5E7E, 0.075),
        (0.32, 34.0, 0xFBBF24, 0.060),
        (0.50, 38.0, 0x38BDF8, 0.095),
        (0.68, 28.0, 0x34D399, 0.070),
        (0.84, 34.0, 0xC084FC, 0.085),
    ];
    for (i, (frac, width, rgb, a)) in rays.into_iter().enumerate() {
        let drift = (phase * 1.1 + i as f32 * 0.9).sin() * 14.0;
        let x_top = rect.left + w * frac + shift + drift;
        let c = color_f(rgb, a * alpha);
        unsafe {
            brush.SetColor(&c);
            target.DrawLine(
                Vector2 { X: x_top, Y: rect.top - 10.0 },
                Vector2 { X: x_top - h * 0.52, Y: rect.bottom + 10.0 },
                brush,
                width,
                None,
            );
        }
    }
    let glare_x = rect.left + w * (cursor_norm.clamp(0.12, 0.88) + wave * 0.5).clamp(0.08, 0.92);
    let glare_c = color_f(0xFFFFFF, 0.12 * alpha);
    unsafe {
        brush.SetColor(&glare_c);
        target.DrawLine(
            Vector2 { X: glare_x + 12.0, Y: rect.top - 6.0 },
            Vector2 { X: glare_x - h * 0.38, Y: rect.bottom + 6.0 },
            brush,
            9.0,
            None,
        );
        target.PopAxisAlignedClip();
    }

    // 2. Flowing spectral rainbow caustic rim (outer soft glow + crisp optical edge)
    let rot = (phase * 0.35).sin() * 0.14;
    let stops = [
        D2D1_GRADIENT_STOP { position: 0.00, color: color_f(0xFF5E7E, 0.80 * alpha) },
        D2D1_GRADIENT_STOP { position: (0.18 + rot).clamp(0.05, 0.32), color: color_f(0xFBBF24, 0.82 * alpha) },
        D2D1_GRADIENT_STOP { position: (0.36 + rot).clamp(0.22, 0.50), color: color_f(0x34D399, 0.80 * alpha) },
        D2D1_GRADIENT_STOP { position: (0.54 + rot).clamp(0.40, 0.68), color: color_f(0x38BDF8, 0.90 * alpha) },
        D2D1_GRADIENT_STOP { position: (0.74 + rot).clamp(0.60, 0.86), color: color_f(0x818CF8, 0.84 * alpha) },
        D2D1_GRADIENT_STOP { position: (0.90 + rot * 0.5).clamp(0.78, 0.96), color: color_f(0xE879F9, 0.80 * alpha) },
        D2D1_GRADIENT_STOP { position: 1.00, color: color_f(0xFF5E7E, 0.78 * alpha) },
    ];
    let rr = D2D1_ROUNDED_RECT { rect, radiusX: radius, radiusY: radius };
    if let Ok(coll) = unsafe { target.CreateGradientStopCollection(&stops, D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP) } {
        let props = D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES {
            startPoint: Vector2 { X: rect.left + shift * 0.6, Y: rect.top },
            endPoint: Vector2 { X: rect.right + shift * 0.6, Y: rect.bottom },
        };
        if let Ok(grad) = unsafe { target.CreateLinearGradientBrush(&props, None, &coll) } {
            unsafe {
                target.DrawRoundedRectangle(&rr, &grad, 3.2, None);
            }
        }
    }
    let spot = color_f(0xFFFFFF, 0.75 * alpha);
    unsafe {
        brush.SetColor(&spot);
        target.DrawLine(
            Vector2 { X: (glare_x - 46.0).max(rect.left + radius), Y: rect.top + 0.8 },
            Vector2 { X: (glare_x + 46.0).min(rect.right - radius), Y: rect.top + 0.8 },
            brush,
            1.5,
            None,
        );
    }
}

pub(crate) fn draw_optical_prism_effects(
'@
    $sh = $sh.Replace($oldFn, $newFn)
    [IO.File]::WriteAllText($shPath, $sh, $u)
}

Write-Host "[2/6] Upgrading mac_dock.rs (Prism-only mode, 100% full-screen work area, auto-hide & blend, drag-safe)..." -ForegroundColor Cyan
$macDockRs = @'
//! Prism-Only macOS Liquid Glass Dock with Full-Screen Work Area & Animated Optical Prism.
//! - Active ONLY when Desktop -> Taskbar style is "prism" (all other styles use their own native taskbar).
//! - Expands monitor work area to 100% full screen (no empty bottom strip under maximized apps) and ALWAYS restores it.
//! - Auto-hides cleanly when apps are open; touching bottom edge glides & blends over the app with animated Prism rays.
//! - Stays visible while dragging/copying files and spring-loads hovered running apps.

use crate::app_icons::{target_exists, IconAtlas};
use crate::d2d_shared;
use crate::fileio;
use crate::search_hub::{
    color_f, data_dir, draw_optical_prism_animated, load_theme, windows_accent_rgb,
};
use crate::shell_icons::shell_open;
use crate::strings::to_wide;
use std::collections::{HashMap, HashSet};
use std::ffi::c_void;
use std::path::Path;
use std::sync::Mutex;
use std::time::{Duration, Instant};
use windows::core::{BOOL, PCWSTR, PWSTR};
use windows::Win32::Foundation::{
    CloseHandle, COLORREF, HINSTANCE, HWND, LPARAM, LRESULT, POINT, RECT, SIZE, WPARAM,
};
use windows::Win32::Graphics::Direct2D::Common::{D2D1_COLOR_F, D2D_RECT_F};
use windows::Win32::Graphics::Direct2D::{
    ID2D1DCRenderTarget, ID2D1SolidColorBrush, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE,
    D2D1_BITMAP_INTERPOLATION_MODE_LINEAR, D2D1_DRAW_TEXT_OPTIONS_CLIP, D2D1_ELLIPSE,
    D2D1_ROUNDED_RECT, D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE,
};
use windows::Win32::Graphics::DirectWrite::{
    IDWriteFactory, IDWriteTextFormat, DWRITE_FONT_STRETCH_NORMAL, DWRITE_FONT_STYLE_NORMAL,
    DWRITE_FONT_WEIGHT_SEMI_BOLD, DWRITE_MEASURING_MODE_NATURAL, DWRITE_PARAGRAPH_ALIGNMENT_CENTER,
    DWRITE_TEXT_ALIGNMENT_CENTER, DWRITE_TRIMMING, DWRITE_TRIMMING_GRANULARITY_CHARACTER,
    DWRITE_WORD_WRAPPING_NO_WRAP,
};
use windows::Win32::Graphics::Dwm::{DwmGetWindowAttribute, DWMWA_CLOAKED};
use windows::Win32::Graphics::Gdi::{
    BI_RGB, BITMAPINFO, BITMAPINFOHEADER, BLENDFUNCTION, CreateCompatibleDC, CreateDIBSection,
    DIB_RGB_COLORS, DeleteDC, DeleteObject, GetMonitorInfoW, HBITMAP, HDC, HGDIOBJ, MONITORINFO,
    MONITOR_DEFAULTTOPRIMARY, MonitorFromPoint, SelectObject,
};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Power::{GetSystemPowerStatus, SYSTEM_POWER_STATUS};
use windows::Win32::System::SystemInformation::GetLocalTime;
use windows::Win32::System::Threading::{
    OpenProcess, QueryFullProcessImageNameW, PROCESS_NAME_WIN32, PROCESS_QUERY_LIMITED_INFORMATION,
};
use windows::Win32::UI::HiDpi::GetDpiForWindow;
use windows::Win32::UI::Input::KeyboardAndMouse::{
    GetAsyncKeyState, keybd_event, KEYBD_EVENT_FLAGS, KEYEVENTF_KEYUP, TME_LEAVE, TRACKMOUSEEVENT,
    TrackMouseEvent,
};
use windows::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DefWindowProcW, DestroyWindow, EnumWindows, FindWindowW, GetAncestor,
    GetClassNameW, GetCursorPos, GetForegroundWindow, GetWindowLongPtrW, GetWindowLongW,
    GetWindowRect, GetWindowTextLengthW, GetWindowTextW, GetWindowThreadProcessId, GA_ROOTOWNER,
    GWL_EXSTYLE, GWLP_USERDATA, HWND_TOPMOST, IDC_ARROW, IsIconic, IsWindowVisible, IsZoomed,
    KillTimer, LoadCursorW, PostMessageW, RegisterClassExW, SetForegroundWindow, SetTimer,
    SetWindowLongPtrW, SetWindowPos, ShowWindow, SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOSIZE, SW_HIDE,
    SW_MINIMIZE, SW_RESTORE, SW_SHOW, SW_SHOWNOACTIVATE, ULW_ALPHA, UpdateLayeredWindow,
    WM_ENDSESSION, WM_ERASEBKGND, WM_LBUTTONDOWN, WM_LBUTTONUP, WM_MOUSEMOVE, WM_MOUSEWHEEL,
    WM_RBUTTONUP, WM_TIMER, WNDCLASSEXW, WS_EX_LAYERED, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW,
    WS_EX_TOPMOST, WS_POPUP,
};
use windows_numerics::{Matrix3x2, Vector2};

const WM_MOUSELEAVE_CODE: u32 = 0x02A3;
const WM_DOCK_RELOAD: u32 = 0x8001;
const TIMER_ANIM: usize = 81;
const TIMER_POLL: usize = 82;

const CANVAS_W: f32 = 960.0;
const CANVAS_H: f32 = 112.0;
const BASE_ICON: f32 = 34.0;
const ICON_GAP: f32 = 8.0;
const DOCK_PAD_X: f32 = 14.0;
const DOCK_H: f32 = 48.0;
const DOCK_RADIUS: f32 = 14.0;
const CLOCK_W: f32 = 82.0;

const SPI_SETWORKAREA: u32 = 0x002F;
const SPI_GETWORKAREA: u32 = 0x0030;
const SPIF_SENDCHANGE: u32 = 0x0002;

#[link(name = "user32")]
extern "system" {
    fn SystemParametersInfoW(uiAction: u32, uiParam: u32, pvParam: *mut c_void, fWinIni: u32) -> i32;
}

static SAVED_WORK_AREA: Mutex<Option<RECT>> = Mutex::new(None);

/// Returns true ONLY when Desktop -> Taskbar is enabled AND set to "prism".
pub fn is_prism_taskbar_mode() -> bool {
    let Some(dir) = data_dir() else { return false };
    let path = dir.join("taskbar.json");
    let Ok(json) = fileio::read_json(&path, 64 * 1024) else { return false };
    let enabled = json.bool_field("enabled").unwrap_or(false);
    let style = json.str_field("style").unwrap_or("");
    enabled && style.eq_ignore_ascii_case("prism")
}

/// Returns true while a mouse button is held down (dragging/moving/copying) or SysDragImage is active.
pub(crate) fn is_user_dragging() -> bool {
    unsafe {
        if (GetAsyncKeyState(0x01) as u16 & 0x8000) != 0 {
            return true;
        }
        let cls = to_wide("SysDragImage");
        if let Ok(h) = FindWindowW(PCWSTR(cls.as_ptr()), PCWSTR::null()) {
            if !h.0.is_null() && IsWindowVisible(h).as_bool() {
                return true;
            }
        }
    }
    false
}

/// Checks whether an active user app covers the bottom area of the primary monitor.
pub(crate) fn app_occupies_bottom(own_hwnd: HWND) -> bool {
    unsafe {
        let fg = GetForegroundWindow();
        if fg.0.is_null() || fg == own_hwnd { return false; }
        let mut cls_buf = [0u16; 64];
        let clen = GetClassNameW(fg, &mut cls_buf) as usize;
        let cls = String::from_utf16_lossy(&cls_buf[..clen]);
        if matches!(
            cls.as_str(),
            "Progman" | "WorkerW" | "Shell_TrayWnd" | "WallpaperEngine1SearchHub"
                | "WallpaperEngine1SmartHud" | "WallpaperEngine1MacDock" | "WallpaperEngine1DragWheel"
        ) {
            return false;
        }
        if IsZoomed(fg).as_bool() {
            return true;
        }
        let mut wr = RECT::default();
        if GetWindowRect(fg, &mut wr).is_ok() {
            let hmon = MonitorFromPoint(POINT { x: 0, y: 0 }, MONITOR_DEFAULTTOPRIMARY);
            let mut mi = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
            if GetMonitorInfoW(hmon, &mut mi).as_bool() {
                return wr.bottom >= mi.rcMonitor.bottom - 62;
            }
        }
        false
    }
}

fn expand_work_area(full: bool) {
    let mut guard = SAVED_WORK_AREA.lock().unwrap();
    if full {
        if guard.is_none() {
            let mut cur = RECT::default();
            if unsafe { SystemParametersInfoW(SPI_GETWORKAREA, 0, (&mut cur as *mut RECT).cast(), 0) } != 0 {
                let hmon = unsafe { MonitorFromPoint(POINT { x: 0, y: 0 }, MONITOR_DEFAULTTOPRIMARY) };
                let mut mi = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
                if unsafe { GetMonitorInfoW(hmon, &mut mi) }.as_bool() {
                    // Only save if Windows currently reserves space for taskbar
                    if cur.bottom < mi.rcMonitor.bottom {
                        *guard = Some(cur);
                    }
                    let mut full_r = mi.rcMonitor;
                    unsafe {
                        let _ = SystemParametersInfoW(SPI_SETWORKAREA, 0, (&mut full_r as *mut RECT).cast(), SPIF_SENDCHANGE);
                    }
                }
            }
        }
    } else if let Some(mut orig) = guard.take() {
        unsafe {
            let _ = SystemParametersInfoW(SPI_SETWORKAREA, 0, (&mut orig as *mut RECT).cast(), SPIF_SENDCHANGE);
        }
    }
}

pub fn set_windows_taskbar_hidden(hide: bool) {
    let cmd = if hide { SW_HIDE } else { SW_SHOW };
    for cls in ["Shell_TrayWnd", "Shell_SecondaryTrayWnd"] {
        let w = to_wide(cls);
        unsafe {
            if let Ok(h) = FindWindowW(PCWSTR(w.as_ptr()), PCWSTR::null()) {
                if !h.0.is_null() {
                    let _ = ShowWindow(h, cmd);
                }
            }
        }
    }
    expand_work_area(hide);
}

fn press_win_key() {
    unsafe {
        keybd_event(0x5B, 0, KEYBD_EVENT_FLAGS(0), 0);
        keybd_event(0x5B, 0, KEYEVENTF_KEYUP, 0);
    }
}

fn open_quick_settings() {
    unsafe {
        keybd_event(0x5B, 0, KEYBD_EVENT_FLAGS(0), 0);
        keybd_event(0x41, 0, KEYBD_EVENT_FLAGS(0), 0);
        keybd_event(0x41, 0, KEYEVENTF_KEYUP, 0);
        keybd_event(0x5B, 0, KEYEVENTF_KEYUP, 0);
    }
}

// -------------------- Config Persistence --------------------

#[derive(Clone, Copy)]
pub struct DockConfig {
    pub enabled: bool,
    pub zoom: f32,
    pub auto_hide: bool,
}

impl Default for DockConfig {
    fn default() -> Self {
        Self { enabled: true, zoom: 1.65, auto_hide: true }
    }
}

pub fn load_dock_config() -> DockConfig {
    let mut cfg = DockConfig::default();
    let Some(dir) = data_dir() else { return cfg };
    let Ok(text) = std::fs::read_to_string(dir.join("dock.json")) else { return cfg };
    for line in text.lines() {
        if let Some((k, v)) = line.split_once('=') {
            match k.trim() {
                "enabled" => cfg.enabled = v.trim() != "0",
                "auto_hide" => cfg.auto_hide = v.trim() != "0",
                "zoom" => if let Ok(z) = v.trim().parse::<f32>() { cfg.zoom = z.clamp(1.0, 2.0); },
                _ => {}
            }
        }
    }
    cfg
}

pub fn save_dock_config(cfg: &DockConfig) {
    let Some(dir) = data_dir() else { return };
    let _ = std::fs::create_dir_all(&dir);
    let body = format!(
        "enabled={}\nzoom={:.2}\nauto_hide={}\n",
        if cfg.enabled { 1 } else { 0 },
        cfg.zoom.clamp(1.0, 2.0),
        if cfg.auto_hide { 1 } else { 0 }
    );
    let _ = std::fs::write(dir.join("dock.json"), body);
    let dock_cls = to_wide("WallpaperEngine1MacDock");
    unsafe {
        if let Ok(dh) = FindWindowW(PCWSTR(dock_cls.as_ptr()), PCWSTR::null()) {
            if !dh.0.is_null() {
                let _ = PostMessageW(Some(dh), WM_DOCK_RELOAD, WPARAM(0), LPARAM(0));
            }
        }
    }
}

// -------------------- Spring --------------------

#[derive(Clone, Copy, Default)]
struct Spring {
    value: f32,
    vel: f32,
    target: f32,
}

impl Spring {
    fn at(v: f32) -> Self { Self { value: v, vel: 0.0, target: v } }

    fn step(&mut self, dt: f32, stiffness: f32, damping: f32) -> bool {
        let dt = dt.clamp(0.001, 0.033);
        let force = stiffness * (self.target - self.value) - damping * self.vel;
        self.vel += force * dt;
        self.value += self.vel * dt;
        let settled = (self.target - self.value).abs() < 0.004 && self.vel.abs() < 0.025;
        if settled {
            self.value = self.target;
            self.vel = 0.0;
            false
        } else {
            true
        }
    }
}

// -------------------- Items & Cached Window Discovery --------------------

#[derive(Clone)]
enum DockAction {
    StartMenu,
    App { target: String, match_exe: String, hwnd: Option<HWND> },
    Running { hwnd: HWND },
    SearchHub,
    QuickSettings,
    Divider,
}

#[derive(Clone)]
struct DockItem {
    name: String,
    icon_path: String,
    action: DockAction,
    running: bool,
    focused: bool,
    scale: Spring,
    bounce: Spring,
}

impl DockItem {
    fn pinned(name: &str, target: &str, match_exe: &str) -> Self {
        Self {
            name: name.into(),
            icon_path: target.into(),
            action: DockAction::App { target: target.into(), match_exe: match_exe.to_ascii_lowercase(), hwnd: None },
            running: false,
            focused: false,
            scale: Spring::at(1.0),
            bounce: Spring::at(0.0),
        }
    }

    fn is_divider(&self) -> bool { matches!(self.action, DockAction::Divider) }
    fn is_clock(&self) -> bool { matches!(self.action, DockAction::QuickSettings) }
}

pub(crate) struct RunningWin {
    pub hwnd: HWND,
    pub exe_path: String,
    pub exe_name: String,
    pub clean_name: String,
    pub focused: bool,
}

fn query_exe_path(pid: u32) -> Option<String> {
    let h = unsafe { OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) }.ok()?;
    let mut buf = vec![0u16; 512];
    let mut len = buf.len() as u32;
    let ok = unsafe { QueryFullProcessImageNameW(h, PROCESS_NAME_WIN32, PWSTR(buf.as_mut_ptr()), &mut len) }.is_ok();
    unsafe { let _ = CloseHandle(h); }
    if !ok || len == 0 { return None; }
    Some(String::from_utf16_lossy(&buf[..len as usize]))
}

struct EnumCtx<'a> {
    own_pid: u32,
    fg: HWND,
    pid_cache: &'a mut HashMap<u32, Option<(String, String, String)>>,
    out: Vec<RunningWin>,
}

unsafe extern "system" fn enum_windows_cb(hwnd: HWND, lparam: LPARAM) -> BOOL {
    let ctx = &mut *(lparam.0 as *mut EnumCtx);
    if !IsWindowVisible(hwnd).as_bool() { return BOOL(1); }
    let ex = GetWindowLongW(hwnd, GWL_EXSTYLE) as u32;
    if (ex & WS_EX_TOOLWINDOW.0) != 0 { return BOOL(1); }
    if GetAncestor(hwnd, GA_ROOTOWNER) != hwnd { return BOOL(1); }
    let mut cloaked: u32 = 0;
    if DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, (&mut cloaked as *mut u32).cast(), std::mem::size_of::<u32>() as u32).is_ok() && cloaked != 0 {
        return BOOL(1);
    }
    let tlen = GetWindowTextLengthW(hwnd);
    if tlen <= 0 { return BOOL(1); }
    let mut pid: u32 = 0;
    let _ = GetWindowThreadProcessId(hwnd, Some(&mut pid));
    if pid == 0 || pid == ctx.own_pid { return BOOL(1); }

    let mut cls_buf = [0u16; 48];
    let clen = GetClassNameW(hwnd, &mut cls_buf) as usize;
    let cls = String::from_utf16_lossy(&cls_buf[..clen]);
    if matches!(cls.as_str(), "Progman" | "WorkerW" | "Shell_TrayWnd" | "Windows.UI.Core.CoreWindow") {
        return BOOL(1);
    }

    let cached = ctx.pid_cache.entry(pid).or_insert_with(|| {
        let exe_path = query_exe_path(pid)?;
        let exe_name = Path::new(&exe_path).file_name().and_then(|s| s.to_str())?.to_ascii_lowercase();
        if matches!(
            exe_name.as_str(),
            "textinputhost.exe" | "searchhost.exe" | "startmenuexperiencehost.exe"
                | "shellexperiencehost.exe" | "lockapp.exe" | "wallpaperengine1.runtime.exe"
                | "applicationframehost.exe"
        ) {
            return None;
        }
        let stem = Path::new(&exe_path).file_stem().and_then(|s| s.to_str()).unwrap_or("App");
        let clean = if stem.eq_ignore_ascii_case("code") {
            "VS Code".into()
        } else if stem.eq_ignore_ascii_case("windowsterminal") {
            "Terminal".into()
        } else if stem.eq_ignore_ascii_case("wallpaperengine1") {
            "Wallpaper Engine".into()
        } else if stem.eq_ignore_ascii_case("explorer") {
            "File Explorer".into()
        } else {
            stem.to_string()
        };
        Some((exe_path, exe_name, clean))
    });

    if let Some((exe_path, exe_name, clean_name)) = cached.clone() {
        let mut tbuf = [0u16; 32];
        let got = GetWindowTextW(hwnd, &mut tbuf) as usize;
        if got > 0 && String::from_utf16_lossy(&tbuf[..got]).trim() == "Program Manager" {
            return BOOL(1);
        }
        ctx.out.push(RunningWin { hwnd, exe_path, exe_name, clean_name, focused: hwnd == ctx.fg });
    }
    BOOL(1)
}

pub(crate) fn enumerate_open_apps() -> Vec<RunningWin> {
    let mut cache = HashMap::with_capacity(32);
    let mut ctx = EnumCtx {
        own_pid: std::process::id(),
        fg: unsafe { GetForegroundWindow() },
        pid_cache: &mut cache,
        out: Vec::with_capacity(16),
    };
    unsafe { let _ = EnumWindows(Some(enum_windows_cb), LPARAM((&mut ctx as *mut EnumCtx) as isize)); }
    let mut seen = HashSet::new();
    ctx.out.into_iter().filter(|w| seen.insert(w.exe_name.clone())).collect()
}

fn clock_and_battery() -> (String, String) {
    let st = unsafe { GetLocalTime() };
    let h12 = match st.wHour % 12 { 0 => 12, h => h };
    let ap = if st.wHour >= 12 { "PM" } else { "AM" };
    let time = format!("{:02}:{:02} {}", h12, st.wMinute, ap);
    let mut sps = SYSTEM_POWER_STATUS::default();
    let bat = if unsafe { GetSystemPowerStatus(&mut sps) }.is_ok() && sps.BatteryLifePercent <= 100 {
        format!("{}{}%", if sps.ACLineStatus == 1 { "+" } else { "" }, sps.BatteryLifePercent)
    } else {
        "AC".into()
    };
    (time, bat)
}

// -------------------- Dock State --------------------

struct DockInner {
    hwnd: HWND,
    cfg: DockConfig,
    prism_active: bool,
    theme: u8,
    mica_accent: u32,
    dpi: u32,
    pinned_cache: Vec<DockItem>,
    pid_cache: HashMap<u32, Option<(String, String, String)>>,
    items: Vec<DockItem>,
    icons: IconAtlas,
    label_fmt: Option<IDWriteTextFormat>,
    clock_fmt: Option<IDWriteTextFormat>,
    hovering: bool,
    mouse_x: f32,
    hovered_idx: Option<usize>,
    drag_hover_idx: Option<usize>,
    drag_hover_since: Option<Instant>,
    prism_phase: f32,
    reveal: Spring,
    label_alpha: Spring,
    toast_text: String,
    toast_until: Option<Instant>,
    last_sig: u64,
    last_minute: u16,
    last_tick: Instant,
    anim_on: bool,
    mem_dc: HDC,
    hbmp: HBITMAP,
    dib_w: i32,
    dib_h: i32,
    win_x: i32,
    win_y: i32,
    mon_bottom: i32,
    item_rects: Vec<(usize, D2D_RECT_F)>,
}

impl DockInner {
    fn new() -> Self {
        let mut s = Self {
            hwnd: HWND::default(),
            cfg: load_dock_config(),
            prism_active: false,
            theme: load_theme(),
            mica_accent: windows_accent_rgb(),
            dpi: 96,
            pinned_cache: Vec::new(),
            pid_cache: HashMap::with_capacity(64),
            items: Vec::new(),
            icons: IconAtlas::new(),
            label_fmt: None,
            clock_fmt: None,
            hovering: false,
            mouse_x: CANVAS_W * 0.5,
            hovered_idx: None,
            drag_hover_idx: None,
            drag_hover_since: None,
            prism_phase: 0.0,
            reveal: Spring::at(1.0),
            label_alpha: Spring::at(0.0),
            toast_text: String::new(),
            toast_until: None,
            last_sig: 0,
            last_minute: 99,
            last_tick: Instant::now(),
            anim_on: false,
            mem_dc: HDC::default(),
            hbmp: HBITMAP::default(),
            dib_w: 0,
            dib_h: 0,
            win_x: 0,
            win_y: 0,
            mon_bottom: 1080,
            item_rects: Vec::with_capacity(24),
        };
        s.refresh_pinned_cache();
        s.rebuild_items();
        s
    }

    fn refresh_pinned_cache(&mut self) {
        let candidates = [
            ("Blender 5.3", r"shell:AppsFolder\{6D809377-6AF0-444B-8957-A3773F02200E}\Blender Foundation\Blender 5.3\blender-launcher.exe", "blender.exe"),
            ("Steam", r"shell:AppsFolder\{7C5A40EF-A0FB-4BFC-874A-C0F2E0B9FA8E}\Steam\Steam.exe", "steam.exe"),
            ("Discord", r"shell:AppsFolder\com.squirrel.Discord.Discord", "discord.exe"),
            ("WhatsApp", r"shell:AppsFolder\5319275A.WhatsAppDesktop_cv1g1gvanyjgm!App", "whatsapp.exe"),
            ("Chrome", r"shell:AppsFolder\Chrome", "chrome.exe"),
            ("Gemini", r"shell:AppsFolder\com.google.gemini.windows", "gemini.exe"),
            ("NitroSense", r"shell:AppsFolder\ULICTekInc.NitroSenseforNotebook_nt9dgb7efx6bt!NitroSense", "nitrosense.exe"),
            ("File Explorer", "explorer.exe", "explorer.exe"),
        ];
        self.pinned_cache = candidates
            .into_iter()
            .filter(|(_, target, _)| target_exists(target))
            .map(|(n, t, exe)| DockItem::pinned(n, t, exe))
            .collect();
    }

    fn rebuild_items(&mut self) -> u64 {
        if self.pid_cache.len() > 160 { self.pid_cache.clear(); }
        let mut ctx = EnumCtx {
            own_pid: std::process::id(),
            fg: unsafe { GetForegroundWindow() },
            pid_cache: &mut self.pid_cache,
            out: Vec::with_capacity(24),
        };
        unsafe { let _ = EnumWindows(Some(enum_windows_cb), LPARAM((&mut ctx as *mut EnumCtx) as isize)); }

        let old_items = std::mem::take(&mut self.items);
        let find_springs = |key: &str| -> (Spring, Spring) {
            old_items
                .iter()
                .find(|it| it.icon_path == key || it.name == key)
                .map(|it| (it.scale, it.bounce))
                .unwrap_or((Spring::at(1.0), Spring::at(0.0)))
        };

        let mut list = Vec::with_capacity(20);
        let (ssc, sbn) = find_springs("Start");
        list.push(DockItem {
            name: "Start".into(),
            icon_path: String::new(),
            action: DockAction::StartMenu,
            running: false,
            focused: false,
            scale: ssc,
            bounce: sbn,
        });
        list.push(DockItem { name: String::new(), icon_path: String::new(), action: DockAction::Divider, running: false, focused: false, scale: Spring::at(1.0), bounce: Spring::at(0.0) });

        let mut matched_exes = HashSet::new();
        let mut sig: u64 = (self.theme as u64) << 56 | ((self.cfg.zoom * 100.0) as u64) << 40;

        for mut item in self.pinned_cache.clone() {
            let (sc, bn) = find_springs(&item.icon_path);
            item.scale = sc;
            item.bounce = bn;
            if let DockAction::App { match_exe, hwnd, .. } = &mut item.action {
                if let Some(rw) = ctx.out.iter().find(|w| w.exe_name == *match_exe) {
                    item.running = true;
                    item.focused = rw.focused;
                    *hwnd = Some(rw.hwnd);
                    matched_exes.insert(rw.exe_name.clone());
                    sig = sig.wrapping_mul(31).wrapping_add(rw.hwnd.0 as usize as u64 ^ if rw.focused { 1 } else { 0 });
                }
            }
            list.push(item);
        }

        let mut extras: Vec<DockItem> = Vec::new();
        let mut seen_extra = HashSet::new();
        for rw in ctx.out {
            if matched_exes.contains(&rw.exe_name) || !seen_extra.insert(rw.exe_name.clone()) { continue; }
            if extras.len() >= 6 { break; }
            sig = sig.wrapping_mul(31).wrapping_add(rw.hwnd.0 as usize as u64 ^ if rw.focused { 3 } else { 0 });
            let (sc, bn) = find_springs(&rw.exe_path);
            extras.push(DockItem {
                name: rw.clean_name,
                icon_path: rw.exe_path,
                action: DockAction::Running { hwnd: rw.hwnd },
                running: true,
                focused: rw.focused,
                scale: sc,
                bounce: bn,
            });
        }
        if !extras.is_empty() {
            list.push(DockItem { name: String::new(), icon_path: String::new(), action: DockAction::Divider, running: false, focused: false, scale: Spring::at(1.0), bounce: Spring::at(0.0) });
            list.extend(extras);
        }

        list.push(DockItem { name: String::new(), icon_path: String::new(), action: DockAction::Divider, running: false, focused: false, scale: Spring::at(1.0), bounce: Spring::at(0.0) });
        let (qsc, qbn) = find_springs("Search Hub");
        list.push(DockItem { name: "Search Hub".into(), icon_path: String::new(), action: DockAction::SearchHub, running: false, focused: false, scale: qsc, bounce: qbn });
        list.push(DockItem { name: "Quick Settings".into(), icon_path: String::new(), action: DockAction::QuickSettings, running: false, focused: false, scale: Spring::at(1.0), bounce: Spring::at(0.0) });

        self.items = list;
        sig
    }

    fn position_window(&mut self) {
        self.dpi = unsafe { GetDpiForWindow(self.hwnd) }.max(96);
        let scale = self.dpi as f32 / 96.0;
        let hmon = unsafe { MonitorFromPoint(POINT { x: 0, y: 0 }, MONITOR_DEFAULTTOPRIMARY) };
        let mut mi = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
        let _ = unsafe { GetMonitorInfoW(hmon, &mut mi) };
        let mon_w = mi.rcMonitor.right - mi.rcMonitor.left;
        let px_w = (CANVAS_W * scale).round() as i32;
        let px_h = (CANVAS_H * scale).round() as i32;
        self.mon_bottom = mi.rcMonitor.bottom;
        self.win_x = mi.rcMonitor.left + (mon_w - px_w) / 2;
        self.win_y = mi.rcMonitor.bottom - px_h;
    }

    fn free_dib(&mut self) {
        self.icons.release_bitmaps();
        unsafe {
            if !self.hbmp.0.is_null() { let _ = DeleteObject(HGDIOBJ(self.hbmp.0)); self.hbmp = HBITMAP::default(); }
            if !self.mem_dc.0.is_null() { let _ = DeleteDC(self.mem_dc); self.mem_dc = HDC::default(); }
        }
        self.dib_w = 0;
        self.dib_h = 0;
    }

    fn ensure_dib(&mut self, w: i32, h: i32) -> bool {
        if self.dib_w == w && self.dib_h == h && !self.mem_dc.0.is_null() && !self.hbmp.0.is_null() { return true; }
        self.free_dib();
        let dc = unsafe { CreateCompatibleDC(None) };
        if dc.0.is_null() { return false; }
        let bmi = BITMAPINFO {
            bmiHeader: BITMAPINFOHEADER {
                biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                biWidth: w, biHeight: -h, biPlanes: 1, biBitCount: 32, biCompression: BI_RGB.0,
                ..Default::default()
            },
            ..Default::default()
        };
        let mut bits: *mut c_void = std::ptr::null_mut();
        let Ok(hbmp) = (unsafe { CreateDIBSection(Some(dc), &bmi, DIB_RGB_COLORS, &mut bits, None, 0) }) else {
            unsafe { let _ = DeleteDC(dc); }
            return false;
        };
        unsafe { let _ = SelectObject(dc, HGDIOBJ(hbmp.0)); }
        self.mem_dc = dc;
        self.hbmp = hbmp;
        self.dib_w = w;
        self.dib_h = h;
        true
    }

    fn start_anim(&mut self) {
        if !self.anim_on && !self.hwnd.0.is_null() {
            self.last_tick = Instant::now();
            unsafe { let _ = SetTimer(Some(self.hwnd), TIMER_ANIM, 16, None); }
            self.anim_on = true;
        }
    }

    fn stop_anim(&mut self) {
        if self.anim_on && !self.hwnd.0.is_null() {
            unsafe { let _ = KillTimer(Some(self.hwnd), TIMER_ANIM); }
            self.anim_on = false;
        }
    }

    fn reload_config(&mut self) {
        self.cfg = load_dock_config();
        self.theme = load_theme();
        self.mica_accent = windows_accent_rgb();
        let should_run = self.cfg.enabled && is_prism_taskbar_mode();
        if !should_run {
            self.prism_active = false;
            self.stop_anim();
            set_windows_taskbar_hidden(false);
            unsafe { let _ = ShowWindow(self.hwnd, SW_HIDE); }
            self.free_dib();
        } else {
            self.prism_active = true;
            set_windows_taskbar_hidden(true);
            self.position_window();
            self.refresh_pinned_cache();
            self.last_sig = self.rebuild_items();
            let covered = app_occupies_bottom(self.hwnd) && !is_user_dragging();
            self.reveal.target = if self.cfg.auto_hide && covered { 0.0 } else { 1.0 };
            unsafe {
                let _ = ShowWindow(self.hwnd, SW_SHOWNOACTIVATE);
                let _ = SetWindowPos(self.hwnd, Some(HWND_TOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
            }
            self.start_anim();
        }
    }

    fn show_toast(&mut self, msg: String) {
        self.toast_text = msg;
        self.toast_until = Some(Instant::now() + Duration::from_millis(1200));
        self.start_anim();
    }

    fn poll_housekeeping(&mut self) {
        let should_run = load_dock_config().enabled && is_prism_taskbar_mode();
        if should_run != self.prism_active {
            self.reload_config();
            return;
        }
        if !self.prism_active {
            return;
        }

        // Drag-aware: keep Dock alive while dragging/copying, and spring-load hovered open app!
        let dragging = is_user_dragging();
        if dragging {
            let mut pt = POINT::default();
            if unsafe { GetCursorPos(&mut pt) }.is_ok() {
                if pt.y >= self.mon_bottom - 68 {
                    let scale = self.dpi as f32 / 96.0;
                    let lx = (pt.x - self.win_x) as f32 / scale;
                    let ly = (pt.y - self.win_y) as f32 / scale;
                    self.mouse_x = lx;
                    self.reveal.target = 1.0;
                    let hit = self.hit_icon(lx, ly.max(CANVAS_H - 28.0));
                    if hit != self.drag_hover_idx {
                        self.drag_hover_idx = hit;
                        self.drag_hover_since = hit.map(|_| Instant::now());
                    } else if let (Some(idx), Some(since)) = (self.drag_hover_idx, self.drag_hover_since) {
                        if since.elapsed() >= Duration::from_millis(450) {
                            self.drag_hover_since = None;
                            if let Some(it) = self.items.get(idx) {
                                match it.action {
                                    DockAction::Running { hwnd } => bring_window_forward(hwnd),
                                    DockAction::App { hwnd: Some(hw), .. } => bring_window_forward(hw),
                                    _ => {}
                                }
                            }
                        }
                    }
                    self.start_anim();
                    return;
                }
            }
        } else {
            self.drag_hover_idx = None;
            self.drag_hover_since = None;
        }

        if self.hovering { return; }

        let new_theme = load_theme();
        let new_cfg = load_dock_config();
        if new_theme != self.theme || (new_cfg.zoom - self.cfg.zoom).abs() > 0.01 {
            self.reload_config();
            return;
        }
        set_windows_taskbar_hidden(true);

        let st = unsafe { GetLocalTime() };
        let minute_changed = st.wMinute != self.last_minute;
        self.last_minute = st.wMinute;

        let covered = self.cfg.auto_hide && app_occupies_bottom(self.hwnd) && !dragging;
        let want_rev = if covered { 0.0 } else { 1.0 };
        let sig = self.rebuild_items() ^ if covered { 0xA5A5 } else { 0 };
        if sig != self.last_sig || minute_changed || (self.reveal.target - want_rev).abs() > 0.01 {
            self.last_sig = sig;
            self.reveal.target = want_rev;
            unsafe {
                let _ = SetWindowPos(self.hwnd, Some(HWND_TOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
            }
            self.start_anim();
        }
    }

    fn tick_anim(&mut self) {
        if !self.prism_active { self.stop_anim(); return; }
        let now = Instant::now();
        let dt = now.duration_since(self.last_tick).as_secs_f32().clamp(0.001, 0.033);
        self.last_tick = now;

        let dragging = is_user_dragging();
        if self.hovering || dragging {
            self.reveal.target = 1.0;
        } else if self.cfg.auto_hide && app_occupies_bottom(self.hwnd) {
            self.reveal.target = 0.0;
        } else {
            self.reveal.target = 1.0;
        }

        // Flow animated Optical Prism light rays smoothly while hovering
        if self.hovering {
            self.prism_phase += dt * 1.65;
        }

        let mut base_w = DOCK_PAD_X * 2.0;
        for (idx, it) in self.items.iter().enumerate() {
            if idx > 0 { base_w += ICON_GAP; }
            base_w += if it.is_divider() { 5.0 } else if it.is_clock() { CLOCK_W } else { BASE_ICON };
        }
        let start_x = (CANVAS_W - base_w) * 0.5 + DOCK_PAD_X;
        let mut cursor_x = start_x;
        let radius = 104.0_f32;
        let max_zoom = self.cfg.zoom.clamp(1.0, 2.0);

        for it in &mut self.items {
            let w = if it.is_divider() { 5.0 } else if it.is_clock() { CLOCK_W } else { BASE_ICON };
            let center = cursor_x + w * 0.5;
            if self.hovering && !it.is_divider() && !it.is_clock() && self.reveal.value > 0.5 {
                let dist = (self.mouse_x - center).abs();
                if dist < radius {
                    let t = (1.0 - dist / radius).clamp(0.0, 1.0);
                    let wave = 0.5 - 0.5 * (t * std::f32::consts::PI).cos();
                    it.scale.target = 1.0 + (max_zoom - 1.0) * wave;
                } else {
                    it.scale.target = 1.0;
                }
            } else {
                it.scale.target = 1.0;
            }
            cursor_x += w + ICON_GAP;
        }

        self.label_alpha.target = if self.hovering && self.hovered_idx.is_some() && self.reveal.value > 0.7 { 1.0 } else { 0.0 };

        let mut moving = self.hovering; // Keep flowing Prism rays at 60 FPS ONLY while hovering!
        moving |= self.reveal.step(dt, 360.0, 29.0);
        moving |= self.label_alpha.step(dt, 460.0, 30.0);
        for it in &mut self.items {
            moving |= it.scale.step(dt, 480.0, 30.0);
            moving |= it.bounce.step(dt, 380.0, 17.0);
        }

        if let Some(until) = self.toast_until {
            if now >= until { self.toast_until = None; self.toast_text.clear(); } else { moving = true; }
        }

        self.render();
        if !moving { self.stop_anim(); }
    }

    fn draw_label(&mut self, target: &ID2D1DCRenderTarget, dwrite: &IDWriteFactory, brush: &ID2D1SolidColorBrush, text: &str, rect: D2D_RECT_F, rgb: u32, alpha: f32) {
        let fmt = self.label_fmt.get_or_insert_with(|| {
            let font = to_wide("Segoe UI");
            let locale = to_wide("en-us");
            let f = unsafe {
                dwrite.CreateTextFormat(PCWSTR(font.as_ptr()), None, DWRITE_FONT_WEIGHT_SEMI_BOLD, DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, 11.0, PCWSTR(locale.as_ptr()))
            }.unwrap();
            unsafe {
                let _ = f.SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
                let _ = f.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
                let _ = f.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
                let trim = DWRITE_TRIMMING { granularity: DWRITE_TRIMMING_GRANULARITY_CHARACTER, delimiter: 0, delimiterCount: 0 };
                let _ = f.SetTrimming(&trim, None);
            }
            f
        });
        let c = color_f(rgb, alpha);
        let wide: Vec<u16> = text.encode_utf16().collect();
        unsafe {
            brush.SetColor(&c);
            target.DrawText(&wide, &*fmt, &rect, brush, D2D1_DRAW_TEXT_OPTIONS_CLIP, DWRITE_MEASURING_MODE_NATURAL);
        }
    }

    fn draw_clock(&mut self, target: &ID2D1DCRenderTarget, dwrite: &IDWriteFactory, brush: &ID2D1SolidColorBrush, rect: D2D_RECT_F, fg: u32, dim: u32, alpha: f32) {
        let fmt = self.clock_fmt.get_or_insert_with(|| {
            let font = to_wide("Cascadia Mono");
            let locale = to_wide("en-us");
            let f = unsafe {
                dwrite.CreateTextFormat(PCWSTR(font.as_ptr()), None, DWRITE_FONT_WEIGHT_SEMI_BOLD, DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, 10.6, PCWSTR(locale.as_ptr()))
            }.unwrap();
            unsafe {
                let _ = f.SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
                let _ = f.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
                let _ = f.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
            }
            f
        });
        let (time_s, bat_s) = clock_and_battery();
        let top_r = D2D_RECT_F { left: rect.left, top: rect.top + 3.0, right: rect.right, bottom: rect.top + 20.0 };
        let bot_r = D2D_RECT_F { left: rect.left, top: rect.top + 20.0, right: rect.right, bottom: rect.bottom - 2.0 };
        let t_w: Vec<u16> = time_s.encode_utf16().collect();
        let b_w: Vec<u16> = bat_s.encode_utf16().collect();
        let c1 = color_f(fg, alpha);
        let c2 = color_f(dim, 0.9 * alpha);
        unsafe {
            brush.SetColor(&c1);
            target.DrawText(&t_w, &*fmt, &top_r, brush, D2D1_DRAW_TEXT_OPTIONS_CLIP, DWRITE_MEASURING_MODE_NATURAL);
            brush.SetColor(&c2);
            target.DrawText(&b_w, &*fmt, &bot_r, brush, D2D1_DRAW_TEXT_OPTIONS_CLIP, DWRITE_MEASURING_MODE_NATURAL);
        }
    }

    fn render(&mut self) {
        let Some((_, dwrite, target, brush, gen)) = d2d_shared::acquire() else { return };
        let scale = self.dpi as f32 / 96.0;
        let px_w = (CANVAS_W * scale).round() as i32;
        let px_h = (CANVAS_H * scale).round() as i32;
        if !self.ensure_dib(px_w, px_h) { return; }
        let bind_rect = RECT { left: 0, top: 0, right: px_w, bottom: px_h };
        if unsafe { target.BindDC(self.mem_dc, &bind_rect) }.is_err() {
            d2d_shared::invalidate_target();
            return;
        }

        let glass_bg = 0x090B10_u32;
        let accent = 0x38BDF8_u32;
        let rim = 0x93C5FD_u32;
        let dim = 0x94A3B8_u32;
        let rev = self.reveal.value.clamp(0.0, 1.0);
        self.item_rects.clear();

        unsafe {
            target.BeginDraw();
            target.SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
            target.SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE);
            target.SetTransform(&Matrix3x2 { M11: scale, M12: 0.0, M21: 0.0, M22: scale, M31: 0.0, M32: 0.0 });
            target.Clear(Some(&D2D1_COLOR_F { r: 0.0, g: 0.0, b: 0.0, a: 0.0 }));
        }

        if rev < 0.05 {
            // Invisible 6px bottom-edge hit sensor so moving mouse to bottom edge glides Dock smoothly over any app
            fill_rr(&target, &brush, D2D_RECT_F { left: CANVAS_W * 0.5 - 260.0, top: CANVAS_H - 6.0, right: CANVAS_W * 0.5 + 260.0, bottom: CANVAS_H }, 3.0, glass_bg, 0.015);
            // Subtle 2px optical Prism hairline sliver
            fill_rr(&target, &brush, D2D_RECT_F { left: CANVAS_W * 0.5 - 52.0, top: CANVAS_H - 2.5, right: CANVAS_W * 0.5 + 52.0, bottom: CANVAS_H - 0.5 }, 1.0, accent, 0.42);
        } else {
            let mut total_w = DOCK_PAD_X * 2.0;
            for (idx, it) in self.items.iter().enumerate() {
                if idx > 0 { total_w += ICON_GAP; }
                total_w += if it.is_divider() { 5.0 } else if it.is_clock() { CLOCK_W } else { BASE_ICON * it.scale.value };
            }
            let total_w = total_w.min(CANVAS_W - 16.0);
            let slide_y = (1.0 - rev) * 58.0;
            let dock_bottom = CANVAS_H - 6.0 + slide_y;
            let dock_top = dock_bottom - DOCK_H;
            let dock_left = (CANVAS_W - total_w) * 0.5;
            let dock_right = dock_left + total_w;
            let dock_r = D2D_RECT_F { left: dock_left, top: dock_top, right: dock_right, bottom: dock_bottom };

            // Grounded shadow + Smoked Crystal Optical Prism Glass (blends cleanly over apps!)
            fill_rr(&target, &brush, D2D_RECT_F { left: dock_r.left + 2.0, top: dock_r.top + 3.0, right: dock_r.right - 2.0, bottom: dock_r.bottom + 4.0 }, DOCK_RADIUS, 0x000000, 0.40 * rev);
            fill_rr(&target, &brush, dock_r, DOCK_RADIUS, glass_bg, 0.78 * rev);
            let norm = ((self.mouse_x - dock_left) / total_w.max(1.0)).clamp(0.0, 1.0);
            draw_optical_prism_animated(&target, &brush, dock_r, DOCK_RADIUS, rev, if self.hovering { norm } else { 0.5 }, self.prism_phase);

            let mut x = dock_left + DOCK_PAD_X;
            let icon_baseline = dock_bottom - 8.0;
            let mut hovered_label: Option<(String, f32, f32)> = None;

            for i in 0..self.items.len() {
                if self.items[i].is_divider() {
                    let c = color_f(rim, 0.24 * rev);
                    unsafe {
                        brush.SetColor(&c);
                        target.DrawLine(Vector2 { X: x + 2.5, Y: dock_top + 10.0 }, Vector2 { X: x + 2.5, Y: dock_bottom - 10.0 }, &brush, 1.0, None);
                    }
                    x += 5.0 + ICON_GAP;
                    continue;
                }
                if self.items[i].is_clock() {
                    let cr = D2D_RECT_F { left: x, top: dock_top + 5.0, right: x + CLOCK_W, bottom: dock_bottom - 5.0 };
                    self.item_rects.push((i, cr));
                    let hov = self.hovered_idx == Some(i);
                    if hov { fill_rr(&target, &brush, cr, 8.0, 0xFFFFFF, 0.12 * rev); }
                    self.draw_clock(&target, &dwrite, &brush, cr, 0xF8FAFC, dim, rev);
                    if hov { hovered_label = Some(("Quick Settings".into(), (cr.left + cr.right) * 0.5, dock_top - 8.0)); }
                    x += CLOCK_W + ICON_GAP;
                    continue;
                }

                let sc = self.items[i].scale.value;
                let bounce_y = self.items[i].bounce.value.max(0.0);
                let sz = BASE_ICON * sc;
                let left = x;
                let right = x + sz;
                let bottom = icon_baseline - (sc - 1.0) * 11.0 - bounce_y;
                let top = bottom - sz;
                let ir = D2D_RECT_F { left, top, right, bottom };
                self.item_rects.push((i, D2D_RECT_F { left: left - 3.0, top: top - 5.0, right: right + 3.0, bottom: dock_bottom + 4.0 }));

                match &self.items[i].action {
                    DockAction::StartMenu => {
                        fill_rr(&target, &brush, ir, 8.0, 0x161B26, 0.94 * rev);
                        stroke_rr(&target, &brush, ir, 8.0, accent, 0.60 * rev, 1.1);
                        let pad = sz * 0.25;
                        let gap = (sz * 0.08).max(2.0);
                        let tile = (sz - pad * 2.0 - gap) * 0.5;
                        for (gx, gy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                            let px = ir.left + pad + gx as f32 * (tile + gap);
                            let py = ir.top + pad + gy as f32 * (tile + gap);
                            fill_rr(&target, &brush, D2D_RECT_F { left: px, top: py, right: px + tile, bottom: py + tile }, 2.0, accent, 0.96 * rev);
                        }
                    }
                    DockAction::SearchHub => {
                        fill_rr(&target, &brush, ir, 8.0, 0x161B26, 0.94 * rev);
                        stroke_rr(&target, &brush, ir, 8.0, accent, 0.60 * rev, 1.1);
                        let cx = (ir.left + ir.right) * 0.5;
                        let cy = (ir.top + ir.bottom) * 0.5;
                        let r = sz * 0.19;
                        let wc = color_f(0xFFFFFF, rev);
                        unsafe {
                            brush.SetColor(&wc);
                            target.DrawEllipse(&D2D1_ELLIPSE { point: Vector2 { X: cx - r * 0.2, Y: cy - r * 0.2 }, radiusX: r, radiusY: r }, &brush, 1.6, None);
                            target.DrawLine(Vector2 { X: cx + r * 0.45, Y: cy + r * 0.45 }, Vector2 { X: cx + r * 1.15, Y: cy + r * 1.15 }, &brush, 1.8, None);
                        }
                    }
                    _ => {
                        let icon_path = self.items[i].icon_path.clone();
                        if let Some(bmp) = self.icons.get(&target, gen, &icon_path, 64) {
                            unsafe { target.DrawBitmap(&bmp, Some(&ir), rev, D2D1_BITMAP_INTERPOLATION_MODE_LINEAR, None); }
                        } else {
                            fill_rr(&target, &brush, ir, 8.0, 0x262A34, 0.92 * rev);
                            let code: String = self.items[i].name.chars().take(2).collect();
                            self.draw_label(&target, &dwrite, &brush, &code, ir, 0xFFFFFF, rev);
                        }
                    }
                }

                if self.items[i].running {
                    let cx = (left + right) * 0.5;
                    let dw = if self.items[i].focused { 12.0 } else { 4.5 };
                    fill_rr(&target, &brush, D2D_RECT_F { left: cx - dw * 0.5, top: dock_bottom - 5.0, right: cx + dw * 0.5, bottom: dock_bottom - 2.0 }, 1.5, if self.items[i].focused { accent } else { 0xD0D5DD }, (if self.items[i].focused { 0.96 } else { 0.65 }) * rev);
                }
                if self.hovered_idx == Some(i) {
                    hovered_label = Some((self.items[i].name.clone(), (left + right) * 0.5, top - 7.0));
                }
                x += sz + ICON_GAP;
            }

            let la = self.label_alpha.value.clamp(0.0, 1.0) * rev;
            if let Some((text, cx, bottom_y)) = hovered_label {
                if la > 0.05 && !text.is_empty() {
                    let pw = (text.len() as f32 * 7.2 + 22.0).clamp(60.0, 180.0);
                    let ph = 22.0;
                    let pr = D2D_RECT_F {
                        left: (cx - pw * 0.5).clamp(6.0, CANVAS_W - pw - 6.0),
                        top: (bottom_y - ph).max(2.0),
                        right: (cx + pw * 0.5).clamp(pw + 6.0, CANVAS_W - 6.0),
                        bottom: bottom_y.max(24.0),
                    };
                    fill_rr(&target, &brush, pr, 8.0, glass_bg, 0.92 * la);
                    stroke_rr(&target, &brush, pr, 8.0, rim, 0.30 * la, 1.0);
                    self.draw_label(&target, &dwrite, &brush, &text, pr, 0xF8FAFC, la);
                }
            }

            if !self.toast_text.is_empty() {
                let tw = 156.0;
                let tr = D2D_RECT_F { left: CANVAS_W * 0.5 - tw * 0.5, top: 2.0, right: CANVAS_W * 0.5 + tw * 0.5, bottom: 25.0 };
                fill_rr(&target, &brush, tr, 8.0, glass_bg, 0.95);
                stroke_rr(&target, &brush, tr, 8.0, accent, 0.60, 1.0);
                let msg = self.toast_text.clone();
                self.draw_label(&target, &dwrite, &brush, &msg, tr, 0xFFFFFF, 1.0);
            }
        }

        if unsafe { target.EndDraw(None, None) }.is_err() {
            d2d_shared::invalidate_target();
            return;
        }
        let pt_dst = POINT { x: self.win_x, y: self.win_y };
        let sz = SIZE { cx: px_w, cy: px_h };
        let pt_src = POINT { x: 0, y: 0 };
        let blend = BLENDFUNCTION { BlendOp: 0, BlendFlags: 0, SourceConstantAlpha: 255, AlphaFormat: 1 };
        let _ = unsafe { UpdateLayeredWindow(self.hwnd, None, Some(&pt_dst), Some(&sz), Some(self.mem_dc), Some(&pt_src), COLORREF(0), Some(&blend), ULW_ALPHA) };
    }

    fn hit_icon(&self, x: f32, y: f32) -> Option<usize> {
        for &(idx, r) in &self.item_rects {
            if x >= r.left && x <= r.right && y >= r.top && y <= r.bottom { return Some(idx); }
        }
        None
    }

    fn on_mouse_move(&mut self, x: f32) {
        let mut track = TRACKMOUSEEVENT { cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32, dwFlags: TME_LEAVE, hwndTrack: self.hwnd, dwHoverTime: 0 };
        unsafe { let _ = TrackMouseEvent(&mut track); }
        self.hovering = true;
        self.mouse_x = x;
        self.hovered_idx = self.hit_icon(x, CANVAS_H - 22.0);
        self.start_anim();
    }

    fn on_click(&mut self, x: f32, y: f32) {
        let Some(idx) = self.hit_icon(x, y) else { return };
        if let Some(it) = self.items.get_mut(idx) {
            if !it.is_clock() { it.bounce.vel = 220.0; }
        }
        let action = self.items.get(idx).map(|i| i.action.clone());
        match action {
            Some(DockAction::StartMenu) => press_win_key(),
            Some(DockAction::QuickSettings) => open_quick_settings(),
            Some(DockAction::SearchHub) => {
                let title = to_wide("Wallpaper Engine 1.0 controller");
                unsafe {
                    if let Ok(rt) = FindWindowW(PCWSTR::null(), PCWSTR(title.as_ptr())) {
                        if !rt.0.is_null() {
                            let _ = PostMessageW(Some(rt), 0x0312, WPARAM(6), LPARAM(0));
                        }
                    }
                }
            }
            Some(DockAction::Running { hwnd }) => focus_or_toggle_window(hwnd),
            Some(DockAction::App { target, hwnd, .. }) => {
                if let Some(hw) = hwnd {
                    focus_or_toggle_window(hw);
                } else if !target_exists(&target) {
                    self.refresh_pinned_cache();
                    self.rebuild_items();
                } else if target.starts_with("shell:") {
                    let _ = shell_open(HWND::default(), "open", r"C:\Windows\explorer.exe", &target);
                } else {
                    let _ = shell_open(HWND::default(), "open", &target, "");
                }
            }
            _ => {}
        }
        self.start_anim();
    }

    fn on_wheel(&mut self, delta: i16) {
        self.cfg.zoom = (self.cfg.zoom + if delta > 0 { 0.10 } else { -0.10 }).clamp(1.0, 2.0);
        save_dock_config(&self.cfg);
        self.show_toast(format!("Dock Zoom {:.1}\u{00D7}", self.cfg.zoom));
    }

    fn on_right_click(&mut self) {
        self.cfg.zoom = if self.cfg.zoom < 1.25 { 1.35 } else if self.cfg.zoom < 1.50 { 1.65 } else if self.cfg.zoom < 1.85 { 1.95 } else { 1.00 };
        save_dock_config(&self.cfg);
        self.show_toast(format!("Dock Zoom {:.1}\u{00D7}", self.cfg.zoom));
    }
}

pub(crate) fn bring_window_forward(hwnd: HWND) {
    unsafe {
        if IsIconic(hwnd).as_bool() {
            let _ = ShowWindow(hwnd, SW_RESTORE);
        }
        let _ = SetForegroundWindow(hwnd);
    }
}

fn focus_or_toggle_window(hwnd: HWND) {
    unsafe {
        if IsIconic(hwnd).as_bool() {
            let _ = ShowWindow(hwnd, SW_RESTORE);
            let _ = SetForegroundWindow(hwnd);
        } else if GetForegroundWindow() == hwnd {
            let _ = ShowWindow(hwnd, SW_MINIMIZE);
        } else {
            let _ = SetForegroundWindow(hwnd);
        }
    }
}

fn fill_rr(target: &ID2D1DCRenderTarget, brush: &ID2D1SolidColorBrush, rect: D2D_RECT_F, radius: f32, rgb: u32, alpha: f32) {
    let c = color_f(rgb, alpha);
    unsafe {
        brush.SetColor(&c);
        target.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect, radiusX: radius, radiusY: radius }, brush);
    }
}

fn stroke_rr(target: &ID2D1DCRenderTarget, brush: &ID2D1SolidColorBrush, rect: D2D_RECT_F, radius: f32, rgb: u32, alpha: f32, width: f32) {
    let c = color_f(rgb, alpha);
    unsafe {
        brush.SetColor(&c);
        target.DrawRoundedRectangle(&D2D1_ROUNDED_RECT { rect, radiusX: radius, radiusY: radius }, brush, width, None);
    }
}

unsafe extern "system" fn dock_wndproc(hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    let ptr = GetWindowLongPtrW(hwnd, GWLP_USERDATA) as *mut DockInner;
    if ptr.is_null() { return DefWindowProcW(hwnd, msg, wparam, lparam); }
    let state = &mut *ptr;
    match msg {
        WM_ERASEBKGND => LRESULT(1),
        WM_ENDSESSION => {
            set_windows_taskbar_hidden(false);
            LRESULT(0)
        }
        WM_DOCK_RELOAD => { state.reload_config(); LRESULT(0) }
        WM_TIMER if wparam.0 == TIMER_ANIM => { state.tick_anim(); LRESULT(0) }
        WM_TIMER if wparam.0 == TIMER_POLL => { state.poll_housekeeping(); LRESULT(0) }
        WM_MOUSEMOVE => {
            let scale = state.dpi as f32 / 96.0;
            state.on_mouse_move((lparam.0 & 0xFFFF) as i16 as f32 / scale);
            LRESULT(0)
        }
        WM_MOUSELEAVE_CODE => { state.hovering = false; state.hovered_idx = None; state.start_anim(); LRESULT(0) }
        WM_LBUTTONDOWN => LRESULT(0),
        WM_LBUTTONUP => {
            let scale = state.dpi as f32 / 96.0;
            state.on_click((lparam.0 & 0xFFFF) as i16 as f32 / scale, ((lparam.0 >> 16) & 0xFFFF) as i16 as f32 / scale);
            LRESULT(0)
        }
        WM_RBUTTONUP => { state.on_right_click(); LRESULT(0) }
        WM_MOUSEWHEEL => { state.on_wheel(((wparam.0 >> 16) as u16) as i16); LRESULT(0) }
        _ => DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

pub struct MacDockOverlay {
    inner: Box<DockInner>,
}

impl Default for MacDockOverlay {
    fn default() -> Self { Self::new() }
}

impl MacDockOverlay {
    pub fn new() -> Self { Self { inner: Box::new(DockInner::new()) } }

    pub fn notify_reload(&mut self) {
        if !self.inner.hwnd.0.is_null() {
            unsafe { let _ = PostMessageW(Some(self.inner.hwnd), WM_DOCK_RELOAD, WPARAM(0), LPARAM(0)); }
        }
    }

    pub fn start(&mut self) {
        if !self.inner.hwnd.0.is_null() { return; }
        let cls = to_wide("WallpaperEngine1MacDock");
        let title = to_wide("Wallpaper Engine 1.0 Liquid Dock");
        let hinst = unsafe { GetModuleHandleW(PCWSTR::null()).map(|m| HINSTANCE(m.0)).unwrap_or_default() };
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(dock_wndproc),
            hInstance: hinst,
            hCursor: unsafe { LoadCursorW(None, IDC_ARROW).unwrap_or_default() },
            lpszClassName: PCWSTR(cls.as_ptr()),
            ..Default::default()
        };
        unsafe { let _ = RegisterClassExW(&wc); }
        let Ok(hwnd) = (unsafe {
            CreateWindowExW(
                WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
                PCWSTR(cls.as_ptr()), PCWSTR(title.as_ptr()), WS_POPUP,
                0, 0, 960, 112, None, None, Some(hinst), None,
            )
        }) else { return; };
        let raw_ptr: *mut DockInner = &mut *self.inner;
        unsafe {
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, raw_ptr as isize);
            let _ = SetTimer(Some(hwnd), TIMER_POLL, 350, None);
        }
        self.inner.hwnd = hwnd;
        self.inner.reload_config();
    }
}

impl Drop for MacDockOverlay {
    fn drop(&mut self) {
        set_windows_taskbar_hidden(false);
        self.inner.stop_anim();
        if !self.inner.hwnd.0.is_null() {
            unsafe {
                let _ = KillTimer(Some(self.inner.hwnd), TIMER_POLL);
                SetWindowLongPtrW(self.inner.hwnd, GWLP_USERDATA, 0);
                let _ = DestroyWindow(self.inner.hwnd);
            }
            self.inner.hwnd = HWND::default();
        }
        self.inner.free_dib();
    }
}
'@
WriteUtf8 "crates\litewall-win\src\mac_dock.rs" $macDockRs

Write-Host "[3/6] Upgrading smart_hud.rs (UPWARD hover expansion, live Desktop->Live Stats toggles, Prism auto-hide)..." -ForegroundColor Cyan
$smartHudRs = @'
//! Upward-Expanding Live Stats Telemetry Pill (Zero Overlap, Wired to Desktop -> Live Stats).
//! - Default compact state: 2 metrics (first 2 enabled, default CPU & RAM) in a fixed 142px pill.
//! - Hover state: smoothly springs UPWARDS to reveal ALL enabled metrics from taskbar-hud.json!
//! - Auto-hides cleanly with apps in Prism mode and glides up with animated Prism rainbow refraction on hover.

use crate::d2d_shared;
use crate::fileio;
use crate::mac_dock::{app_occupies_bottom, is_prism_taskbar_mode, is_user_dragging};
use crate::search_hub::{
    color_f, data_dir, draw_optical_prism_animated, load_theme, windows_accent_rgb, THEME_MICA,
    THEME_NITRO, THEME_PRISM,
};
use crate::strings::to_wide;
use std::ffi::c_void;
use std::time::Instant;
use windows::core::PCWSTR;
use windows::Win32::Foundation::{
    COLORREF, FILETIME, HINSTANCE, HWND, LPARAM, LRESULT, POINT, RECT, SIZE, WPARAM,
};
use windows::Win32::Graphics::Direct2D::Common::{D2D1_COLOR_F, D2D_RECT_F};
use windows::Win32::Graphics::Direct2D::{
    ID2D1DCRenderTarget, ID2D1SolidColorBrush, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE,
    D2D1_DRAW_TEXT_OPTIONS_CLIP, D2D1_ROUNDED_RECT, D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE,
};
use windows::Win32::Graphics::DirectWrite::{
    IDWriteFactory, IDWriteTextFormat, IDWriteTypography, DWRITE_FONT_FEATURE,
    DWRITE_FONT_FEATURE_TAG_SLASHED_ZERO, DWRITE_FONT_STRETCH_NORMAL, DWRITE_FONT_STYLE_NORMAL,
    DWRITE_FONT_WEIGHT_SEMI_BOLD, DWRITE_MEASURING_MODE_NATURAL, DWRITE_PARAGRAPH_ALIGNMENT_CENTER,
    DWRITE_TEXT_ALIGNMENT_CENTER, DWRITE_TEXT_ALIGNMENT_LEADING, DWRITE_TEXT_ALIGNMENT_TRAILING,
    DWRITE_TEXT_RANGE, DWRITE_WORD_WRAPPING_NO_WRAP,
};
use windows::Win32::Graphics::Gdi::{
    BI_RGB, BITMAPINFO, BITMAPINFOHEADER, BLENDFUNCTION, CreateCompatibleDC, CreateDIBSection,
    DIB_RGB_COLORS, DeleteDC, DeleteObject, GetMonitorInfoW, HBITMAP, HDC, HGDIOBJ, MONITORINFO,
    MONITOR_DEFAULTTOPRIMARY, MonitorFromPoint, SelectObject,
};
use windows::Win32::NetworkManagement::IpHelper::{FreeMibTable, GetIfTable2, MIB_IF_TABLE2};
use windows::Win32::Storage::FileSystem::GetDiskFreeSpaceExW;
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Power::{GetSystemPowerStatus, SYSTEM_POWER_STATUS};
use windows::Win32::System::SystemInformation::{GlobalMemoryStatusEx, MEMORYSTATUSEX};
use windows::Win32::System::Threading::GetSystemTimes;
use windows::Win32::UI::HiDpi::GetDpiForWindow;
use windows::Win32::UI::Input::KeyboardAndMouse::{TME_LEAVE, TRACKMOUSEEVENT, TrackMouseEvent};
use windows::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DefWindowProcW, DestroyWindow, GetWindowLongPtrW, GWLP_USERDATA,
    HWND_TOPMOST, IDC_ARROW, KillTimer, LoadCursorW, PostMessageW, RegisterClassExW, SetTimer,
    SetWindowLongPtrW, SetWindowPos, ShowWindow, SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOSIZE, SW_HIDE,
    SW_SHOWNOACTIVATE, ULW_ALPHA, UpdateLayeredWindow, WM_ERASEBKGND, WM_MOUSEMOVE, WM_TIMER,
    WNDCLASSEXW, WS_EX_LAYERED, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_POPUP,
};
use windows_numerics::{Matrix3x2, Vector2};

const WM_MOUSELEAVE_CODE: u32 = 0x02A3;
const WM_HUD_RELOAD: u32 = 0x8001;
const TIMER_ANIM: usize = 91;
const TIMER_SAMPLE: usize = 92;

const CANVAS_W: f32 = 152.0;
const CANVAS_H: f32 = 246.0;
const PILL_W: f32 = 142.0;
const COLLAPSED_H: f32 = 38.0;

#[derive(Clone, Copy, PartialEq, Eq)]
struct HudCfg {
    enabled: bool,
    show_cpu: bool,
    show_ram: bool,
    show_gpu: bool,
    show_net: bool,
    show_ssd: bool,
    avoid_widgets: bool,
    refresh_ms: u32,
}

impl Default for HudCfg {
    fn default() -> Self {
        Self {
            enabled: true,
            show_cpu: true,
            show_ram: true,
            show_gpu: true,
            show_net: true,
            show_ssd: true,
            avoid_widgets: true,
            refresh_ms: 2000,
        }
    }
}

fn load_hud_cfg() -> HudCfg {
    let mut cfg = HudCfg::default();
    let Some(dir) = data_dir() else { return cfg };
    let Ok(j) = fileio::read_json(&dir.join("taskbar-hud.json"), 64 * 1024) else { return cfg };
    cfg.enabled = j.bool_field("enabled").unwrap_or(true);
    cfg.show_cpu = j.bool_field("show_cpu").unwrap_or(true);
    cfg.show_ram = j.bool_field("show_ram").unwrap_or(true);
    cfg.show_gpu = j.bool_field("show_gpu").unwrap_or(true);
    cfg.show_net = j.bool_field("show_net").unwrap_or(true);
    cfg.show_ssd = j.bool_field("show_ssd").unwrap_or(true);
    cfg.avoid_widgets = j.bool_field("avoid_widgets").unwrap_or(true);
    cfg.refresh_ms = (j.f64_field("refresh_ms").unwrap_or(2000.0) as u32).clamp(500, 4000);
    cfg
}

fn ft_u64(ft: FILETIME) -> u64 {
    ((ft.dwHighDateTime as u64) << 32) | (ft.dwLowDateTime as u64)
}

fn net_totals() -> (u64, u64) {
    let mut ptr: *mut MIB_IF_TABLE2 = std::ptr::null_mut();
    let err = unsafe { GetIfTable2(&mut ptr) };
    if err.0 != 0 || ptr.is_null() { return (0, 0); }
    let mut rx = 0u64;
    let mut tx = 0u64;
    unsafe {
        let count = (*ptr).NumEntries as usize;
        let rows = std::slice::from_raw_parts((*ptr).Table.as_ptr(), count);
        for r in rows {
            if r.OperStatus.0 == 1 && r.Type != 24 {
                rx = rx.saturating_add(r.InOctets);
                tx = tx.saturating_add(r.OutOctets);
            }
        }
        FreeMibTable(ptr.cast());
    }
    (rx, tx)
}

fn fmt_rate(bps: u64) -> String {
    if bps >= 1_048_576 {
        format!("{:.1}M/s", bps as f64 / 1_048_576.0)
    } else {
        format!("{}K/s", bps / 1024)
    }
}

struct MetricRow {
    label: &'static str,
    value: String,
    pct: Option<f32>,
}

struct HudInner {
    hwnd: HWND,
    dpi: u32,
    cfg: HudCfg,
    theme: u8,
    prism_mode: bool,
    mica_accent: u32,
    hovering: bool,
    expand: f32,
    expand_vel: f32,
    reveal: f32,
    reveal_vel: f32,
    prism_phase: f32,
    last_tick: Instant,
    anim_on: bool,
    // Metrics
    prev_idle: u64,
    prev_total: u64,
    prev_rx: u64,
    prev_tx: u64,
    prev_sample: Instant,
    cpu_pct: u32,
    ram_pct: u32,
    ram_used_gb: f32,
    ram_tot_gb: f32,
    net_down: String,
    net_up: String,
    ssd_free_gb: u32,
    bat_pct: u32,
    on_ac: bool,
    // Cached DirectWrite
    lbl_fmt: Option<IDWriteTextFormat>,
    val_fmt: Option<IDWriteTextFormat>,
    row_lbl_fmt: Option<IDWriteTextFormat>,
    row_val_fmt: Option<IDWriteTextFormat>,
    slashed: Option<IDWriteTypography>,
    // DIB
    mem_dc: HDC,
    hbmp: HBITMAP,
    dib_w: i32,
    dib_h: i32,
    win_x: i32,
    win_y: i32,
}

impl HudInner {
    fn new() -> Self {
        let (rx, tx) = net_totals();
        let mut s = Self {
            hwnd: HWND::default(),
            dpi: 96,
            cfg: load_hud_cfg(),
            theme: load_theme(),
            prism_mode: is_prism_taskbar_mode(),
            mica_accent: windows_accent_rgb(),
            hovering: false,
            expand: 0.0,
            expand_vel: 0.0,
            reveal: 1.0,
            reveal_vel: 0.0,
            prism_phase: 0.0,
            last_tick: Instant::now(),
            anim_on: false,
            prev_idle: 0,
            prev_total: 0,
            prev_rx: rx,
            prev_tx: tx,
            prev_sample: Instant::now(),
            cpu_pct: 0,
            ram_pct: 0,
            ram_used_gb: 0.0,
            ram_tot_gb: 16.0,
            net_down: "0K/s".into(),
            net_up: "0K/s".into(),
            ssd_free_gb: 0,
            bat_pct: 100,
            on_ac: true,
            lbl_fmt: None,
            val_fmt: None,
            row_lbl_fmt: None,
            row_val_fmt: None,
            slashed: None,
            mem_dc: HDC::default(),
            hbmp: HBITMAP::default(),
            dib_w: 0,
            dib_h: 0,
            win_x: 12,
            win_y: 0,
        };
        s.sample_metrics(true);
        s
    }

    fn build_rows(&self) -> Vec<MetricRow> {
        let mut rows = Vec::with_capacity(6);
        if self.cfg.show_cpu {
            rows.push(MetricRow { label: "CPU", value: format!("{}%", self.cpu_pct), pct: Some(self.cpu_pct as f32 / 100.0) });
        }
        if self.cfg.show_ram {
            rows.push(MetricRow {
                label: "RAM",
                value: format!("{:.1}/{:.0}G", self.ram_used_gb, self.ram_tot_gb),
                pct: Some(self.ram_pct as f32 / 100.0),
            });
        }
        if self.cfg.show_gpu {
            // Eco-safe GPU/Power readout (never wakes RTX 5050 on battery!)
            rows.push(MetricRow {
                label: "GPU",
                value: if self.on_ac { "Ready".into() } else { "Eco".into() },
                pct: None,
            });
        }
        if self.cfg.show_net {
            rows.push(MetricRow { label: "NET DN", value: self.net_down.clone(), pct: None });
            rows.push(MetricRow { label: "NET UP", value: self.net_up.clone(), pct: None });
        }
        if self.cfg.show_ssd {
            rows.push(MetricRow { label: "SSD", value: format!("{}G", self.ssd_free_gb), pct: None });
        }
        rows.push(MetricRow {
            label: "BAT",
            value: format!("{}{}%", if self.on_ac { "+" } else { "" }, self.bat_pct),
            pct: Some(self.bat_pct as f32 / 100.0),
        });
        rows
    }

    fn compact_pair(&self) -> [(&'static str, String); 2] {
        let mut out = Vec::with_capacity(2);
        if self.cfg.show_cpu { out.push(("CPU", format!("{}%", self.cpu_pct))); }
        if self.cfg.show_ram && out.len() < 2 { out.push(("RAM", format!("{}%", self.ram_pct))); }
        if self.cfg.show_net && out.len() < 2 { out.push(("NET", self.net_down.clone())); }
        if self.cfg.show_ssd && out.len() < 2 { out.push(("SSD", format!("{}G", self.ssd_free_gb))); }
        while out.len() < 2 {
            out.push(("BAT", format!("{}%", self.bat_pct)));
        }
        [out[0].clone(), out[1].clone()]
    }

    fn sample_metrics(&mut self, include_all: bool) {
        let mut idle = FILETIME::default();
        let mut kernel = FILETIME::default();
        let mut user = FILETIME::default();
        if unsafe { GetSystemTimes(Some(&mut idle), Some(&mut kernel), Some(&mut user)) }.is_ok() {
            let id = ft_u64(idle);
            let tot = ft_u64(kernel).saturating_add(ft_u64(user));
            let dtot = tot.saturating_sub(self.prev_total);
            let did = id.saturating_sub(self.prev_idle);
            if dtot > 0 && self.prev_total > 0 {
                self.cpu_pct = ((dtot.saturating_sub(did) * 100) / dtot).min(100) as u32;
            }
            self.prev_idle = id;
            self.prev_total = tot;
        }

        let mut ms = MEMORYSTATUSEX { dwLength: std::mem::size_of::<MEMORYSTATUSEX>() as u32, ..Default::default() };
        if unsafe { GlobalMemoryStatusEx(&mut ms) }.is_ok() {
            self.ram_pct = ms.dwMemoryLoad.min(100);
            self.ram_tot_gb = (ms.ullTotalPhys as f64 / 1_073_741_824.0) as f32;
            self.ram_used_gb = ((ms.ullTotalPhys.saturating_sub(ms.ullAvailPhys)) as f64 / 1_073_741_824.0) as f32;
        }

        if include_all {
            let now = Instant::now();
            let secs = now.duration_since(self.prev_sample).as_secs_f64().max(0.25);
            let (rx, tx) = net_totals();
            if rx >= self.prev_rx && tx >= self.prev_tx {
                self.net_down = fmt_rate(((rx - self.prev_rx) as f64 / secs) as u64);
                self.net_up = fmt_rate(((tx - self.prev_tx) as f64 / secs) as u64);
            }
            self.prev_rx = rx;
            self.prev_tx = tx;
            self.prev_sample = now;

            let root = to_wide("C:\\");
            let mut avail = 0u64;
            let mut total = 0u64;
            if unsafe { GetDiskFreeSpaceExW(PCWSTR(root.as_ptr()), Some(&mut avail), Some(&mut total), None) }.is_ok() {
                self.ssd_free_gb = (avail / 1_073_741_824) as u32;
            }
            let mut sps = SYSTEM_POWER_STATUS::default();
            if unsafe { GetSystemPowerStatus(&mut sps) }.is_ok() {
                if sps.BatteryLifePercent <= 100 { self.bat_pct = sps.BatteryLifePercent as u32; }
                self.on_ac = sps.ACLineStatus == 1;
            }
        }
    }

    fn position_window(&mut self) {
        self.dpi = unsafe { GetDpiForWindow(self.hwnd) }.max(96);
        let scale = self.dpi as f32 / 96.0;
        let hmon = unsafe { MonitorFromPoint(POINT { x: 0, y: 0 }, MONITOR_DEFAULTTOPRIMARY) };
        let mut mi = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
        let _ = unsafe { GetMonitorInfoW(hmon, &mut mi) };
        let left_dip = if !self.prism_mode && self.cfg.avoid_widgets { 154.0 } else { 12.0 };
        let px_h = (CANVAS_H * scale).round() as i32;
        self.win_x = mi.rcMonitor.left + (left_dip * scale).round() as i32;
        self.win_y = mi.rcMonitor.bottom - px_h;
    }

    fn free_dib(&mut self) {
        unsafe {
            if !self.hbmp.0.is_null() { let _ = DeleteObject(HGDIOBJ(self.hbmp.0)); self.hbmp = HBITMAP::default(); }
            if !self.mem_dc.0.is_null() { let _ = DeleteDC(self.mem_dc); self.mem_dc = HDC::default(); }
        }
        self.dib_w = 0;
        self.dib_h = 0;
    }

    fn ensure_dib(&mut self, w: i32, h: i32) -> bool {
        if self.dib_w == w && self.dib_h == h && !self.mem_dc.0.is_null() && !self.hbmp.0.is_null() { return true; }
        self.free_dib();
        let dc = unsafe { CreateCompatibleDC(None) };
        if dc.0.is_null() { return false; }
        let bmi = BITMAPINFO {
            bmiHeader: BITMAPINFOHEADER {
                biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                biWidth: w, biHeight: -h, biPlanes: 1, biBitCount: 32, biCompression: BI_RGB.0,
                ..Default::default()
            },
            ..Default::default()
        };
        let mut bits: *mut c_void = std::ptr::null_mut();
        let Ok(hbmp) = (unsafe { CreateDIBSection(Some(dc), &bmi, DIB_RGB_COLORS, &mut bits, None, 0) }) else {
            unsafe { let _ = DeleteDC(dc); }
            return false;
        };
        unsafe { let _ = SelectObject(dc, HGDIOBJ(hbmp.0)); }
        self.mem_dc = dc;
        self.hbmp = hbmp;
        self.dib_w = w;
        self.dib_h = h;
        true
    }

    fn start_anim(&mut self) {
        if !self.anim_on && !self.hwnd.0.is_null() {
            self.last_tick = Instant::now();
            unsafe { let _ = SetTimer(Some(self.hwnd), TIMER_ANIM, 16, None); }
            self.anim_on = true;
        }
    }

    fn stop_anim(&mut self) {
        if self.anim_on && !self.hwnd.0.is_null() {
            unsafe { let _ = KillTimer(Some(self.hwnd), TIMER_ANIM); }
            self.anim_on = false;
        }
    }

    fn reload_config(&mut self) {
        let old_rate = self.cfg.refresh_ms;
        self.cfg = load_hud_cfg();
        self.theme = load_theme();
        self.prism_mode = is_prism_taskbar_mode();
        self.mica_accent = windows_accent_rgb();
        if !self.cfg.enabled {
            self.stop_anim();
            unsafe { let _ = ShowWindow(self.hwnd, SW_HIDE); }
            self.free_dib();
            return;
        }
        if self.cfg.refresh_ms != old_rate && !self.hwnd.0.is_null() {
            unsafe { let _ = SetTimer(Some(self.hwnd), TIMER_SAMPLE, self.cfg.refresh_ms, None); }
        }
        self.position_window();
        unsafe {
            let _ = ShowWindow(self.hwnd, SW_SHOWNOACTIVATE);
            let _ = SetWindowPos(self.hwnd, Some(HWND_TOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        }
        self.start_anim();
    }

    fn tick_anim(&mut self) {
        if !self.cfg.enabled { self.stop_anim(); return; }
        let now = Instant::now();
        let dt = now.duration_since(self.last_tick).as_secs_f32().clamp(0.001, 0.033);
        self.last_tick = now;

        let auto_hidden = self.prism_mode && app_occupies_bottom(self.hwnd) && !is_user_dragging();
        let rev_target = if self.hovering || !auto_hidden { 1.0 } else { 0.0 };
        let exp_target = if self.hovering { 1.0 } else { 0.0 };

        if self.hovering {
            self.prism_phase += dt * 1.65;
        }

        let f1 = 360.0 * (rev_target - self.reveal) - 29.0 * self.reveal_vel;
        self.reveal_vel += f1 * dt;
        self.reveal += self.reveal_vel * dt;
        let rev_done = (rev_target - self.reveal).abs() < 0.004 && self.reveal_vel.abs() < 0.025;
        if rev_done { self.reveal = rev_target; self.reveal_vel = 0.0; }

        let f2 = 380.0 * (exp_target - self.expand) - 29.0 * self.expand_vel;
        self.expand_vel += f2 * dt;
        self.expand += self.expand_vel * dt;
        let exp_done = (exp_target - self.expand).abs() < 0.004 && self.expand_vel.abs() < 0.025;
        if exp_done { self.expand = exp_target; self.expand_vel = 0.0; }

        self.render();
        if rev_done && exp_done && !self.hovering {
            self.stop_anim();
        }
    }

    fn ensure_formats(&mut self, dwrite: &IDWriteFactory) {
        let mk = |name: &str, size: f32, align| -> Option<IDWriteTextFormat> {
            let f_w = to_wide(name);
            let loc = to_wide("en-us");
            let f = unsafe {
                dwrite.CreateTextFormat(PCWSTR(f_w.as_ptr()), None, DWRITE_FONT_WEIGHT_SEMI_BOLD, DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, size, PCWSTR(loc.as_ptr()))
            }.ok()?;
            unsafe {
                let _ = f.SetTextAlignment(align);
                let _ = f.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
                let _ = f.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
            }
            Some(f)
        };
        if self.lbl_fmt.is_none() { self.lbl_fmt = mk("Segoe UI", 8.6, DWRITE_TEXT_ALIGNMENT_CENTER); }
        if self.val_fmt.is_none() { self.val_fmt = mk("Cascadia Mono", 11.2, DWRITE_TEXT_ALIGNMENT_CENTER); }
        if self.row_lbl_fmt.is_none() { self.row_lbl_fmt = mk("Segoe UI", 9.6, DWRITE_TEXT_ALIGNMENT_LEADING); }
        if self.row_val_fmt.is_none() { self.row_val_fmt = mk("Cascadia Mono", 10.6, DWRITE_TEXT_ALIGNMENT_TRAILING); }
        if self.slashed.is_none() {
            if let Ok(t) = unsafe { dwrite.CreateTypography() } {
                let _ = unsafe { t.AddFontFeature(DWRITE_FONT_FEATURE { nameTag: DWRITE_FONT_FEATURE_TAG_SLASHED_ZERO, parameter: 1 }) };
                self.slashed = Some(t);
            }
        }
    }

    fn draw_mono(&self, target: &ID2D1DCRenderTarget, dwrite: &IDWriteFactory, brush: &ID2D1SolidColorBrush, fmt: &IDWriteTextFormat, text: &str, x: f32, y: f32, w: f32, h: f32, rgb: u32, alpha: f32) {
        let wide: Vec<u16> = text.encode_utf16().collect();
        let c = color_f(rgb, alpha);
        if let Ok(layout) = unsafe { dwrite.CreateTextLayout(&wide, fmt, w.max(1.0), h.max(1.0)) } {
            if let Some(typo) = &self.slashed {
                let _ = unsafe { layout.SetTypography(typo, DWRITE_TEXT_RANGE { startPosition: 0, length: wide.len() as u32 }) };
            }
            unsafe {
                brush.SetColor(&c);
                target.DrawTextLayout(Vector2 { X: x, Y: y }, &layout, brush, D2D1_DRAW_TEXT_OPTIONS_CLIP);
            }
        }
    }

    fn render(&mut self) {
        if !self.cfg.enabled { return; }
        let Some((_, dwrite, target, brush, _)) = d2d_shared::acquire() else { return };
        self.ensure_formats(&dwrite);
        let scale = self.dpi as f32 / 96.0;
        let px_w = (CANVAS_W * scale).round() as i32;
        let px_h = (CANVAS_H * scale).round() as i32;
        if !self.ensure_dib(px_w, px_h) { return; }

        let bind_rect = RECT { left: 0, top: 0, right: px_w, bottom: px_h };
        if unsafe { target.BindDC(self.mem_dc, &bind_rect) }.is_err() {
            d2d_shared::invalidate_target();
            return;
        }

        let use_prism = self.prism_mode || self.theme == THEME_PRISM;
        let (bg, rim, accent, dim, fg) = if use_prism {
            (0x090B10_u32, 0x93C5FD_u32, 0x38BDF8_u32, 0x94A3B8_u32, 0xF8FAFC_u32)
        } else {
            match self.theme {
                THEME_NITRO => (0x0E0A0C_u32, 0xE53935_u32, 0xE53935_u32, 0x9E8E91_u32, 0xF7F3F3_u32),
                THEME_MICA => (0x12161E_u32, self.mica_accent, self.mica_accent, 0x9AA6B5_u32, 0xF4F7FA_u32),
                _ => (0x0B0C0F_u32, 0xD8DCE3_u32, 0xF5F6F8_u32, 0x8C929D_u32, 0xF5F6F8_u32),
            }
        };

        let rev = self.reveal.value.clamp(0.0, 1.0);
        let exp = self.expand.clamp(0.0, 1.0);
        let rows = self.build_rows();
        let expanded_h = (COLLAPSED_H + 12.0 + rows.len() as f32 * 24.0).min(CANVAS_H - 12.0);
        let cur_h = COLLAPSED_H + (expanded_h - COLLAPSED_H) * exp;

        unsafe {
            target.BeginDraw();
            target.SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
            target.SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE);
            target.SetTransform(&Matrix3x2 { M11: scale, M12: 0.0, M21: 0.0, M22: scale, M31: 0.0, M32: 0.0 });
            target.Clear(Some(&D2D1_COLOR_F { r: 0.0, g: 0.0, b: 0.0, a: 0.0 }));
        }

        if rev < 0.05 {
            // Invisible bottom-left edge sensor + subtle 2px Prism sliver
            let sens = D2D_RECT_F { left: 4.0, top: CANVAS_H - 7.0, right: 4.0 + PILL_W, bottom: CANVAS_H };
            let sc = color_f(bg, 0.015);
            let lc = color_f(accent, 0.42);
            unsafe {
                brush.SetColor(&sc);
                target.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: sens, radiusX: 3.0, radiusY: 3.0 }, &brush);
                brush.SetColor(&lc);
                target.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: D2D_RECT_F { left: 26.0, top: CANVAS_H - 2.5, right: 120.0, bottom: CANVAS_H - 0.5 }, radiusX: 1.0, radiusY: 1.0 }, &brush);
            }
        } else {
            let slide_y = (1.0 - rev) * 44.0;
            let bottom = CANVAS_H - 6.0 + slide_y;
            let top = bottom - cur_h;
            let pill_r = D2D_RECT_F { left: 4.0, top, right: 4.0 + PILL_W, bottom };

            let bgc = color_f(bg, 0.84 * rev);
            unsafe {
                brush.SetColor(&bgc);
                target.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: pill_r, radiusX: 12.0, radiusY: 12.0 }, &brush);
            }

            if use_prism {
                draw_optical_prism_animated(&target, &brush, pill_r, 12.0, rev, 0.25 + 0.5 * exp, self.prism_phase);
            } else {
                let rc = color_f(rim, (if self.hovering { 0.46 } else { 0.22 }) * rev);
                unsafe {
                    brush.SetColor(&rc);
                    target.DrawRoundedRectangle(&D2D1_ROUNDED_RECT { rect: pill_r, radiusX: 12.0, radiusY: 12.0 }, &brush, 1.0, None);
                }
            }

            // Bottom base strip: always shows 2 compact metrics (CPU & RAM by default)
            let pair = self.compact_pair();
            let base_y = bottom - COLLAPSED_H;
            for (idx, (lbl, val)) in pair.iter().enumerate() {
                let x = pill_r.left + 6.0 + idx as f32 * 66.0;
                if let Some(lf) = &self.lbl_fmt {
                    let c = color_f(dim, 0.90 * rev);
                    let w: Vec<u16> = lbl.encode_utf16().collect();
                    let r = D2D_RECT_F { left: x, top: base_y + 4.0, right: x + 64.0, bottom: base_y + 15.0 };
                    unsafe {
                        brush.SetColor(&c);
                        target.DrawText(&w, lf, &r, &brush, D2D1_DRAW_TEXT_OPTIONS_CLIP, DWRITE_MEASURING_MODE_NATURAL);
                    }
                }
                if let Some(vf) = &self.val_fmt {
                    self.draw_mono(&target, &dwrite, &brush, vf, val, x, base_y + 15.0, 64.0, 18.0, fg, rev);
                }
            }

            // Upward-expanded full live telemetry drawer (never overlaps Dock!)
            let ea = ((exp - 0.16) / 0.84).clamp(0.0, 1.0) * rev;
            if ea > 0.03 {
                let div_c = color_f(rim, 0.20 * ea);
                unsafe {
                    brush.SetColor(&div_c);
                    target.DrawLine(
                        Vector2 { X: pill_r.left + 10.0, Y: base_y + 1.0 },
                        Vector2 { X: pill_r.right - 10.0, Y: base_y + 1.0 },
                        &brush, 1.0, None,
                    );
                }
                let mut ry = pill_r.top + 8.0;
                for row in &rows {
                    if ry + 20.0 > base_y { break; }
                    if let Some(lf) = &self.row_lbl_fmt {
                        let c = color_f(dim, 0.92 * ea);
                        let w: Vec<u16> = row.label.encode_utf16().collect();
                        let r = D2D_RECT_F { left: pill_r.left + 10.0, top: ry, right: pill_r.left + 66.0, bottom: ry + 18.0 };
                        unsafe {
                            brush.SetColor(&c);
                            target.DrawText(&w, lf, &r, &brush, D2D1_DRAW_TEXT_OPTIONS_CLIP, DWRITE_MEASURING_MODE_NATURAL);
                        }
                    }
                    if let Some(vf) = &self.row_val_fmt {
                        self.draw_mono(&target, &dwrite, &brush, vf, &row.value, pill_r.left + 60.0, ry, PILL_W - 70.0, 18.0, fg, ea);
                    }
                    if let Some(p) = row.pct {
                        let bar_bg = D2D_RECT_F { left: pill_r.left + 10.0, top: ry + 19.0, right: pill_r.right - 10.0, bottom: ry + 21.2 };
                        let fill_w = ((bar_bg.right - bar_bg.left) * p.clamp(0.0, 1.0)).max(2.0);
                        let bar_fg = D2D_RECT_F { left: bar_bg.left, top: bar_bg.top, right: bar_bg.left + fill_w, bottom: bar_bg.bottom };
                        let bc = color_f(0xFFFFFF, 0.10 * ea);
                        let fc = color_f(accent, 0.78 * ea);
                        unsafe {
                            brush.SetColor(&bc);
                            target.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: bar_bg, radiusX: 1.0, radiusY: 1.0 }, &brush);
                            brush.SetColor(&fc);
                            target.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: bar_fg, radiusX: 1.0, radiusY: 1.0 }, &brush);
                        }
                    }
                    ry += 24.0;
                }
            }
        }

        if unsafe { target.EndDraw(None, None) }.is_err() {
            d2d_shared::invalidate_target();
            return;
        }
        let pt_dst = POINT { x: self.win_x, y: self.win_y };
        let sz = SIZE { cx: px_w, cy: px_h };
        let pt_src = POINT { x: 0, y: 0 };
        let blend = BLENDFUNCTION { BlendOp: 0, BlendFlags: 0, SourceConstantAlpha: 255, AlphaFormat: 1 };
        let _ = unsafe { UpdateLayeredWindow(self.hwnd, None, Some(&pt_dst), Some(&sz), Some(self.mem_dc), Some(&pt_src), COLORREF(0), Some(&blend), ULW_ALPHA) };
    }
}

unsafe extern "system" fn hud_wndproc(hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    let ptr = GetWindowLongPtrW(hwnd, GWLP_USERDATA) as *mut HudInner;
    if ptr.is_null() { return DefWindowProcW(hwnd, msg, wparam, lparam); }
    let state = &mut *ptr;
    match msg {
        WM_ERASEBKGND => LRESULT(1),
        WM_HUD_RELOAD => { state.reload_config(); LRESULT(0) }
        WM_TIMER if wparam.0 == TIMER_ANIM => { state.tick_anim(); LRESULT(0) }
        WM_TIMER if wparam.0 == TIMER_SAMPLE => {
            let new_cfg = load_hud_cfg();
            let new_prism = is_prism_taskbar_mode();
            if new_cfg != state.cfg || new_prism != state.prism_mode {
                state.reload_config();
                return LRESULT(0);
            }
            if !state.cfg.enabled { return LRESULT(0); }
            state.sample_metrics(state.hovering);
            let auto_hidden = state.prism_mode && app_occupies_bottom(hwnd) && !is_user_dragging();
            let want_rev = if state.hovering || !auto_hidden { 1.0 } else { 0.0 };
            if (want_rev - state.reveal).abs() > 0.05 {
                state.start_anim();
            } else if state.reveal > 0.05 {
                state.render();
            }
            LRESULT(0)
        }
        WM_MOUSEMOVE => {
            let mut track = TRACKMOUSEEVENT { cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32, dwFlags: TME_LEAVE, hwndTrack: hwnd, dwHoverTime: 0 };
            unsafe { let _ = TrackMouseEvent(&mut track); }
            if !state.hovering {
                state.hovering = true;
                state.sample_metrics(true);
                state.start_anim();
            }
            LRESULT(0)
        }
        WM_MOUSELEAVE_CODE => {
            state.hovering = false;
            state.start_anim();
            LRESULT(0)
        }
        _ => DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

pub struct SmartHudOverlay {
    inner: Box<HudInner>,
}

impl Default for SmartHudOverlay {
    fn default() -> Self { Self::new() }
}

impl SmartHudOverlay {
    pub fn new() -> Self { Self { inner: Box::new(HudInner::new()) } }

    pub fn notify_reload(&mut self) {
        if !self.inner.hwnd.0.is_null() {
            unsafe { let _ = PostMessageW(Some(self.inner.hwnd), WM_HUD_RELOAD, WPARAM(0), LPARAM(0)); }
        }
    }

    pub fn start(&mut self) {
        if !self.inner.hwnd.0.is_null() { return; }
        let cls = to_wide("WallpaperEngine1SmartHud");
        let title = to_wide("Wallpaper Engine 1.0 Smart HUD");
        let hinst = unsafe { GetModuleHandleW(PCWSTR::null()).map(|m| HINSTANCE(m.0)).unwrap_or_default() };
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(hud_wndproc),
            hInstance: hinst,
            hCursor: unsafe { LoadCursorW(None, IDC_ARROW).unwrap_or_default() },
            lpszClassName: PCWSTR(cls.as_ptr()),
            ..Default::default()
        };
        unsafe { let _ = RegisterClassExW(&wc); }
        let Ok(hwnd) = (unsafe {
            CreateWindowExW(
                WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
                PCWSTR(cls.as_ptr()), PCWSTR(title.as_ptr()), WS_POPUP,
                12, 0, 152, 246, None, None, Some(hinst), None,
            )
        }) else { return; };
        let raw_ptr: *mut HudInner = &mut *self.inner;
        unsafe {
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, raw_ptr as isize);
            let _ = SetTimer(Some(hwnd), TIMER_SAMPLE, self.inner.cfg.refresh_ms, None);
        }
        self.inner.hwnd = hwnd;
        self.inner.reload_config();
    }
}

impl Drop for SmartHudOverlay {
    fn drop(&mut self) {
        self.inner.stop_anim();
        if !self.inner.hwnd.0.is_null() {
            unsafe {
                let _ = KillTimer(Some(self.inner.hwnd), TIMER_SAMPLE);
                SetWindowLongPtrW(self.inner.hwnd, GWLP_USERDATA, 0);
                let _ = DestroyWindow(self.inner.hwnd);
            }
            self.inner.hwnd = HWND::default();
        }
        self.inner.free_dib();
    }
}
'@
WriteUtf8 "crates\litewall-win\src\smart_hud.rs" $smartHudRs

Write-Host "[4/6] Creating Transparent Drag-Action Wheel (Copy / Move To / Properties / Share to Open Apps)..." -ForegroundColor Cyan
$dragWheelRs = @'
//! Transparent Drag-Action Wheel (0% idle CPU, wakes ONLY during native Windows file drags).
//! Drop files onto any of the 4 crystal slices:
//!   - Top: Copy to Clipboard (CF_HDROP)
//!   - Right: Move To... (modern Windows 11 folder picker on background thread)
//!   - Bottom: File Properties (native Windows Properties dialog)
//!   - Left: Share -> morphs into a radial ring of your open apps (click to focus & paste/send!)

use crate::app_icons::IconAtlas;
use crate::d2d_shared;
use crate::mac_dock::{bring_window_forward, enumerate_open_apps, RunningWin};
use crate::search_hub::{color_f, draw_optical_prism_animated};
use crate::strings::to_wide;
use std::ffi::c_void;
use std::path::Path;
use std::time::{Duration, Instant};
use windows::core::PCWSTR;
use windows::Win32::Foundation::{COLORREF, HINSTANCE, HWND, LPARAM, LRESULT, POINT, RECT, SIZE, WPARAM};
use windows::Win32::Graphics::Direct2D::Common::{D2D1_COLOR_F, D2D_RECT_F};
use windows::Win32::Graphics::Direct2D::{
    ID2D1DCRenderTarget, ID2D1SolidColorBrush, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE,
    D2D1_BITMAP_INTERPOLATION_MODE_LINEAR, D2D1_DRAW_TEXT_OPTIONS_CLIP, D2D1_ELLIPSE,
    D2D1_ROUNDED_RECT, D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE,
};
use windows::Win32::Graphics::DirectWrite::{
    IDWriteFactory, IDWriteTextFormat, DWRITE_FONT_STRETCH_NORMAL, DWRITE_FONT_STYLE_NORMAL,
    DWRITE_FONT_WEIGHT_SEMI_BOLD, DWRITE_MEASURING_MODE_NATURAL, DWRITE_PARAGRAPH_ALIGNMENT_CENTER,
    DWRITE_TEXT_ALIGNMENT_CENTER, DWRITE_TRIMMING, DWRITE_TRIMMING_GRANULARITY_CHARACTER,
    DWRITE_WORD_WRAPPING_NO_WRAP,
};
use windows::Win32::Graphics::Gdi::{
    BI_RGB, BITMAPINFO, BITMAPINFOHEADER, BLENDFUNCTION, CreateCompatibleDC, CreateDIBSection,
    DIB_RGB_COLORS, DeleteDC, DeleteObject, GetMonitorInfoW, HBITMAP, HDC, HGDIOBJ, MONITORINFO,
    MONITOR_DEFAULTTOPRIMARY, MonitorFromPoint, SelectObject,
};
use windows::Win32::System::Com::{
    CoCreateInstance, CoInitializeEx, CoTaskMemFree, CoUninitialize, CLSCTX_ALL,
    COINIT_APARTMENTTHREADED,
};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::UI::HiDpi::GetDpiForWindow;
use windows::Win32::UI::Input::KeyboardAndMouse::{
    GetAsyncKeyState, keybd_event, KEYBD_EVENT_FLAGS, KEYEVENTF_KEYUP,
};
use windows::Win32::UI::Shell::{
    FileOpenDialog, IFileOpenDialog, ShellExecuteExW, FOS_FORCEFILESYSTEM, FOS_PICKFOLDERS,
    SEE_MASK_INVOKEIDLIST, SHELLEXECUTEINFOW, SIGDN_FILESYSPATH,
};
use windows::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DefWindowProcW, DestroyWindow, FindWindowW, GetCursorPos, GetWindowLongPtrW,
    GWLP_USERDATA, HWND_TOPMOST, IDC_ARROW, IsWindowVisible, KillTimer, LoadCursorW,
    RegisterClassExW, SetTimer, SetWindowLongPtrW, SetWindowPos, ShowWindow, SWP_NOACTIVATE,
    SWP_NOMOVE, SWP_NOSIZE, SW_HIDE, SW_SHOWNOACTIVATE, ULW_ALPHA, UpdateLayeredWindow,
    WM_ERASEBKGND, WM_KEYDOWN, WM_LBUTTONUP, WM_MOUSEMOVE, WM_RBUTTONUP, WM_TIMER, WNDCLASSEXW,
    WS_EX_LAYERED, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_POPUP,
};
use windows_numerics::{Matrix3x2, Vector2};

const WM_DROPFILES: u32 = 0x0233;
const TIMER_WATCH: usize = 95;
const TIMER_ANIM: usize = 96;
const WHEEL_SIZE: f32 = 276.0;
const CF_HDROP: u32 = 15;
const GMEM_MOVEABLE_ZERO: u32 = 0x0042;

#[repr(C)]
struct DropFilesHeader {
    p_files: u32,
    pt_x: i32,
    pt_y: i32,
    f_nc: i32,
    f_wide: i32,
}

#[link(name = "shell32")]
extern "system" {
    fn DragAcceptFiles(hwnd: HWND, fAccept: i32);
    fn DragQueryFileW(hDrop: *mut c_void, iFile: u32, lpszFile: *mut u16, cch: u32) -> u32;
    fn DragQueryPoint(hDrop: *mut c_void, lppt: *mut POINT) -> i32;
    fn DragFinish(hDrop: *mut c_void);
}

#[link(name = "user32")]
extern "system" {
    fn OpenClipboard(hWndNewOwner: HWND) -> i32;
    fn EmptyClipboard() -> i32;
    fn SetClipboardData(uFormat: u32, hMem: *mut c_void) -> *mut c_void;
    fn CloseClipboard() -> i32;
}

#[link(name = "kernel32")]
extern "system" {
    fn GlobalAlloc(uFlags: u32, dwBytes: usize) -> *mut c_void;
    fn GlobalLock(hMem: *mut c_void) -> *mut c_void;
    fn GlobalUnlock(hMem: *mut c_void) -> i32;
}

fn copy_files_to_clipboard(paths: &[String]) -> bool {
    if paths.is_empty() { return false; }
    let mut wide_list: Vec<u16> = Vec::new();
    for p in paths {
        wide_list.extend(p.encode_utf16());
        wide_list.push(0);
    }
    wide_list.push(0);
    let hdr_sz = std::mem::size_of::<DropFilesHeader>();
    let total_bytes = hdr_sz + wide_list.len() * 2;
    unsafe {
        let hmem = GlobalAlloc(GMEM_MOVEABLE_ZERO, total_bytes);
        if hmem.is_null() { return false; }
        let ptr = GlobalLock(hmem) as *mut u8;
        if ptr.is_null() { return false; }
        let hdr = DropFilesHeader { p_files: hdr_sz as u32, pt_x: 0, pt_y: 0, f_nc: 0, f_wide: 1 };
        std::ptr::copy_nonoverlapping((&hdr as *const DropFilesHeader).cast::<u8>(), ptr, hdr_sz);
        std::ptr::copy_nonoverlapping(wide_list.as_ptr().cast::<u8>(), ptr.add(hdr_sz), wide_list.len() * 2);
        let _ = GlobalUnlock(hmem);
        if OpenClipboard(HWND::default()) == 0 { return false; }
        let _ = EmptyClipboard();
        let ok = !SetClipboardData(CF_HDROP, hmem).is_null();
        let _ = CloseClipboard();
        ok
    }
}

fn open_file_properties(path: &str) {
    let verb = to_wide("properties");
    let file = to_wide(path);
    let mut sei = SHELLEXECUTEINFOW {
        cbSize: std::mem::size_of::<SHELLEXECUTEINFOW>() as u32,
        fMask: SEE_MASK_INVOKEIDLIST,
        lpVerb: PCWSTR(verb.as_ptr()),
        lpFile: PCWSTR(file.as_ptr()),
        nShow: 5,
        ..Default::default()
    };
    unsafe { let _ = ShellExecuteExW(&mut sei); }
}

fn move_files_with_picker(paths: Vec<String>) {
    std::thread::spawn(move || {
        unsafe { let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED); }
        let dest_dir: Option<String> = (|| unsafe {
            let dlg: IFileOpenDialog = CoCreateInstance(&FileOpenDialog, None, CLSCTX_ALL).ok()?;
            let _ = dlg.SetOptions(FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM);
            dlg.Show(None).ok()?;
            let item = dlg.GetResult().ok()?;
            let pw = item.GetDisplayName(SIGDN_FILESYSPATH).ok()?;
            let s = pw.to_string().ok();
            CoTaskMemFree(Some(pw.0.cast()));
            s
        })();
        unsafe { CoUninitialize(); }
        if let Some(dest) = dest_dir {
            let dest_root = Path::new(&dest);
            for src in paths {
                let sp = Path::new(&src);
                let Some(fname) = sp.file_name() else { continue };
                let target = dest_root.join(fname);
                if std::fs::rename(sp, &target).is_err() && sp.is_file() {
                    if std::fs::copy(sp, &target).is_ok() {
                        let _ = std::fs::remove_file(sp);
                    }
                }
            }
        }
    });
}

fn share_files_to_window(paths: Vec<String>, target_hwnd: HWND) {
    if !copy_files_to_clipboard(&paths) { return; }
    bring_window_forward(target_hwnd);
    std::thread::spawn(move || {
        std::thread::sleep(Duration::from_millis(160));
        unsafe {
            keybd_event(0x11, 0, KEYBD_EVENT_FLAGS(0), 0); // Ctrl down
            keybd_event(0x56, 0, KEYBD_EVENT_FLAGS(0), 0); // V down
            keybd_event(0x56, 0, KEYEVENTF_KEYUP, 0);      // V up
            keybd_event(0x11, 0, KEYEVENTF_KEYUP, 0);      // Ctrl up
        }
    });
}

fn is_file_drag_active() -> bool {
    unsafe {
        if (GetAsyncKeyState(0x01) as u16 & 0x8000) == 0 {
            return false;
        }
        let cls = to_wide("SysDragImage");
        if let Ok(h) = FindWindowW(PCWSTR(cls.as_ptr()), PCWSTR::null()) {
            return !h.0.is_null() && IsWindowVisible(h).as_bool();
        }
    }
    false
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum WheelMode {
    Hidden,
    Actions,
    ShareTargets,
    Toast,
}

struct WheelInner {
    hwnd: HWND,
    dpi: u32,
    mode: WheelMode,
    open_val: f32,
    open_vel: f32,
    prism_phase: f32,
    hovered_idx: Option<usize>,
    dropped_files: Vec<String>,
    open_apps: Vec<RunningWin>,
    toast_msg: String,
    toast_until: Option<Instant>,
    icons: IconAtlas,
    lbl_fmt: Option<IDWriteTextFormat>,
    last_tick: Instant,
    anim_on: bool,
    mem_dc: HDC,
    hbmp: HBITMAP,
    dib_w: i32,
    dib_h: i32,
    win_x: i32,
    win_y: i32,
    slice_rects: Vec<(usize, D2D_RECT_F)>,
}

impl WheelInner {
    fn new() -> Self {
        Self {
            hwnd: HWND::default(),
            dpi: 96,
            mode: WheelMode::Hidden,
            open_val: 0.0,
            open_vel: 0.0,
            prism_phase: 0.0,
            hovered_idx: None,
            dropped_files: Vec::new(),
            open_apps: Vec::new(),
            toast_msg: String::new(),
            toast_until: None,
            icons: IconAtlas::new(),
            lbl_fmt: None,
            last_tick: Instant::now(),
            anim_on: false,
            mem_dc: HDC::default(),
            hbmp: HBITMAP::default(),
            dib_w: 0,
            dib_h: 0,
            win_x: 0,
            win_y: 48,
            slice_rects: Vec::with_capacity(8),
        }
    }

    fn position_window(&mut self) {
        self.dpi = unsafe { GetDpiForWindow(self.hwnd) }.max(96);
        let scale = self.dpi as f32 / 96.0;
        let hmon = unsafe { MonitorFromPoint(POINT { x: 0, y: 0 }, MONITOR_DEFAULTTOPRIMARY) };
        let mut mi = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
        let _ = unsafe { GetMonitorInfoW(hmon, &mut mi) };
        let mon_w = mi.rcMonitor.right - mi.rcMonitor.left;
        let px = (WHEEL_SIZE * scale).round() as i32;
        self.win_x = mi.rcMonitor.left + (mon_w - px) / 2;
        self.win_y = mi.rcMonitor.top + (42.0 * scale).round() as i32;
    }

    fn free_dib(&mut self) {
        self.icons.release_bitmaps();
        unsafe {
            if !self.hbmp.0.is_null() { let _ = DeleteObject(HGDIOBJ(self.hbmp.0)); self.hbmp = HBITMAP::default(); }
            if !self.mem_dc.0.is_null() { let _ = DeleteDC(self.mem_dc); self.mem_dc = HDC::default(); }
        }
        self.dib_w = 0;
        self.dib_h = 0;
    }

    fn ensure_dib(&mut self, w: i32, h: i32) -> bool {
        if self.dib_w == w && self.dib_h == h && !self.mem_dc.0.is_null() && !self.hbmp.0.is_null() { return true; }
        self.free_dib();
        let dc = unsafe { CreateCompatibleDC(None) };
        if dc.0.is_null() { return false; }
        let bmi = BITMAPINFO {
            bmiHeader: BITMAPINFOHEADER {
                biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                biWidth: w, biHeight: -h, biPlanes: 1, biBitCount: 32, biCompression: BI_RGB.0,
                ..Default::default()
            },
            ..Default::default()
        };
        let mut bits: *mut c_void = std::ptr::null_mut();
        let Ok(hbmp) = (unsafe { CreateDIBSection(Some(dc), &bmi, DIB_RGB_COLORS, &mut bits, None, 0) }) else {
            unsafe { let _ = DeleteDC(dc); }
            return false;
        };
        unsafe { let _ = SelectObject(dc, HGDIOBJ(hbmp.0)); }
        self.mem_dc = dc;
        self.hbmp = hbmp;
        self.dib_w = w;
        self.dib_h = h;
        true
    }

    fn start_anim(&mut self) {
        if !self.anim_on && !self.hwnd.0.is_null() {
            self.last_tick = Instant::now();
            unsafe { let _ = SetTimer(Some(self.hwnd), TIMER_ANIM, 16, None); }
            self.anim_on = true;
        }
    }

    fn stop_anim(&mut self) {
        if self.anim_on && !self.hwnd.0.is_null() {
            unsafe { let _ = KillTimer(Some(self.hwnd), TIMER_ANIM); }
            self.anim_on = false;
        }
    }

    fn show_actions(&mut self) {
        self.position_window();
        self.mode = WheelMode::Actions;
        self.hovered_idx = None;
        self.open_val = 0.08;
        self.open_vel = 0.0;
        self.render();
        unsafe {
            let _ = ShowWindow(self.hwnd, SW_SHOWNOACTIVATE);
            let _ = SetWindowPos(self.hwnd, Some(HWND_TOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        }
        self.start_anim();
    }

    fn show_toast(&mut self, msg: String) {
        self.mode = WheelMode::Toast;
        self.toast_msg = msg;
        self.toast_until = Some(Instant::now() + Duration::from_millis(1200));
        self.start_anim();
    }

    fn hide_now(&mut self) {
        self.mode = WheelMode::Hidden;
        self.open_val = 0.0;
        self.open_vel = 0.0;
        self.hovered_idx = None;
        self.dropped_files.clear();
        self.open_apps.clear();
        self.stop_anim();
        unsafe { let _ = ShowWindow(self.hwnd, SW_HIDE); }
        self.free_dib();
    }

    fn watch_tick(&mut self) {
        let dragging = is_file_drag_active();
        if self.mode == WheelMode::Hidden && dragging {
            self.show_actions();
        } else if self.mode == WheelMode::Actions && !dragging {
            self.hide_now();
        }
    }

    fn anim_tick(&mut self) {
        let now = Instant::now();
        let dt = now.duration_since(self.last_tick).as_secs_f32().clamp(0.001, 0.033);
        self.last_tick = now;

        if self.mode == WheelMode::Toast {
            if let Some(until) = self.toast_until {
                if now >= until {
                    self.hide_now();
                    return;
                }
            }
        } else if self.mode == WheelMode::Actions {
            if !is_file_drag_active() {
                self.hide_now();
                return;
            }
            // Track live hover during drag
            let mut pt = POINT::default();
            if unsafe { GetCursorPos(&mut pt) }.is_ok() {
                let scale = self.dpi as f32 / 96.0;
                let lx = (pt.x - self.win_x) as f32 / scale;
                let ly = (pt.y - self.win_y) as f32 / scale;
                self.hovered_idx = self.hit_slice(lx, ly);
            }
        }

        self.prism_phase += dt * 1.5;
        let force = 420.0 * (1.0 - self.open_val) - 30.0 * self.open_vel;
        self.open_vel += force * dt;
        self.open_val += self.open_vel * dt;
        if (1.0 - self.open_val).abs() < 0.005 && self.open_vel.abs() < 0.02 {
            self.open_val = 1.0;
            self.open_vel = 0.0;
        }
        self.render();
    }

    fn hit_slice(&self, x: f32, y: f32) -> Option<usize> {
        for &(idx, r) in &self.slice_rects {
            if x >= r.left && x <= r.right && y >= r.top && y <= r.bottom {
                return Some(idx);
            }
        }
        None
    }

    fn handle_drop(&mut self, hdrop: *mut c_void) {
        let mut pt = POINT::default();
        unsafe { let _ = DragQueryPoint(hdrop, &mut pt); }
        let count = unsafe { DragQueryFileW(hdrop, u32::MAX, std::ptr::null_mut(), 0) };
        let mut paths = Vec::new();
        for i in 0..count.min(32) {
            let len = unsafe { DragQueryFileW(hdrop, i, std::ptr::null_mut(), 0) };
            if len == 0 { continue; }
            let mut buf = vec![0u16; (len + 1) as usize];
            let got = unsafe { DragQueryFileW(hdrop, i, buf.as_mut_ptr(), len + 1) };
            if got > 0 {
                paths.push(String::from_utf16_lossy(&buf[..got as usize]));
            }
        }
        unsafe { DragFinish(hdrop); }
        if paths.is_empty() {
            self.hide_now();
            return;
        }
        let scale = self.dpi as f32 / 96.0;
        let lx = pt.x as f32 / scale;
        let ly = pt.y as f32 / scale;
        let idx = self.hit_slice(lx, ly).unwrap_or(0);
        match idx {
            0 => {
                // Copy
                if copy_files_to_clipboard(&paths) {
                    self.show_toast(format!("Copied {} item(s)", paths.len()));
                } else {
                    self.hide_now();
                }
            }
            1 => {
                // Move To
                let n = paths.len();
                move_files_with_picker(paths);
                self.show_toast(format!("Moving {} item(s)...", n));
            }
            2 => {
                // Properties
                if let Some(first) = paths.first() {
                    open_file_properties(first);
                }
                self.hide_now();
            }
            _ => {
                // Share -> expand to currently open apps ring!
                self.dropped_files = paths;
                self.open_apps = enumerate_open_apps().into_iter().take(6).collect();
                if self.open_apps.is_empty() {
                    self.show_toast("No open apps to share to".into());
                } else {
                    self.mode = WheelMode::ShareTargets;
                    self.hovered_idx = None;
                    self.start_anim();
                }
            }
        }
    }

    fn handle_click(&mut self, x: f32, y: f32) {
        if self.mode != WheelMode::ShareTargets { return; }
        if let Some(idx) = self.hit_slice(x, y) {
            if let Some(app) = self.open_apps.get(idx) {
                let hwnd = app.hwnd;
                let name = app.clean_name.clone();
                let files = std::mem::take(&mut self.dropped_files);
                share_files_to_window(files, hwnd);
                self.show_toast(format!("Shared to {name}"));
                return;
            }
        }
        self.hide_now();
    }

    fn draw_text(&mut self, target: &ID2D1DCRenderTarget, dwrite: &IDWriteFactory, brush: &ID2D1SolidColorBrush, text: &str, rect: D2D_RECT_F, rgb: u32, alpha: f32) {
        let fmt = self.lbl_fmt.get_or_insert_with(|| {
            let font = to_wide("Segoe UI");
            let locale = to_wide("en-us");
            let f = unsafe {
                dwrite.CreateTextFormat(PCWSTR(font.as_ptr()), None, DWRITE_FONT_WEIGHT_SEMI_BOLD, DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, 11.2, PCWSTR(locale.as_ptr()))
            }.unwrap();
            unsafe {
                let _ = f.SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
                let _ = f.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
                let _ = f.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
                let trim = DWRITE_TRIMMING { granularity: DWRITE_TRIMMING_GRANULARITY_CHARACTER, delimiter: 0, delimiterCount: 0 };
                let _ = f.SetTrimming(&trim, None);
            }
            f
        });
        let c = color_f(rgb, alpha);
        let wide: Vec<u16> = text.encode_utf16().collect();
        unsafe {
            brush.SetColor(&c);
            target.DrawText(&wide, &*fmt, &rect, brush, D2D1_DRAW_TEXT_OPTIONS_CLIP, DWRITE_MEASURING_MODE_NATURAL);
        }
    }

    fn render(&mut self) {
        if self.mode == WheelMode::Hidden { return; }
        let Some((_, dwrite, target, brush, gen)) = d2d_shared::acquire() else { return };
        let scale = self.dpi as f32 / 96.0;
        let px = (WHEEL_SIZE * scale).round() as i32;
        if !self.ensure_dib(px, px) { return; }
        let bind_rect = RECT { left: 0, top: 0, right: px, bottom: px };
        if unsafe { target.BindDC(self.mem_dc, &bind_rect) }.is_err() {
            d2d_shared::invalidate_target();
            return;
        }

        let a = self.open_val.clamp(0.0, 1.0);
        let cx = WHEEL_SIZE * 0.5;
        let cy = WHEEL_SIZE * 0.5;
        self.slice_rects.clear();

        unsafe {
            target.BeginDraw();
            target.SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
            target.SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE);
            target.SetTransform(&Matrix3x2 { M11: scale, M12: 0.0, M21: 0.0, M22: scale, M31: 0.0, M32: 0.0 });
            target.Clear(Some(&D2D1_COLOR_F { r: 0.0, g: 0.0, b: 0.0, a: 0.0 }));
        }

        if self.mode == WheelMode::Toast {
            let tr = D2D_RECT_F { left: 32.0, top: cy - 22.0, right: WHEEL_SIZE - 32.0, bottom: cy + 22.0 };
            let bgc = color_f(0x090B10, 0.90 * a);
            unsafe {
                brush.SetColor(&bgc);
                target.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: tr, radiusX: 12.0, radiusY: 12.0 }, &brush);
            }
            draw_optical_prism_animated(&target, &brush, tr, 12.0, a, 0.5, self.prism_phase);
            let msg = self.toast_msg.clone();
            self.draw_text(&target, &dwrite, &brush, &msg, tr, 0xF8FAFC, a);
        } else {
            // Translucent circular crystal wheel backdrop
            let wheel_r = 122.0 * (0.86 + 0.14 * a);
            let bgc = color_f(0x090B10, 0.74 * a);
            let rimc = color_f(0x38BDF8, 0.55 * a);
            unsafe {
                brush.SetColor(&bgc);
                target.FillEllipse(&D2D1_ELLIPSE { point: Vector2 { X: cx, Y: cy }, radiusX: wheel_r, radiusY: wheel_r }, &brush);
                brush.SetColor(&rimc);
                target.DrawEllipse(&D2D1_ELLIPSE { point: Vector2 { X: cx, Y: cy }, radiusX: wheel_r, radiusY: wheel_r }, &brush, 1.8, None);
            }
            let hub_r = D2D_RECT_F { left: cx - 34.0, top: cy - 16.0, right: cx + 34.0, bottom: cy + 16.0 };
            let hub_lbl = if self.mode == WheelMode::Actions { "DROP" } else { "SHARE" };
            self.draw_text(&target, &dwrite, &brush, hub_lbl, hub_r, 0x94A3B8, a);

            if self.mode == WheelMode::Actions {
                let items: [(usize, &str, f32, f32); 4] = [
                    (0, "Copy", cx, cy - 76.0),
                    (1, "Move To", cx + 76.0, cy),
                    (2, "Properties", cx, cy + 76.0),
                    (3, "Share", cx - 76.0, cy),
                ];
                for (idx, label, ix, iy) in items {
                    let hov = self.hovered_idx == Some(idx);
                    let r = D2D_RECT_F { left: ix - 42.0, top: iy - 20.0, right: ix + 42.0, bottom: iy + 20.0 };
                    self.slice_rects.push((idx, r));
                    let fill = color_f(if hov { 0x1E293B } else { 0x131722 }, (if hov { 0.96 } else { 0.82 }) * a);
                    unsafe {
                        brush.SetColor(&fill);
                        target.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: r, radiusX: 10.0, radiusY: 10.0 }, &brush);
                    }
                    if hov {
                        draw_optical_prism_animated(&target, &brush, r, 10.0, a, 0.5, self.prism_phase);
                    } else {
                        let sc = color_f(0x93C5FD, 0.28 * a);
                        unsafe {
                            brush.SetColor(&sc);
                            target.DrawRoundedRectangle(&D2D1_ROUNDED_RECT { rect: r, radiusX: 10.0, radiusY: 10.0 }, &brush, 1.0, None);
                        }
                    }
                    self.draw_text(&target, &dwrite, &brush, label, r, 0xF8FAFC, a);
                }
            } else if self.mode == WheelMode::ShareTargets {
                let n = self.open_apps.len().max(1);
                let step = std::f32::consts::TAU / n as f32;
                let ring_r = 78.0;
                for i in 0..self.open_apps.len() {
                    let angle = -std::f32::consts::FRAC_PI_2 + i as f32 * step;
                    let ix = cx + angle.cos() * ring_r;
                    let iy = cy + angle.sin() * ring_r;
                    let hov = self.hovered_idx == Some(i);
                    let r = D2D_RECT_F { left: ix - 34.0, top: iy - 26.0, right: ix + 34.0, bottom: iy + 26.0 };
                    self.slice_rects.push((i, r));
                    let fill = color_f(if hov { 0x1E293B } else { 0x131722 }, (if hov { 0.96 } else { 0.84 }) * a);
                    unsafe {
                        brush.SetColor(&fill);
                        target.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: r, radiusX: 10.0, radiusY: 10.0 }, &brush);
                    }
                    if hov {
                        draw_optical_prism_animated(&target, &brush, r, 10.0, a, 0.5, self.prism_phase);
                    }
                    let exe = self.open_apps[i].exe_path.clone();
                    let name = self.open_apps[i].clean_name.clone();
                    let ir = D2D_RECT_F { left: ix - 14.0, top: iy - 21.0, right: ix + 14.0, bottom: iy + 7.0 };
                    if let Some(bmp) = self.icons.get(&target, gen, &exe, 48) {
                        unsafe { target.DrawBitmap(&bmp, Some(&ir), a, D2D1_BITMAP_INTERPOLATION_MODE_LINEAR, None); }
                    }
                    let tr = D2D_RECT_F { left: r.left + 2.0, top: iy + 8.0, right: r.right - 2.0, bottom: r.bottom - 2.0 };
                    self.draw_text(&target, &dwrite, &brush, &name, tr, 0xF8FAFC, a);
                }
            }
        }

        if unsafe { target.EndDraw(None, None) }.is_err() {
            d2d_shared::invalidate_target();
            return;
        }
        let pt_dst = POINT { x: self.win_x, y: self.win_y };
        let sz = SIZE { cx: px, cy: px };
        let pt_src = POINT { x: 0, y: 0 };
        let blend = BLENDFUNCTION { BlendOp: 0, BlendFlags: 0, SourceConstantAlpha: 255, AlphaFormat: 1 };
        let _ = unsafe { UpdateLayeredWindow(self.hwnd, None, Some(&pt_dst), Some(&sz), Some(self.mem_dc), Some(&pt_src), COLORREF(0), Some(&blend), ULW_ALPHA) };
    }
}

unsafe extern "system" fn wheel_wndproc(hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    let ptr = GetWindowLongPtrW(hwnd, GWLP_USERDATA) as *mut WheelInner;
    if ptr.is_null() { return DefWindowProcW(hwnd, msg, wparam, lparam); }
    let state = &mut *ptr;
    match msg {
        WM_ERASEBKGND => LRESULT(1),
        WM_TIMER if wparam.0 == TIMER_WATCH => { state.watch_tick(); LRESULT(0) }
        WM_TIMER if wparam.0 == TIMER_ANIM => { state.anim_tick(); LRESULT(0) }
        WM_DROPFILES => {
            state.handle_drop(wparam.0 as *mut c_void);
            LRESULT(0)
        }
        WM_MOUSEMOVE => {
            if state.mode == WheelMode::ShareTargets {
                let scale = state.dpi as f32 / 96.0;
                let x = (lparam.0 & 0xFFFF) as i16 as f32 / scale;
                let y = ((lparam.0 >> 16) & 0xFFFF) as i16 as f32 / scale;
                state.hovered_idx = state.hit_slice(x, y);
            }
            LRESULT(0)
        }
        WM_LBUTTONUP => {
            let scale = state.dpi as f32 / 96.0;
            let x = (lparam.0 & 0xFFFF) as i16 as f32 / scale;
            let y = ((lparam.0 >> 16) & 0xFFFF) as i16 as f32 / scale;
            state.handle_click(x, y);
            LRESULT(0)
        }
        WM_RBUTTONUP => { state.hide_now(); LRESULT(0) }
        WM_KEYDOWN if wparam.0 == 0x1B => { state.hide_now(); LRESULT(0) }
        _ => DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

pub struct DragWheelOverlay {
    inner: Box<WheelInner>,
}

impl Default for DragWheelOverlay {
    fn default() -> Self { Self::new() }
}

impl DragWheelOverlay {
    pub fn new() -> Self { Self { inner: Box::new(WheelInner::new()) } }

    pub fn start(&mut self) {
        if !self.inner.hwnd.0.is_null() { return; }
        let cls = to_wide("WallpaperEngine1DragWheel");
        let title = to_wide("Wallpaper Engine 1.0 Drag Wheel");
        let hinst = unsafe { GetModuleHandleW(PCWSTR::null()).map(|m| HINSTANCE(m.0)).unwrap_or_default() };
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(wheel_wndproc),
            hInstance: hinst,
            hCursor: unsafe { LoadCursorW(None, IDC_ARROW).unwrap_or_default() },
            lpszClassName: PCWSTR(cls.as_ptr()),
            ..Default::default()
        };
        unsafe { let _ = RegisterClassExW(&wc); }
        let Ok(hwnd) = (unsafe {
            CreateWindowExW(
                WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
                PCWSTR(cls.as_ptr()), PCWSTR(title.as_ptr()), WS_POPUP,
                0, 48, 276, 276, None, None, Some(hinst), None,
            )
        }) else { return; };
        let raw_ptr: *mut WheelInner = &mut *self.inner;
        unsafe {
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, raw_ptr as isize);
            DragAcceptFiles(hwnd, 1);
            let _ = SetTimer(Some(hwnd), TIMER_WATCH, 140, None);
        }
        self.inner.hwnd = hwnd;
    }
}

impl Drop for DragWheelOverlay {
    fn drop(&mut self) {
        self.inner.stop_anim();
        if !self.inner.hwnd.0.is_null() {
            unsafe {
                let _ = KillTimer(Some(self.inner.hwnd), TIMER_WATCH);
                SetWindowLongPtrW(self.inner.hwnd, GWLP_USERDATA, 0);
                let _ = DestroyWindow(self.inner.hwnd);
            }
            self.inner.hwnd = HWND::default();
        }
        self.inner.free_dib();
    }
}
'@
WriteUtf8 "crates\litewall-win\src\drag_wheel.rs" $dragWheelRs

Write-Host "[5/6] Wiring DragWheel, silencing legacy overlapping HUD & instant Live Stats / Taskbar sync..." -ForegroundColor Cyan
PatchExact "crates\litewall-win\src\lib.rs" "pub mod dpi;" "pub mod dpi;`r`npub mod drag_wheel;"

PatchExact "crates\litewall-runtime\src\controller.rs" "use litewall_win::smart_hud::SmartHudOverlay;" "use litewall_win::drag_wheel::DragWheelOverlay;`r`nuse litewall_win::smart_hud::SmartHudOverlay;"
PatchExact "crates\litewall-runtime\src\controller.rs" "    smart_hud: SmartHudOverlay," "    smart_hud: SmartHudOverlay,`r`n    drag_wheel: DragWheelOverlay,"
PatchExact "crates\litewall-runtime\src\controller.rs" "            smart_hud: SmartHudOverlay::new()," "            smart_hud: SmartHudOverlay::new(),`r`n            drag_wheel: DragWheelOverlay::new(),"
PatchExact "crates\litewall-runtime\src\controller.rs" "        self.smart_hud.start();" "        self.smart_hud.start();`r`n        self.drag_wheel.start();"

# Silence legacy overlapping TaskbarHudController and route Desktop -> Live Stats changes straight to SmartHudOverlay!
PatchExact "crates\litewall-runtime\src\controller.rs" @"
    fn sync_taskbar_hud(&mut self, poll: bool) {
        self.taskbar_hud_dirty = false;
        if self.shutdown {
            return;
        }
        let ctx = self.hud_context();
"@ @"
    fn sync_taskbar_hud(&mut self, poll: bool) {
        self.taskbar_hud_dirty = false;
        let _ = poll;
        if self.shutdown {
            return;
        }
        self.smart_hud.notify_reload();
        return;
        #[allow(unreachable_code)]
        let ctx = self.hud_context();
"@

# Instantly sync Prism Dock & Smart HUD whenever Taskbar settings change in Desktop -> Taskbar
$ctrlPath = Join-Path $repo "crates\litewall-runtime\src\controller.rs"
$cc = [IO.File]::ReadAllText($ctrlPath)
if (-not $cc.Contains("self.mac_dock.notify_reload();")) {
    $cc = $cc.Replace(
        "self.taskbar.apply(&self.taskbar_settings);",
        "self.taskbar.apply(&self.taskbar_settings); self.mac_dock.notify_reload(); self.smart_hud.notify_reload();"
    )
    [IO.File]::WriteAllText($ctrlPath, $cc, $u)
}

Write-Host "[6/6] Compiling & deploying Step 2A..." -ForegroundColor Cyan
cargo build --release --workspace
if ($LASTEXITCODE -ne 0) {
    Write-Host "`nCompile failed! Paste the red error lines above." -ForegroundColor Red
    return
}

Stop-Process -Name "WallpaperEngine1","WallpaperEngine1.Runtime" -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 600
Copy-Item "$repo\target\release\WallpaperEngine1.exe"        "$dist\WallpaperEngine1.exe" -Force
Copy-Item "$repo\target\release\WallpaperEngine1Runtime.exe" "$dist\WallpaperEngine1.Runtime.exe" -Force
Copy-Item "$repo\target\release\litewall_taskbar_tap.dll"    "$dist\WallpaperEngine1.TaskbarTap.dll" -Force

# Update safety script to restore both taskbar AND work area if ever force-killed
$restorePs = @'
Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public class TB { [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L,T,R,B; } [DllImport("user32.dll")] public static extern IntPtr FindWindow(string cls, string title); [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd); [DllImport("user32.dll")] public static extern bool SystemParametersInfo(uint a, uint b, ref RECT r, uint c); }'
foreach ($c in "Shell_TrayWnd","Shell_SecondaryTrayWnd") { $h = [TB]::FindWindow($c, $null); if ($h -ne [IntPtr]::Zero) { [TB]::ShowWindow($h, 5) | Out-Null } }
$scr = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$r = New-Object TB+RECT; $r.L = $scr.Left; $r.T = $scr.Top; $r.R = $scr.Right; $r.B = $scr.Bottom - 48
[TB]::SystemParametersInfo(0x002F, 0, [ref]$r, 2) | Out-Null
'@
[IO.File]::WriteAllText("$dist\RestoreWindowsTaskbar.ps1", $restorePs, $u)

Start-Process "$dist\WallpaperEngine1.exe"
Write-Host "`nSTEP 2A LIVE!" -ForegroundColor Green
Write-Host " 1. Prism-only macOS Dock: maximized apps now use 100% of the screen; touch bottom edge to blend Dock & HUD up!" -ForegroundColor Cyan
Write-Host " 2. Switch Taskbar style to Clear/Pill/Islands/Shelf -> normal Windows taskbar restores immediately." -ForegroundColor Cyan
Write-Host " 3. Hover bottom-left CPU/RAM pill -> expands UPWARDS with your Desktop -> Live Stats choices (zero overlap!)." -ForegroundColor Cyan
Write-Host " 4. Drag any file from Desktop or Explorer -> transparent Drag-Action Wheel pops up at top-center (Copy / Move To / Properties / Share)!" -ForegroundColor Cyan