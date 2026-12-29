$repo = "C:\dev\wallpaper-engine-1"
$dist = "C:\Apps\WallpaperEngine1"
$data = "$env:LOCALAPPDATA\WallpaperEngine1"
Set-Location $repo
$u = [System.Text.UTF8Encoding]::new($false)

function WriteUtf8($relPath, $content) {
    [System.IO.File]::WriteAllText((Join-Path $repo $relPath), $content, $u)
}

Write-Host "[1/4] Rebuilding mac_dock.rs (replaces Windows taskbar, zero-lag PID cache, Start + Clock/Battery)..." -ForegroundColor Cyan
$macDockRs = @'
//! Native macOS-style Liquid Glass / Optical Prism Dock that cleanly replaces the Windows taskbar.
//! - Hides Shell_TrayWnd while enabled and ALWAYS restores it cleanly on exit or toggle-off.
//! - Zero-lag architecture: pinned apps validated once, running PIDs cached in HashMap (no repeated OpenProcess/COM).
//! - Built-in Start button (left), parabolic hover-magnifying apps (center), Search Hub + Clock/Battery (right).

use crate::app_icons::{target_exists, IconAtlas};
use crate::d2d_shared;
use crate::search_hub::{
    color_f, data_dir, draw_optical_prism_effects, load_theme, windows_accent_rgb, THEME_MICA,
    THEME_NITRO, THEME_PRISM,
};
use crate::shell_icons::shell_open;
use crate::strings::to_wide;
use std::collections::{HashMap, HashSet};
use std::ffi::c_void;
use std::path::Path;
use std::time::Instant;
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
    keybd_event, KEYBD_EVENT_FLAGS, KEYEVENTF_KEYUP, TME_LEAVE, TRACKMOUSEEVENT, TrackMouseEvent,
};
use windows::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DefWindowProcW, DestroyWindow, EnumWindows, FindWindowW, GetAncestor,
    GetClassNameW, GetForegroundWindow, GetWindowLongPtrW, GetWindowLongW, GetWindowTextLengthW,
    GetWindowTextW, GetWindowThreadProcessId, GA_ROOTOWNER, GWL_EXSTYLE, GWLP_USERDATA,
    HWND_TOPMOST, IDC_ARROW, IsIconic, IsWindowVisible, IsZoomed, KillTimer, LoadCursorW,
    PostMessageW, RegisterClassExW, SetForegroundWindow, SetTimer, SetWindowLongPtrW,
    SetWindowPos, ShowWindow, SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOSIZE, SW_HIDE, SW_MINIMIZE,
    SW_RESTORE, SW_SHOW, SW_SHOWNOACTIVATE, ULW_ALPHA, UpdateLayeredWindow, WM_ENDSESSION,
    WM_ERASEBKGND, WM_LBUTTONDOWN, WM_LBUTTONUP, WM_MOUSEMOVE, WM_MOUSEWHEEL, WM_RBUTTONUP,
    WM_TIMER, WNDCLASSEXW, WS_EX_LAYERED, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_EX_TOPMOST,
    WS_POPUP,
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

// -------------------- Windows Taskbar Replacement Helpers --------------------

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
    // Always suppress the legacy overlapping static HUD window
    let old_hud = to_wide("LiteWallTaskbarHud");
    unsafe {
        if let Ok(h) = FindWindowW(PCWSTR(old_hud.as_ptr()), PCWSTR::null()) {
            if !h.0.is_null() {
                let _ = ShowWindow(h, SW_HIDE);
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
    // Win + A opens Windows 11 Quick Settings (Wi-Fi, Volume, Brightness, Battery)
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

struct RunningWin {
    hwnd: HWND,
    exe_path: String,
    exe_name: String,
    clean_name: String,
    focused: bool,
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

    // O(1) cached PID lookup -> zero OpenProcess overhead when 20+ windows are open!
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

fn foreground_is_maximized(own_hwnd: HWND) -> bool {
    unsafe {
        let fg = GetForegroundWindow();
        if fg.0.is_null() || fg == own_hwnd { return false; }
        let mut cls_buf = [0u16; 48];
        let clen = GetClassNameW(fg, &mut cls_buf) as usize;
        let cls = String::from_utf16_lossy(&cls_buf[..clen]);
        if matches!(cls.as_str(), "Progman" | "WorkerW" | "Shell_TrayWnd" | "WallpaperEngine1SearchHub" | "WallpaperEngine1SmartHud") {
            return false;
        }
        IsZoomed(fg).as_bool()
    }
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
    item_rects: Vec<(usize, D2D_RECT_F)>,
}

impl DockInner {
    fn new() -> Self {
        let mut s = Self {
            hwnd: HWND::default(),
            cfg: load_dock_config(),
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
            item_rects: Vec::with_capacity(24),
        };
        s.refresh_pinned_cache();
        s.rebuild_items();
        s
    }

    /// Validated ONCE on startup/reload — zero blocking COM calls during normal use!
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
        if self.pid_cache.len() > 160 {
            self.pid_cache.clear();
        }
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
        // 1. Start Menu button on left end of Dock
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

        // 2. Pinned apps (from fast memory cache)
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

        // 3. Extra live running apps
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

        // 4. Search Hub + Compact Clock/Battery Quick Settings pill on right end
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
        if !self.cfg.enabled {
            self.stop_anim();
            set_windows_taskbar_hidden(false);
            unsafe { let _ = ShowWindow(self.hwnd, SW_HIDE); }
            self.free_dib();
        } else {
            set_windows_taskbar_hidden(true);
            self.position_window();
            self.refresh_pinned_cache();
            self.last_sig = self.rebuild_items();
            unsafe {
                let _ = ShowWindow(self.hwnd, SW_SHOWNOACTIVATE);
                let _ = SetWindowPos(self.hwnd, Some(HWND_TOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
            }
            self.start_anim();
        }
    }

    fn show_toast(&mut self, msg: String) {
        self.toast_text = msg;
        self.toast_until = Some(Instant::now() + std::time::Duration::from_millis(1200));
        self.start_anim();
    }

    fn poll_housekeeping(&mut self) {
        if !self.cfg.enabled || self.hovering { return; }
        let new_theme = load_theme();
        let new_cfg = load_dock_config();
        if new_theme != self.theme || (new_cfg.zoom - self.cfg.zoom).abs() > 0.01 || new_cfg.enabled != self.cfg.enabled {
            self.reload_config();
            return;
        }
        // Keep native taskbar hidden if Windows tried to revive it
        set_windows_taskbar_hidden(true);

        let st = unsafe { GetLocalTime() };
        let minute_changed = st.wMinute != self.last_minute;
        self.last_minute = st.wMinute;

        let max_fg = self.cfg.auto_hide && foreground_is_maximized(self.hwnd);
        let want_rev = if max_fg { 0.0 } else { 1.0 };
        let sig = self.rebuild_items() ^ if max_fg { 0xA5A5 } else { 0 };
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
        if !self.cfg.enabled { self.stop_anim(); return; }
        let now = Instant::now();
        let dt = now.duration_since(self.last_tick).as_secs_f32();
        self.last_tick = now;

        if self.hovering {
            self.reveal.target = 1.0;
        } else if self.cfg.auto_hide && foreground_is_maximized(self.hwnd) {
            self.reveal.target = 0.0;
        } else {
            self.reveal.target = 1.0;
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

        let mut moving = false;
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

        let (glass_bg, accent, rim, dim) = match self.theme {
            THEME_NITRO => (0x0E090B_u32, 0xE53935_u32, 0xFF6B66_u32, 0xA89296_u32),
            THEME_MICA => (0x12161E_u32, self.mica_accent, self.mica_accent, 0x9AA6B5_u32),
            THEME_PRISM => (0x090B10_u32, 0x38BDF8_u32, 0x93C5FD_u32, 0x94A3B8_u32),
            _ => (0x0B0C0F_u32, 0xFFFFFF_u32, 0xE2E5EC_u32, 0x8E95A2_u32),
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

        if rev < 0.08 {
            // Invisible bottom edge trigger + glowing macOS pill handle when auto-hidden
            fill_rr(&target, &brush, D2D_RECT_F { left: CANVAS_W * 0.5 - 160.0, top: CANVAS_H - 12.0, right: CANVAS_W * 0.5 + 160.0, bottom: CANVAS_H }, 6.0, glass_bg, 0.02);
            fill_rr(&target, &brush, D2D_RECT_F { left: CANVAS_W * 0.5 - 64.0, top: CANVAS_H - 5.0, right: CANVAS_W * 0.5 + 64.0, bottom: CANVAS_H - 1.5 }, 2.0, accent, 0.58);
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

            // Grounded shadow + Liquid Glass / Optical Prism floating dock
            fill_rr(&target, &brush, D2D_RECT_F { left: dock_r.left + 2.0, top: dock_r.top + 3.0, right: dock_r.right - 2.0, bottom: dock_r.bottom + 4.0 }, DOCK_RADIUS, 0x000000, 0.42 * rev);
            fill_rr(&target, &brush, dock_r, DOCK_RADIUS, glass_bg, 0.88 * rev);
            if self.theme == THEME_PRISM {
                let norm = ((self.mouse_x - dock_left) / total_w.max(1.0)).clamp(0.0, 1.0);
                draw_optical_prism_effects(&target, &brush, dock_r, DOCK_RADIUS, rev, if self.hovering { norm } else { 0.5 });
            } else {
                stroke_rr(&target, &brush, dock_r, DOCK_RADIUS, rim, 0.25 * rev, 1.05);
                let cx = if self.hovering { self.mouse_x.clamp(dock_r.left + 24.0, dock_r.right - 24.0) } else { CANVAS_W * 0.5 };
                let c = color_f(accent, (if self.hovering { 0.62 } else { 0.30 }) * rev);
                unsafe {
                    brush.SetColor(&c);
                    target.DrawLine(
                        Vector2 { X: (cx - 56.0).max(dock_r.left + 14.0), Y: dock_r.top + 1.0 },
                        Vector2 { X: (cx + 56.0).min(dock_r.right - 14.0), Y: dock_r.top + 1.0 },
                        &brush, 1.3, None,
                    );
                }
            }

            let mut x = dock_left + DOCK_PAD_X;
            let icon_baseline = dock_bottom - 8.0;
            let mut hovered_label: Option<(String, f32, f32)> = None;

            for i in 0..self.items.len() {
                if self.items[i].is_divider() {
                    let c = color_f(rim, 0.22 * rev);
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
                    if hov {
                        fill_rr(&target, &brush, cr, 8.0, 0xFFFFFF, 0.10 * rev);
                    }
                    self.draw_clock(&target, &dwrite, &brush, cr, 0xF5F6F8, dim, rev);
                    if hov {
                        hovered_label = Some(("Quick Settings".into(), (cr.left + cr.right) * 0.5, dock_top - 8.0));
                    }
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
                        // Crisp 4-pane geometric Start emblem
                        fill_rr(&target, &brush, ir, 8.0, 0x1A1E28, 0.96 * rev);
                        stroke_rr(&target, &brush, ir, 8.0, accent, 0.55 * rev, 1.1);
                        let pad = sz * 0.25;
                        let gap = (sz * 0.08).max(2.0);
                        let tile = (sz - pad * 2.0 - gap) * 0.5;
                        for (gx, gy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                            let px = ir.left + pad + gx as f32 * (tile + gap);
                            let py = ir.top + pad + gy as f32 * (tile + gap);
                            fill_rr(&target, &brush, D2D_RECT_F { left: px, top: py, right: px + tile, bottom: py + tile }, 2.0, accent, 0.95 * rev);
                        }
                    }
                    DockAction::SearchHub => {
                        fill_rr(&target, &brush, ir, 8.0, 0x1A1E28, 0.96 * rev);
                        stroke_rr(&target, &brush, ir, 8.0, accent, 0.55 * rev, 1.1);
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
                            unsafe {
                                target.DrawBitmap(&bmp, Some(&ir), rev, D2D1_BITMAP_INTERPOLATION_MODE_LINEAR, None);
                            }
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
                    fill_rr(&target, &brush, pr, 8.0, glass_bg, 0.94 * la);
                    stroke_rr(&target, &brush, pr, 8.0, rim, 0.28 * la, 1.0);
                    self.draw_label(&target, &dwrite, &brush, &text, pr, 0xF5F6F8, la);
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
            let _ = SetTimer(Some(hwnd), TIMER_POLL, 2500, None);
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

Write-Host "[2/4] Aligning 2->6 SmartHud cleanly at bottom-left & killing legacy overlapping HUD..." -ForegroundColor Cyan
$hudPath = Join-Path $repo "crates\litewall-win\src\smart_hud.rs"
$hc = [IO.File]::ReadAllText($hudPath)
$hc = $hc.Replace("const HUD_LEFT_DIP: f32 = 158.0;", "const HUD_LEFT_DIP: f32 = 14.0;")
$hc = $hc.Replace("self.win_y = mi.rcMonitor.bottom - bar_h + (bar_h - px_h) / 2;", "self.win_y = mi.rcMonitor.bottom - (48.0 * scale).round() as i32 + ((48.0 - PILL_H) * 0.5 * scale).round() as i32;")
[IO.File]::WriteAllText($hudPath, $hc, $u)

Write-Host "[3/4] Compiling Step 1..." -ForegroundColor Cyan
cargo build --release --workspace
if ($LASTEXITCODE -ne 0) {
    Write-Host "`nCompile failed! Paste the red error lines above." -ForegroundColor Red
    return
}

Write-Host "[4/4] Deploying Step 1 & exporting step2_sources.txt (Start Menu + Full Themes)..." -ForegroundColor Green
Stop-Process -Name "WallpaperEngine1","WallpaperEngine1.Runtime" -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 600
Copy-Item "$repo\target\release\WallpaperEngine1.exe"        "$dist\WallpaperEngine1.exe" -Force
Copy-Item "$repo\target\release\WallpaperEngine1Runtime.exe" "$dist\WallpaperEngine1.Runtime.exe" -Force
Copy-Item "$repo\target\release\litewall_taskbar_tap.dll"    "$dist\WallpaperEngine1.TaskbarTap.dll" -Force

# Force legacy overlapping HUD off
$oldHud = '{"avoid_widgets":true,"compact":true,"cpu_unit":"pct","enabled":false,"gpu_unit":"pct","net_unit":"bytes","ram_unit":"pct","refresh_ms":2000,"schema":1,"show_cpu":true,"show_gpu":false,"show_net":false,"show_ram":true,"show_ssd":false,"ssd_unit":"speed"}'
[IO.File]::WriteAllText("$data\taskbar-hud.json", $oldHud, $u)

# Safety helper: 1-click script to restore Windows taskbar if you ever force-kill the app
$restorePs = @'
Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public class TB { [DllImport("user32.dll")] public static extern IntPtr FindWindow(string cls, string title); [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd); }'
foreach ($c in "Shell_TrayWnd","Shell_SecondaryTrayWnd") { $h = [TB]::FindWindow($c, $null); if ($h -ne [IntPtr]::Zero) { [TB]::ShowWindow($h, 5) | Out-Null } }
'@
[IO.File]::WriteAllText("$dist\RestoreWindowsTaskbar.ps1", $restorePs, $u)

Start-Process "$dist\WallpaperEngine1.exe"
Write-Host "`nSTEP 1 LIVE!" -ForegroundColor Green
Write-Host " - Windows taskbar replaced by your zero-lag macOS Dock (Start, Apps, Search Hub, Clock/Battery)" -ForegroundColor Cyan
Write-Host " - Bottom-left 2->6 Hover-Expand Telemetry Pill (no overlap!)" -ForegroundColor Cyan

# Export exact Start Menu tap & UI theme source for Step 2
$scan = "$repo\step2_sources.txt"
& {
    "=== START_MENU.RS (first 240 lines) ==="
    Get-Content "$repo\crates\litewall-taskbar-tap\src\start_menu.rs" -TotalCount 240
    "=== START_MENU.RS (lines 241-480) ==="
    Get-Content "$repo\crates\litewall-taskbar-tap\src\start_menu.rs" | Select-Object -Skip 240 -First 240
    "=== RENDER.RS COLOR USAGE COUNT ==="
    Select-String -Path "$repo\crates\litewall-ui\src\render.rs" -Pattern "\b(BG|SIDEBAR_BG|WELL|SURFACE_LO|SURFACE|SURFACE_TOP|SURFACE_HI|SURFACE_ACTIVE|LINE_SOFT|LINE|LINE_LIT|FAINT|MUTED|TEXT2|TEXT|WHITE)\b" | Measure-Object | Select-Object -ExpandProperty Count
} | Out-File $scan -Encoding UTF8
notepad $scan