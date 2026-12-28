//! Unified Native Direct2D Taskbar & macOS Dock Engine (0% idle CPU, 100% full-screen work area).
//! Supports ALL 5 Layouts from Desktop -> Taskbar:
//!   0 = Clear   (frameless floating icons, zero box)
//!   1 = Pill    (wide sleek floating rounded pill bar)
//!   2 = Islands (3 separate floating glass islands: Start | Apps | Search+Clock)
//!   3 = Shelf   (bottom-anchored architectural shelf flush to screen edge)
//!   4 = Prism   (floating macOS parabolic magnifying dock)
//! And ALL 4 Global Themes simultaneously on every layout:
//!   0 = Obsidian (pure Black & White dark mode + monochrome B&W app icons)
//!   1 = Nitro    (demon crimson-ember glass, glowing red streaks & crimson-stylized icons)
//!   2 = Mica     (live Windows accent frosted glass)
//!   3 = Prism    (crystal optical glass with angled light rays & flowing rainbow glow)

#[link(name = "winmm")]
extern "system" {
    fn timeBeginPeriod(uPeriod: u32) -> u32;
    fn timeEndPeriod(uPeriod: u32) -> u32;
}
use crate::app_icons::{target_exists, IconAtlas};
use crate::d2d_shared;
use crate::fileio;
use crate::search_hub::{
    color_f, data_dir, draw_nitro_demon_effects, draw_optical_prism_animated, load_theme,
    windows_accent_rgb, THEME_MICA, THEME_NITRO, THEME_OBSIDIAN, THEME_PRISM,
};
use crate::shell_icons::shell_open;
use crate::strings::to_wide;
use std::collections::{HashMap, HashSet};
use std::ffi::c_void;
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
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
const TIMER_AMBIENT: usize = 83;

const CANVAS_W: f32 = 1040.0;
const CANVAS_H: f32 = 112.0;
const BASE_ICON: f32 = 34.0;
const ICON_GAP: f32 = 8.0;
const DOCK_PAD_X: f32 = 14.0;
const DOCK_H: f32 = 48.0;
const DOCK_RADIUS: f32 = 14.0;
const CLOCK_W: f32 = 82.0;

const LAYOUT_CLEAR: u8 = 0;
const LAYOUT_PILL: u8 = 1;
const LAYOUT_ISLANDS: u8 = 2;
const LAYOUT_SHELF: u8 = 3;
const LAYOUT_PRISM: u8 = 4;

const ABM_GETSTATE: u32 = 0x00000004;
const ABM_SETSTATE: u32 = 0x0000000A;
const ABS_AUTOHIDE: isize = 0x00000001;

#[repr(C)]
struct AppBarData {
    cb_size: u32,
    hwnd: HWND,
    u_callback_message: u32,
    u_edge: u32,
    rc: RECT,
    l_param: isize,
}
const _: () = assert!(std::mem::size_of::<AppBarData>() == 48);

#[link(name = "shell32")]
extern "system" {
    fn SHAppBarMessage(dwMessage: u32, pData: *mut AppBarData) -> usize;
}

static SAVED_APPBAR_STATE: Mutex<Option<isize>> = Mutex::new(None);
pub(crate) static BOTTOM_EDGE_ACTIVE: AtomicBool = AtomicBool::new(false);
pub(crate) static DRAG_ACTIVE_FLAG: AtomicBool = AtomicBool::new(false);

/// Reads (enabled, layout_code, opacity, corner_radius) from taskbar.json.
fn read_taskbar_extras() -> (bool, bool, bool) {
    let Some(dir) = data_dir() else { return (false, true, false) };
    let Ok(j) = fileio::read_json(&dir.join("taskbar.json"), 64 * 1024) else { return (false, true, false) };
    let floating = j.bool_field("floating").unwrap_or(false);
    let hide_border = j.bool_field("hide_border").unwrap_or(true);
    let solid_max = !j.str_field("maximized_style").unwrap_or("same").eq_ignore_ascii_case("same");
    (floating, hide_border, solid_max)
}

pub fn read_taskbar_layout() -> (bool, u8, u8, u8) {
    let Some(dir) = data_dir() else { return (true, LAYOUT_PRISM, 0, 0) };
    let path = dir.join("taskbar.json");
    let Ok(json) = fileio::read_json(&path, 64 * 1024) else { return (true, LAYOUT_PRISM, 0, 0) };
    let enabled = json.bool_field("enabled").unwrap_or(true);
    let style = json.str_field("style").unwrap_or("prism").to_ascii_lowercase();
    let layout = match style.as_str() {
        "clear" => LAYOUT_CLEAR,
        "pill" => LAYOUT_PILL,
        "islands" => LAYOUT_ISLANDS,
        "shelf" => LAYOUT_SHELF,
        _ => LAYOUT_PRISM,
    };
    let opacity = json.num_field("opacity").unwrap_or(0.0).clamp(0.0, 100.0) as u8;
    let radius = json.num_field("corner_radius").unwrap_or(0.0).clamp(0.0, 24.0) as u8;
    (enabled, layout, opacity, radius)
}

pub fn read_prism_bar_style() -> (bool, u8, u8) {
    let (en, _, op, rad) = read_taskbar_layout();
    (en, op, rad)
}

pub fn is_prism_taskbar_mode() -> bool {
    read_taskbar_layout().0
}

pub(crate) fn is_user_dragging() -> bool { if DRAG_ACTIVE_FLAG.load(Ordering::Relaxed) { return true; }
    unsafe {
        if (GetAsyncKeyState(0x01) as u16 & 0x8000) != 0 {
            let cls = to_wide("SysDragImage");
            if let Ok(h) = FindWindowW(PCWSTR(cls.as_ptr()), PCWSTR::null()) {
                if !h.0.is_null() && IsWindowVisible(h).as_bool() {
                    return true;
                }
            }
        }
    }
    false
}

pub(crate) fn app_occupies_bottom(own_hwnd: HWND) -> bool {
    unsafe {
        let fg = GetForegroundWindow();
        if fg.0.is_null() || fg == own_hwnd { return false; }
        let mut cls_buf = [0u16; 64];
        let clen = GetClassNameW(fg, &mut cls_buf) as usize;
        let cls = String::from_utf16_lossy(&cls_buf[..clen]);
        if matches!(
            cls.as_str(),
            "Progman" | "WorkerW" | "Shell_TrayWnd"
                | "WallpaperEngine1SmartHud" | "WallpaperEngine1MacDock" | "WallpaperEngine1DragWheel"
        ) {
            return false;
        }
        if cls == "WallpaperEngine1SearchHub" { return true; }
        if IsZoomed(fg).as_bool() { return true; }
        let mut wr = RECT::default();
        if GetWindowRect(fg, &mut wr).is_ok() {
            let hmon = MonitorFromPoint(POINT { x: 0, y: 0 }, MONITOR_DEFAULTTOPRIMARY);
            let mut mi = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
            if GetMonitorInfoW(hmon, &mut mi).as_bool() {
                return wr.bottom >= mi.rcMonitor.bottom - 58;
            }
        }
        false
    }
}

fn find_primary_tray() -> Option<HWND> {
    let w = to_wide("Shell_TrayWnd");
    unsafe {
        FindWindowW(PCWSTR(w.as_ptr()), PCWSTR::null())
            .ok()
            .filter(|h| !h.0.is_null())
    }
}

pub fn set_windows_taskbar_hidden(hide: bool) {
    let mut guard = SAVED_APPBAR_STATE.lock().unwrap();
    if hide {
        if guard.is_none() {
            if let Some(tray) = find_primary_tray() {
                let mut abd = AppBarData {
                    cb_size: std::mem::size_of::<AppBarData>() as u32,
                    hwnd: tray,
                    u_callback_message: 0,
                    u_edge: 3,
                    rc: RECT::default(),
                    l_param: 0,
                };
                let prev = unsafe { SHAppBarMessage(ABM_GETSTATE, &mut abd) } as isize;
                *guard = Some(prev);
                if (prev & ABS_AUTOHIDE) == 0 {
                    abd.l_param = ABS_AUTOHIDE;
                    unsafe { let _ = SHAppBarMessage(ABM_SETSTATE, &mut abd); }
                }
            }
        }
        for cls in ["Shell_TrayWnd", "Shell_SecondaryTrayWnd"] {
            let w = to_wide(cls);
            unsafe {
                if let Ok(h) = FindWindowW(PCWSTR(w.as_ptr()), PCWSTR::null()) {
                    if !h.0.is_null() && IsWindowVisible(h).as_bool() {
                        let _ = ShowWindow(h, SW_HIDE);
                    }
                }
            }
        }
    } else {
        let _ = guard.take();
        if let Some(tray) = find_primary_tray() {
            let mut abd = AppBarData {
                cb_size: std::mem::size_of::<AppBarData>() as u32,
                hwnd: tray,
                u_callback_message: 0,
                u_edge: 3,
                rc: RECT::default(),
                l_param: 0,
            };
            unsafe {
                let _ = SHAppBarMessage(ABM_SETSTATE, &mut abd);
                let _ = ShowWindow(tray, SW_SHOW);
            }
        }
        let sec = to_wide("Shell_SecondaryTrayWnd");
        unsafe {
            if let Ok(h) = FindWindowW(PCWSTR(sec.as_ptr()), PCWSTR::null()) {
                if !h.0.is_null() { let _ = ShowWindow(h, SW_SHOW); }
            }
        }
    }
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

#[derive(Clone, Copy)]
pub struct DockConfig {
    pub enabled: bool,
    pub zoom: f32,
    pub auto_hide: bool,
}

impl Default for DockConfig {
    fn default() -> Self { Self { enabled: true, zoom: 1.65, auto_hide: true } }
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
            if !dh.0.is_null() { let _ = PostMessageW(Some(dh), WM_DOCK_RELOAD, WPARAM(0), LPARAM(0)); }
        }
    }
}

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
    if matches!(cls.as_str(), "Progman" | "WorkerW" | "Shell_TrayWnd" | "Windows.UI.Core.CoreWindow" | "CEF-OSC-WIDGET") {
        return BOOL(1);
    }

    let cached = ctx.pid_cache.entry(pid).or_insert_with(|| {
        let exe_path = query_exe_path(pid)?;
        let exe_name = Path::new(&exe_path).file_name().and_then(|s| s.to_str())?.to_ascii_lowercase();
        if matches!(
            exe_name.as_str(),
            "textinputhost.exe" | "searchhost.exe" | "startmenuexperiencehost.exe"
                | "shellexperiencehost.exe" | "lockapp.exe" | "wallpaperengine1.runtime.exe"
                | "applicationframehost.exe" | "nvidia overlay.exe"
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
        } else if stem.eq_ignore_ascii_case("whatsapp.root") {
            "WhatsApp".into()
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

fn draw_themed_capsule(
    target: &ID2D1DCRenderTarget,
    brush: &ID2D1SolidColorBrush,
    rect: D2D_RECT_F,
    rad: f32,
    theme: u8,
    glass_bg: u32,
    glass_a: f32,
    accent: u32,
    rim: u32,
    rev: f32,
    hovering: bool,
    mouse_x: f32,
    phase: f32,
    shadow: bool,
) {
    if shadow {
        fill_rr(
            target,
            brush,
            D2D_RECT_F { left: rect.left + 2.0, top: rect.top + 3.0, right: rect.right - 2.0, bottom: rect.bottom + 4.0 },
            rad,
            if theme == THEME_NITRO { 0x330008 } else { 0x000000 },
            (if theme == THEME_NITRO { 0.56 } else { 0.42 }) * rev,
        );
    }
    fill_rr(target, brush, rect, rad, glass_bg, glass_a * rev);
    let w = (rect.right - rect.left).max(1.0);
    let norm = ((mouse_x - rect.left) / w).clamp(0.0, 1.0);
    match theme {
        THEME_PRISM => {
            draw_optical_prism_animated(target, brush, rect, rad, rev, if hovering { norm } else { 0.5 }, phase);
        }
        THEME_NITRO => {
            draw_nitro_demon_effects(target, brush, rect, rad, rev, if hovering { norm } else { 0.5 }, phase);
        }
        _ => {
            stroke_rr(target, brush, rect, rad, rim, (if theme == THEME_OBSIDIAN { 0.34 } else { 0.30 }) * rev, 1.1);
            let cx = if hovering { mouse_x.clamp(rect.left + 16.0, rect.right - 16.0) } else { (rect.left + rect.right) * 0.5 };
            let c = color_f(accent, (if hovering { 0.72 } else { 0.34 }) * rev);
            unsafe {
                brush.SetColor(&c);
                target.DrawLine(
                    Vector2 { X: (cx - 48.0).max(rect.left + rad.min(16.0)), Y: rect.top + 1.0 },
                    Vector2 { X: (cx + 48.0).min(rect.right - rad.min(16.0)), Y: rect.top + 1.0 },
                    brush,
                    1.3,
                    None,
                );
            }
        }
    }
}

struct DockInner {
    hwnd: HWND,
    cfg: DockConfig,
    dock_active: bool,
    bar_layout: u8,
    bar_opacity: u8,
    bar_radius: u8,
    bar_floating: bool,
    bar_hide_line: bool,
    bar_solid_max: bool,
    win_shown: bool,
    theme: u8,
    mica_accent: u32,
    dpi: u32,
    pinned_cache: Vec<DockItem>,
    pid_cache: HashMap<u32, Option<(String, String, String)>>,
    items: Vec<DockItem>,
    extra_order: Vec<String>,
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
    last_list_poll: Instant,
    last_tick: Instant,
    anim_on: bool,
    ambient_on: bool,
    hi_res_timer: bool,
    cached_clock: (String, String),
    cached_clock_sec: u16,
    mem_dc: HDC,
    hbmp: HBITMAP,
    dib_w: i32,
    dib_h: i32,
    win_x: i32,
    win_y: i32,
    mon_bottom: i32,
    dock_bounds_x: (f32, f32),
    item_rects: Vec<(usize, D2D_RECT_F)>,
}

impl DockInner {
    fn new() -> Self {
        let mut s = Self {
            hwnd: HWND::default(),
            cfg: load_dock_config(),
            dock_active: false,
            bar_layout: LAYOUT_PRISM,
            bar_opacity: 0,
            bar_radius: 0,
            bar_floating: false,
            bar_hide_line: true,
            bar_solid_max: false,
            win_shown: false,
            theme: load_theme(),
            mica_accent: windows_accent_rgb(),
            dpi: 96,
            pinned_cache: Vec::new(),
            pid_cache: HashMap::with_capacity(64),
            items: Vec::new(),
            extra_order: Vec::new(),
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
            last_list_poll: Instant::now(),
            last_tick: Instant::now(),
            anim_on: false,
            ambient_on: false,
            hi_res_timer: false,
            cached_clock: clock_and_battery(),
            cached_clock_sec: 99,
            mem_dc: HDC::default(),
            hbmp: HBITMAP::default(),
            dib_w: 0,
            dib_h: 0,
            win_x: 0,
            win_y: 0,
            mon_bottom: 1080,
            dock_bounds_x: (100.0, 940.0),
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
        let mut sig: u64 = ((self.theme as u64) << 56) | ((self.bar_layout as u64) << 48) | ((self.cfg.zoom * 100.0) as u64) << 32;

        for mut item in self.pinned_cache.clone() {
            let (sc, bn) = find_springs(&item.icon_path);
            item.scale = sc;
            item.bounce = bn;
            if let DockAction::App { match_exe, hwnd, .. } = &mut item.action {
                if let Some(rw) = ctx.out.iter().find(|w| w.exe_name == *match_exe || (*match_exe == "whatsapp.exe" && w.exe_name == "whatsapp.root.exe") || (*match_exe == "blender.exe" && w.exe_name == "blender-launcher.exe")) {
                    item.running = true;
                    item.focused = rw.focused;
                    *hwnd = Some(rw.hwnd);
                    matched_exes.insert(rw.exe_name.clone());
                    sig = sig.wrapping_mul(31).wrapping_add(rw.hwnd.0 as usize as u64 ^ if rw.focused { 1 } else { 0 });
                }
            }
            list.push(item);
        }

        let mut extra_map: HashMap<String, RunningWin> = HashMap::new();
        for rw in ctx.out {
            if matched_exes.contains(&rw.exe_name) { continue; }
            extra_map.entry(rw.exe_name.clone()).or_insert(rw);
        }
        self.extra_order.retain(|exe| extra_map.contains_key(exe));
        let mut newly_opened: Vec<String> = extra_map
            .keys()
            .filter(|exe| !self.extra_order.contains(*exe))
            .cloned()
            .collect();
        newly_opened.sort();
        for exe in newly_opened {
            self.extra_order.push(exe);
        }
        let mut extras: Vec<DockItem> = Vec::new();
        for exe in &self.extra_order {
            if extras.len() >= 6 { break; }
            if let Some(rw) = extra_map.remove(exe) {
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

    fn show_win(&mut self) {
        if !self.win_shown && !self.hwnd.0.is_null() {
            self.win_shown = true;
            unsafe {
                let _ = ShowWindow(self.hwnd, SW_SHOWNOACTIVATE);
                let _ = SetWindowPos(self.hwnd, Some(HWND_TOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
            }
            self.sync_ambient();
        }
    }

    fn hide_win(&mut self) {
        if self.win_shown && !self.hwnd.0.is_null() {
            self.win_shown = false;
            self.sync_ambient();
            unsafe { let _ = ShowWindow(self.hwnd, SW_HIDE); }
        }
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

    fn sync_timer_res(&mut self) {
        let need = self.anim_on || self.ambient_on;
        if need && !self.hi_res_timer {
            unsafe { let _ = timeBeginPeriod(1); }
            self.hi_res_timer = true;
        } else if !need && self.hi_res_timer {
            unsafe { let _ = timeEndPeriod(1); }
            self.hi_res_timer = false;
        }
    }

    fn start_anim(&mut self) {
        if !self.anim_on && !self.hwnd.0.is_null() {
            self.last_tick = Instant::now();
            unsafe { let _ = SetTimer(Some(self.hwnd), TIMER_ANIM, 16, None); }
            self.anim_on = true;
            self.sync_timer_res();
        }
    }

    fn stop_anim(&mut self) {
        if self.anim_on && !self.hwnd.0.is_null() {
            unsafe { let _ = KillTimer(Some(self.hwnd), TIMER_ANIM); }
            self.anim_on = false;
            self.sync_timer_res();
        }
    }

    fn sync_ambient(&mut self) {
        let want = self.dock_active && self.win_shown;
        if want && !self.ambient_on && !self.hwnd.0.is_null() {
            unsafe { let _ = SetTimer(Some(self.hwnd), TIMER_AMBIENT, 18, None); }
            self.ambient_on = true;
            self.sync_timer_res();
        } else if !want && self.ambient_on && !self.hwnd.0.is_null() {
            unsafe { let _ = KillTimer(Some(self.hwnd), TIMER_AMBIENT); }
            self.ambient_on = false;
            self.sync_timer_res();
        }
    }
    fn reload_config(&mut self) {
        self.cfg = load_dock_config();
        self.theme = load_theme();
        self.mica_accent = windows_accent_rgb();
        let (tb_enabled, layout, op, rad) = read_taskbar_layout();
        self.bar_layout = layout;
        self.bar_opacity = op;
        self.bar_radius = rad;
        let (fl, hl, sm) = read_taskbar_extras();
        self.bar_floating = fl; self.bar_hide_line = hl; self.bar_solid_max = sm;
        let should_run = self.cfg.enabled && tb_enabled;
        if !should_run {
            self.dock_active = false;
            BOTTOM_EDGE_ACTIVE.store(false, Ordering::Relaxed);
            self.stop_anim();
            self.hide_win();
            set_windows_taskbar_hidden(false);
            self.free_dib();
        } else {
            self.dock_active = true;
            set_windows_taskbar_hidden(true);
            self.position_window();
            self.refresh_pinned_cache();
            self.last_sig = self.rebuild_items();
            self.reveal.target = if self.cfg.auto_hide { 0.0 } else { 1.0 };
            if self.reveal.target > 0.5 {
                self.show_win();
            } else {
                self.reveal.value = 0.0;
                self.reveal.vel = 0.0;
                self.hide_win();
            }
            self.sync_ambient();
            self.start_anim();
        }
    }

    fn show_toast(&mut self, msg: String) {
        self.toast_text = msg;
        self.toast_until = Some(Instant::now() + Duration::from_millis(1200));
        self.show_win();
        self.start_anim();
    }

    fn poll_housekeeping(&mut self) {
        let now = Instant::now();
        let do_heavy = now.duration_since(self.last_list_poll) >= Duration::from_millis(500);
        if do_heavy {
            self.last_list_poll = now;
            let (tb_en, layout, op, rad) = read_taskbar_layout();
            let should_run = load_dock_config().enabled && tb_en;
            let new_theme = load_theme();
            if should_run != self.dock_active
                || layout != self.bar_layout
                || op != self.bar_opacity
                || rad != self.bar_radius
                || new_theme != self.theme
            {
                self.reload_config();
                return;
            }
        }
        if !self.dock_active { return; }

        let scale = self.dpi as f32 / 96.0;
        let mut pt = POINT::default();
        let got_pt = unsafe { GetCursorPos(&mut pt) }.is_ok();
        let dragging = is_user_dragging();

        let prev_edge = BOTTOM_EDGE_ACTIVE.load(Ordering::Relaxed);
        let edge_active = if got_pt {
            if dragging && pt.y >= self.mon_bottom - (72.0 * scale) as i32 {
                true
            } else if prev_edge || self.hovering {
                let in_bottom_band = pt.y >= self.mon_bottom - (92.0 * scale) as i32;
                let in_hud_zone = pt.x <= (180.0 * scale) as i32 && pt.y >= self.mon_bottom - (250.0 * scale) as i32;
                in_bottom_band || in_hud_zone
            } else {
                pt.y >= self.mon_bottom - (4.0 * scale).max(3.0) as i32
            }
        } else {
            false
        };
        BOTTOM_EDGE_ACTIVE.store(edge_active, Ordering::Relaxed);

        if self.hovering && got_pt {
            let lx = (pt.x - self.win_x) as f32 / scale;
            let ly = (pt.y - self.win_y) as f32 / scale;
            let inside = lx >= self.dock_bounds_x.0 - 18.0
                && lx <= self.dock_bounds_x.1 + 18.0
                && ly >= CANVAS_H - 88.0
                && ly <= CANVAS_H + 4.0;
            if !inside {
                self.hovering = false;
                self.hovered_idx = None;
                self.start_anim();
            }
        }

        if dragging && got_pt && pt.y >= self.mon_bottom - (72.0 * scale) as i32 {
            let lx = (pt.x - self.win_x) as f32 / scale;
            let ly = (pt.y - self.win_y) as f32 / scale;
            self.mouse_x = lx;
            self.reveal.target = 1.0;
            self.show_win();
            let hit = self.hit_icon(lx, ly.max(CANVAS_H - 28.0));
            if hit != self.drag_hover_idx {
                self.drag_hover_idx = hit;
                self.drag_hover_since = hit.map(|_| now);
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
        } else {
            self.drag_hover_idx = None;
            self.drag_hover_since = None;
        }

        let want_open = !self.cfg.auto_hide || edge_active || self.hovering;
        let want_rev = if want_open { 1.0 } else { 0.0 };
        if (self.reveal.target - want_rev).abs() > 0.01 {
            self.reveal.target = want_rev;
            if want_rev > 0.5 {
                self.last_sig = self.rebuild_items();
                self.show_win();
            }
            self.start_anim();
            return;
        }

        if !do_heavy || self.hovering { return; }

        let new_cfg = load_dock_config();
        if (new_cfg.zoom - self.cfg.zoom).abs() > 0.01 {
            self.reload_config();
            return;
        }
        if let Some(tray) = find_primary_tray() {
            if unsafe { IsWindowVisible(tray) }.as_bool() {
                unsafe { let _ = ShowWindow(tray, SW_HIDE); }
            }
        }

        let st = unsafe { GetLocalTime() };
        let minute_changed = st.wMinute != self.last_minute;
        self.last_minute = st.wMinute;

        let sig = self.rebuild_items() ^ if want_open { 0 } else { 0xA5A5 };
        if (sig != self.last_sig || minute_changed) && self.win_shown {
            self.last_sig = sig;
            self.sync_ambient();
            self.start_anim();
        }
    }

    fn item_slot_width(&self, idx: usize) -> f32 {
        let n = self.items.len();
        let it = &self.items[idx];
        if it.is_divider() {
            if self.bar_layout == LAYOUT_ISLANDS && (idx == 1 || idx + 3 == n) {
                26.0 // Clean air gap separating the 3 floating Islands!
            } else {
                5.0
            }
        } else if it.is_clock() {
            CLOCK_W
        } else {
            BASE_ICON * it.scale.value
        }
    }

    fn tick_anim(&mut self) {
        if !self.dock_active { self.stop_anim(); return; }
        let now = Instant::now();
        let dt = now.duration_since(self.last_tick).as_secs_f32().clamp(0.001, 0.033);
        self.last_tick = now;

        let edge_active = BOTTOM_EDGE_ACTIVE.load(Ordering::Relaxed);
        if !self.cfg.auto_hide || self.hovering || edge_active {
            self.reveal.target = 1.0;
            self.show_win();
        } else {
            self.reveal.target = 0.0;
        }

        if self.theme == THEME_PRISM || self.theme == THEME_NITRO {
            self.prism_phase += dt * if self.hovering { 1.45 } else { 1.12 };
        }

        let n = self.items.len();
        let mut base_w = DOCK_PAD_X * 2.0;
        for idx in 0..n {
            if idx > 0 { base_w += ICON_GAP; }
            base_w += if self.items[idx].is_divider() {
                if self.bar_layout == LAYOUT_ISLANDS && (idx == 1 || idx + 3 == n) { 26.0 } else { 5.0 }
            } else if self.items[idx].is_clock() {
                CLOCK_W
            } else {
                BASE_ICON
            };
        }
        let start_x = (CANVAS_W - base_w) * 0.5 + DOCK_PAD_X;
        let mut cursor_x = start_x;
        let radius = 104.0_f32;
        let max_zoom = match self.bar_layout {
            LAYOUT_PILL | LAYOUT_SHELF => (1.0 + (self.cfg.zoom - 1.0) * 0.55).clamp(1.0, 1.45),
            _ => self.cfg.zoom.clamp(1.0, 2.0),
        };

        for idx in 0..n {
            let w = if self.items[idx].is_divider() {
                if self.bar_layout == LAYOUT_ISLANDS && (idx == 1 || idx + 3 == n) { 26.0 } else { 5.0 }
            } else if self.items[idx].is_clock() {
                CLOCK_W
            } else {
                BASE_ICON
            };
            let center = cursor_x + w * 0.5;
            if self.hovering && !self.items[idx].is_divider() && !self.items[idx].is_clock() && self.reveal.value > 0.5 {
                let dist = (self.mouse_x - center).abs();
                if dist < radius {
                    let t = (1.0 - dist / radius).clamp(0.0, 1.0);
                    let wave = 0.5 - 0.5 * (t * std::f32::consts::PI).cos();
                    self.items[idx].scale.target = 1.0 + (max_zoom - 1.0) * wave;
                } else {
                    self.items[idx].scale.target = 1.0;
                }
            } else {
                self.items[idx].scale.target = 1.0;
            }
            cursor_x += w + ICON_GAP;
        }

        self.label_alpha.target = if self.hovering && self.hovered_idx.is_some() && self.reveal.value > 0.7 { 1.0 } else { 0.0 };

        let mut moving = self.hovering && (self.theme == THEME_PRISM || self.theme == THEME_NITRO);
        moving |= self.reveal.step(dt, 380.0, 30.0);
        moving |= self.label_alpha.step(dt, 460.0, 30.0);
        for it in &mut self.items {
            moving |= it.scale.step(dt, 480.0, 30.0);
            moving |= it.bounce.step(dt, 380.0, 17.0);
        }

        if let Some(until) = self.toast_until {
            if now >= until { self.toast_until = None; self.toast_text.clear(); } else { moving = true; }
        }

        if self.reveal.target == 0.0 && self.reveal.value <= 0.02 {
            self.reveal.value = 0.0;
            self.reveal.vel = 0.0;
            self.hide_win();
            self.stop_anim();
            return;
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
        let st = unsafe { GetLocalTime() };
        if st.wSecond != self.cached_clock_sec {
            self.cached_clock = clock_and_battery();
            self.cached_clock_sec = st.wSecond;
        }
        let (time_s, bat_s) = (&self.cached_clock.0, &self.cached_clock.1);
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

        // Theme palette applied consistently across ALL 5 layouts
        let (glass_bg, accent, rim, dim, btn_bg) = match self.theme {
            THEME_OBSIDIAN => (0x060607_u32, 0xFFFFFF_u32, 0xE5E5E5_u32, 0xA3A3A3_u32, 0x141416_u32),
            THEME_NITRO => (0x0C0305_u32, 0xFF1E32_u32, 0xFF3D3D_u32, 0xD69CA3_u32, 0x1E060A_u32),
            THEME_MICA => (0x101520_u32, self.mica_accent, self.mica_accent, 0xA3B2C4_u32, 0x182030_u32),
            _ => (0x090B10_u32, 0x38BDF8_u32, 0x93C5FD_u32, 0x94A3B8_u32, 0x161B26_u32),
        };

        let rev = self.reveal.value.clamp(0.0, 1.0);
        self.item_rects.clear();

        unsafe {
            target.BeginDraw();
            target.SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
            target.SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE);
            target.SetTransform(&Matrix3x2 { M11: scale, M12: 0.0, M21: 0.0, M22: scale, M31: 0.0, M32: 0.0 });
            target.Clear(Some(&D2D1_COLOR_F { r: 0.0, g: 0.0, b: 0.0, a: 0.0 }));
        }

        let n = self.items.len();
        let mut content_w = DOCK_PAD_X * 2.0;
        for idx in 0..n {
            if idx > 0 { content_w += ICON_GAP; }
            content_w += self.item_slot_width(idx);
        }
        let total_w = match self.bar_layout {
            LAYOUT_PILL => (content_w + 56.0).min(CANVAS_W - 12.0),
            LAYOUT_SHELF => (content_w + 64.0).min(CANVAS_W - 8.0),
            _ => content_w.min(CANVAS_W - 12.0),
        };

        let slide_y = (1.0 - rev) * 60.0;
        let float_lift = if self.bar_floating { 11.0 } else { 6.0 };
        let dock_bottom = if self.bar_layout == LAYOUT_SHELF && !self.bar_floating {
            CANVAS_H + slide_y
        } else {
            CANVAS_H - float_lift + slide_y
        };
        let dock_top = dock_bottom - DOCK_H;
        let dock_left = (CANVAS_W - total_w) * 0.5;
        let dock_right = dock_left + total_w;
        self.dock_bounds_x = (dock_left, dock_right);

        // Precompute each item's x position so Islands & Pill backgrounds align pixel-perfectly
        let items_start_x = (CANVAS_W - content_w) * 0.5 + DOCK_PAD_X;
        let mut item_x = Vec::with_capacity(n);
        let mut cur_x = items_start_x;
        for idx in 0..n {
            item_x.push(cur_x);
            cur_x += self.item_slot_width(idx) + ICON_GAP;
        }

        let max_solid = self.bar_solid_max && app_occupies_bottom(self.hwnd);
        let glass_a = if max_solid { 0.96 } else { (0.48 + (self.bar_opacity as f32 / 100.0) * 0.46).clamp(0.48, 0.94) };

        // -------------------- Draw Layout Backdrop (5 Distinct Layouts) --------------------
        match self.bar_layout {
            LAYOUT_CLEAR => {
                // Frameless Clear: zero container bar! Just a whisper-soft grounding shadow if opacity > 0
                if self.bar_opacity > 5 {
                    let dock_r = D2D_RECT_F { left: dock_left, top: dock_top, right: dock_right, bottom: dock_bottom };
                    fill_rr(&target, &brush, dock_r, 14.0, glass_bg, (self.bar_opacity as f32 / 100.0) * 0.35 * rev);
                }
            }
            LAYOUT_PILL => {
                let rad = if self.bar_radius == 0 { 24.0 } else { (self.bar_radius as f32).clamp(8.0, 24.0) };
                let dock_r = D2D_RECT_F { left: dock_left, top: dock_top, right: dock_right, bottom: dock_bottom };
                draw_themed_capsule(&target, &brush, dock_r, rad, self.theme, glass_bg, glass_a, accent, rim, rev, self.hovering, self.mouse_x, self.prism_phase, true);
            }
            LAYOUT_ISLANDS => {
                let rad = if self.bar_radius == 0 { 16.0 } else { (self.bar_radius as f32).clamp(6.0, 24.0) };
                if n >= 5 {
                    // Left Island: [Start]
                    let l_r = D2D_RECT_F {
                        left: item_x[0] - 10.0,
                        top: dock_top,
                        right: item_x[0] + self.item_slot_width(0) + 10.0,
                        bottom: dock_bottom,
                    };
                    // Center Island: [Pinned + Running Apps]
                    let c_end = n - 4;
                    let c_r = D2D_RECT_F {
                        left: item_x[2] - 12.0,
                        top: dock_top,
                        right: item_x[c_end] + self.item_slot_width(c_end) + 12.0,
                        bottom: dock_bottom,
                    };
                    // Right Island: [Search + Clock/Battery]
                    let r_r = D2D_RECT_F {
                        left: item_x[n - 2] - 10.0,
                        top: dock_top,
                        right: item_x[n - 1] + self.item_slot_width(n - 1) + 10.0,
                        bottom: dock_bottom,
                    };
                    for island in [l_r, c_r, r_r] {
                        draw_themed_capsule(&target, &brush, island, rad, self.theme, glass_bg, glass_a, accent, rim, rev, self.hovering, self.mouse_x, self.prism_phase, true);
                    }
                }
            }
            LAYOUT_SHELF => {
                // Bottom-anchored architectural shelf flush to screen bottom, rounded top corners
                let rad = if self.bar_radius == 0 { 16.0 } else { (self.bar_radius as f32).clamp(6.0, 22.0) };
                let clip_r = D2D_RECT_F { left: 0.0, top: dock_top - 4.0, right: CANVAS_W, bottom: dock_bottom };
                let shelf_r = D2D_RECT_F { left: dock_left, top: dock_top, right: dock_right, bottom: dock_bottom + rad };
                unsafe { target.PushAxisAlignedClip(&clip_r, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE); }
                draw_themed_capsule(&target, &brush, shelf_r, rad, self.theme, glass_bg, (glass_a + 0.08).min(0.95), accent, rim, rev, self.hovering, self.mouse_x, self.prism_phase, false);
                unsafe { target.PopAxisAlignedClip(); }
            }
            _ => {
                // LAYOUT_PRISM: Signature macOS floating Liquid Glass Dock
                let rad = if self.bar_radius == 0 { DOCK_RADIUS } else { (self.bar_radius as f32).clamp(4.0, 24.0) };
                let dock_r = D2D_RECT_F { left: dock_left, top: dock_top, right: dock_right, bottom: dock_bottom };
                draw_themed_capsule(&target, &brush, dock_r, rad, self.theme, glass_bg, glass_a, accent, rim, rev, self.hovering, self.mouse_x, self.prism_phase, true);
            }
        }

        // -------------------- Draw Items & Themed App Icons --------------------
        if !self.bar_hide_line && self.bar_layout != LAYOUT_CLEAR { let tc = color_f(accent, 0.55 * rev); unsafe { brush.SetColor(&tc); target.DrawLine(Vector2 { X: dock_left + 14.0, Y: dock_top + 0.8 }, Vector2 { X: dock_right - 14.0, Y: dock_top + 0.8 }, &brush, 1.2, None); } }
        let icon_baseline = dock_bottom - 7.0;
        let mut hovered_label: Option<(String, f32, f32)> = None;

        for i in 0..n {
            let x = item_x[i];
            if self.items[i].is_divider() {
                let is_island_gap = self.bar_layout == LAYOUT_ISLANDS && (i == 1 || i + 3 == n);
                if !is_island_gap && self.bar_layout != LAYOUT_CLEAR {
                    let c = color_f(rim, 0.24 * rev);
                    unsafe {
                        brush.SetColor(&c);
                        target.DrawLine(Vector2 { X: x + 2.5, Y: dock_top + 10.0 }, Vector2 { X: x + 2.5, Y: dock_bottom - 10.0 }, &brush, 1.0, None);
                    }
                }
                continue;
            }
            if self.items[i].is_clock() {
                let cr = D2D_RECT_F { left: x, top: dock_top + 5.0, right: x + CLOCK_W, bottom: dock_bottom - 5.0 };
                self.item_rects.push((i, cr));
                let hov = self.hovered_idx == Some(i);
                if hov || self.bar_layout == LAYOUT_CLEAR {
                    fill_rr(&target, &brush, cr, 8.0, glass_bg, (if hov { 0.80 } else { 0.52 }) * rev);
                }
                self.draw_clock(&target, &dwrite, &brush, cr, 0xF8FAFC, dim, rev);
                if hov { hovered_label = Some(("Quick Settings".into(), (cr.left + cr.right) * 0.5, dock_top - 8.0)); }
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
            self.item_rects.push((i, D2D_RECT_F { left: left - 3.0, top: top - 4.0, right: right + 3.0, bottom: dock_bottom + 4.0 }));

            // In Clear mode, add subtle soft shadow disc behind each floating icon for crisp readability
            if self.bar_layout == LAYOUT_CLEAR {
                fill_rr(&target, &brush, D2D_RECT_F { left: ir.left - 2.0, top: ir.top + 1.0, right: ir.right + 2.0, bottom: ir.bottom + 3.0 }, 9.0, 0x000000, 0.42 * rev);
            }

            match &self.items[i].action {
                DockAction::StartMenu => {
                    fill_rr(&target, &brush, ir, 8.0, btn_bg, 0.96 * rev);
                    stroke_rr(&target, &brush, ir, 8.0, accent, 0.65 * rev, 1.15);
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
                    fill_rr(&target, &brush, ir, 8.0, btn_bg, 0.96 * rev);
                    stroke_rr(&target, &brush, ir, 8.0, accent, 0.65 * rev, 1.15);
                    let cx = (ir.left + ir.right) * 0.5;
                    let cy = (ir.top + ir.bottom) * 0.5;
                    let r = sz * 0.19;
                    let wc = color_f(if self.theme == THEME_NITRO { 0xFFD0D5 } else { 0xFFFFFF }, rev);
                    unsafe {
                        brush.SetColor(&wc);
                        target.DrawEllipse(&D2D1_ELLIPSE { point: Vector2 { X: cx - r * 0.2, Y: cy - r * 0.2 }, radiusX: r, radiusY: r }, &brush, 1.6, None);
                        target.DrawLine(Vector2 { X: cx + r * 0.45, Y: cy + r * 0.45 }, Vector2 { X: cx + r * 1.15, Y: cy + r * 1.15 }, &brush, 1.8, None);
                    }
                }
                _ => {
                    // Subtle Nitro demon-red back-glow behind hovered icons
                    if self.theme == THEME_NITRO && sc > 1.05 {
                        fill_rr(&target, &brush, D2D_RECT_F { left: ir.left - 3.0, top: ir.top - 3.0, right: ir.right + 3.0, bottom: ir.bottom + 3.0 }, 10.0, 0xFF1744, ((sc - 1.0) * 0.45).min(0.32) * rev);
                    }
                    let icon_path = self.items[i].icon_path.clone();
                    if let Some(bmp) = self.icons.get_themed(&target, gen, &icon_path, 64, self.theme) {
                        unsafe { target.DrawBitmap(&bmp, Some(&ir), rev, D2D1_BITMAP_INTERPOLATION_MODE_LINEAR, None); }
                    } else {
                        fill_rr(&target, &brush, ir, 8.0, btn_bg, 0.92 * rev);
                        let code: String = self.items[i].name.chars().take(2).collect();
                        self.draw_label(&target, &dwrite, &brush, &code, ir, 0xFFFFFF, rev);
                    }
                }
            }

            if self.items[i].running {
                let cx = (left + right) * 0.5;
                let dw = if self.items[i].focused { 12.0 } else { 4.5 };
                fill_rr(&target, &brush, D2D_RECT_F { left: cx - dw * 0.5, top: dock_bottom - 4.5, right: cx + dw * 0.5, bottom: dock_bottom - 1.8 }, 1.5, if self.items[i].focused { accent } else { dim }, (if self.items[i].focused { 0.98 } else { 0.70 }) * rev);
            }
            if self.hovered_idx == Some(i) {
                hovered_label = Some((self.items[i].name.clone(), (left + right) * 0.5, top - 7.0));
            }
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
                fill_rr(&target, &brush, pr, 8.0, glass_bg, 0.94 * la);
                stroke_rr(&target, &brush, pr, 8.0, accent, 0.45 * la, 1.0);
                self.draw_label(&target, &dwrite, &brush, &text, pr, 0xF8FAFC, la);
            }
        }

        if !self.toast_text.is_empty() {
            let tw = 156.0;
            let tr = D2D_RECT_F { left: CANVAS_W * 0.5 - tw * 0.5, top: 2.0, right: CANVAS_W * 0.5 + tw * 0.5, bottom: 25.0 };
            fill_rr(&target, &brush, tr, 8.0, glass_bg, 0.95);
            stroke_rr(&target, &brush, tr, 8.0, accent, 0.65, 1.0);
            let msg = self.toast_text.clone();
            self.draw_label(&target, &dwrite, &brush, &msg, tr, 0xFFFFFF, 1.0);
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

    fn on_mouse_move(&mut self, x: f32, y: f32) {
        let mut track = TRACKMOUSEEVENT { cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32, dwFlags: TME_LEAVE, hwndTrack: self.hwnd, dwHoverTime: 0 };
        unsafe { let _ = TrackMouseEvent(&mut track); }
        if y < CANVAS_H - 86.0 {
            self.hovering = false;
            self.hovered_idx = None;
            self.start_anim();
            return;
        }
        self.hovering = true;
        self.mouse_x = x;
        self.hovered_idx = self.hit_icon(x, y);
        self.start_anim();
    }

    fn on_click(&mut self, x: f32, y: f32) {
        let Some(idx) = self.hit_icon(x, y) else { return };
        if let Some(it) = self.items.get_mut(idx) {
            if !it.is_clock() { it.bounce.vel = 220.0; }
        }
        let action = self.items.get(idx).map(|i| i.action.clone());
        match action {
            Some(DockAction::StartMenu) => { let sh = to_wide("WallpaperEngine1SearchHub"); unsafe { if let Ok(h) = FindWindowW(PCWSTR(sh.as_ptr()), PCWSTR::null()) { if !h.0.is_null() && IsWindowVisible(h).as_bool() { let _ = ShowWindow(h, SW_HIDE); } } } press_win_key(); },
            Some(DockAction::QuickSettings) => open_quick_settings(),
            Some(DockAction::SearchHub) => {
                let cls = to_wide(crate::desktop::CONTROLLER_CLASS);
                unsafe {
                    if let Ok(rt) = FindWindowW(PCWSTR(cls.as_ptr()), PCWSTR::null()) {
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
        if IsIconic(hwnd).as_bool() { let _ = ShowWindow(hwnd, SW_RESTORE); }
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
        WM_ENDSESSION => { set_windows_taskbar_hidden(false); LRESULT(0) }
        WM_DOCK_RELOAD => { state.reload_config(); LRESULT(0) }
        WM_TIMER if wparam.0 == TIMER_ANIM => { state.tick_anim(); LRESULT(0) }
        WM_TIMER if wparam.0 == TIMER_POLL => { state.poll_housekeeping(); LRESULT(0) }
        WM_TIMER if wparam.0 == TIMER_AMBIENT => { if !state.anim_on && state.win_shown && state.reveal.value > 0.4 { state.prism_phase += 0.022; state.render(); } LRESULT(0) }
        WM_MOUSEMOVE => {
            let scale = state.dpi as f32 / 96.0;
            let x = (lparam.0 & 0xFFFF) as i16 as f32 / scale;
            let y = ((lparam.0 >> 16) & 0xFFFF) as i16 as f32 / scale;
            state.on_mouse_move(x, y);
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
                0, 0, 1040, 112, None, None, Some(hinst), None,
            )
        }) else { return; };
        let raw_ptr: *mut DockInner = &mut *self.inner;
        unsafe {
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, raw_ptr as isize);
            let _ = SetTimer(Some(hwnd), TIMER_POLL, 50, None);
        }
        self.inner.hwnd = hwnd;
        self.inner.reload_config();
    }
}

impl Drop for MacDockOverlay {
    fn drop(&mut self) {
        set_windows_taskbar_hidden(false);
        self.inner.stop_anim();
        if self.inner.hi_res_timer { unsafe { let _ = timeEndPeriod(1); } self.inner.hi_res_timer = false; }
        if !self.inner.hwnd.0.is_null() {
            unsafe {
                let _ = KillTimer(Some(self.inner.hwnd), TIMER_POLL);
                let _ = KillTimer(Some(self.inner.hwnd), TIMER_AMBIENT);
                SetWindowLongPtrW(self.inner.hwnd, GWLP_USERDATA, 0);
                let _ = DestroyWindow(self.inner.hwnd);
            }
            self.inner.hwnd = HWND::default();
        }
        self.inner.free_dib();
    }
}