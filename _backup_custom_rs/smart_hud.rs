//! Upward-Expanding Live Stats Telemetry Pill synced with the Prism Dock bottom-edge reveal.
//! - Completely hides (SW_HIDE) while apps are open (zero blocked clicks, 0% CPU).
//! - Glides smoothly up together with the Prism Dock when your mouse touches the bottom edge.
//! - Expands UPWARDS on hover to show all enabled Desktop -> Live Stats metrics (never overlaps Dock).

use crate::d2d_shared;
use crate::fileio;
use crate::mac_dock::{app_occupies_bottom, is_prism_taskbar_mode, read_prism_bar_style, BOTTOM_EDGE_ACTIVE};
use crate::search_hub::{
    color_f, data_dir, draw_nitro_demon_effects, draw_optical_prism_animated, load_theme, windows_accent_rgb, THEME_MICA,
    THEME_NITRO, THEME_PRISM,
};
use crate::strings::to_wide;
use std::ffi::c_void;
use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};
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
    CreateWindowExW, DefWindowProcW, DestroyWindow, GetCursorPos, GetWindowLongPtrW,
    GWLP_USERDATA, HWND_TOPMOST, IDC_ARROW, KillTimer, LoadCursorW, PostMessageW, RegisterClassExW,
    SetTimer, SetWindowLongPtrW, SetWindowPos, ShowWindow, SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOSIZE,
    SW_HIDE, SW_SHOWNOACTIVATE, ULW_ALPHA, UpdateLayeredWindow, WM_ERASEBKGND, WM_MOUSEMOVE,
    WM_TIMER, WNDCLASSEXW, WS_EX_LAYERED, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_EX_TOPMOST,
    WS_POPUP,
};
use windows_numerics::{Matrix3x2, Vector2};

const WM_MOUSELEAVE_CODE: u32 = 0x02A3;
const WM_HUD_RELOAD: u32 = 0x8001;
const TIMER_ANIM: usize = 91;
const TIMER_TICK: usize = 92;
const TIMER_AMBIENT: usize = 93;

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
    compact: bool,
    ram_unit_code: u8,
    net_bits: bool,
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
            compact: true,
            ram_unit_code: 0,
            net_bits: false,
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
    cfg.avoid_widgets = j.bool_field("avoid_widgets").unwrap_or(true); cfg.compact = j.bool_field("compact").unwrap_or(true); cfg.ram_unit_code = match j.str_field("ram_unit").unwrap_or("pct") { "gb" => 1, "used_total" => 2, "free" => 3, _ => 0 }; cfg.net_bits = j.str_field("net_unit").unwrap_or("bytes") == "bits";
    cfg.refresh_ms = (j.num_field("refresh_ms").unwrap_or(2000.0) as u32).clamp(500, 4000);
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

fn fmt_rate_u(bps: u64, bits: bool) -> String { if bits { let b = bps * 8; if b >= 1_000_000 { format!("{:.1}Mb", b as f64 / 1_000_000.0) } else { format!("{}Kb", b / 1000) } } else if bps >= 1_048_576 { format!("{:.1}M/s", bps as f64 / 1_048_576.0) } else { format!("{}K/s", bps / 1024) } }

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
    bar_opacity: u8,
    bar_radius: u8,
    win_shown: bool,
    mica_accent: u32,
    hovering: bool,
    expand: f32,
    expand_vel: f32,
    reveal: f32,
    reveal_vel: f32,
    prism_phase: f32,
    last_tick: Instant,
    last_sample_at: Instant,
    anim_on: bool,
    ambient_on: bool,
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
    lbl_fmt: Option<IDWriteTextFormat>,
    val_fmt: Option<IDWriteTextFormat>,
    row_lbl_fmt: Option<IDWriteTextFormat>,
    row_val_fmt: Option<IDWriteTextFormat>,
    slashed: Option<IDWriteTypography>,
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
            bar_opacity: 0,
            bar_radius: 0,
            win_shown: false,
            mica_accent: windows_accent_rgb(),
            hovering: false,
            expand: 0.0,
            expand_vel: 0.0,
            reveal: 1.0,
            reveal_vel: 0.0,
            prism_phase: 0.0,
            last_tick: Instant::now(),
            last_sample_at: Instant::now(),
            anim_on: false,
            ambient_on: false,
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
        let mut rows = Vec::with_capacity(7);
        if self.cfg.show_cpu {
            rows.push(MetricRow { label: "CPU", value: format!("{}%", self.cpu_pct), pct: Some(self.cpu_pct as f32 / 100.0) });
        }
        if self.cfg.show_ram {
            rows.push(MetricRow {
                label: "RAM",
                value: match self.cfg.ram_unit_code { 1 => format!("{:.1}G", self.ram_used_gb), 2 => format!("{:.1}/{:.0}G", self.ram_used_gb, self.ram_tot_gb), 3 => format!("{:.1}G fr", (self.ram_tot_gb - self.ram_used_gb).max(0.0)), _ => format!("{}%", self.ram_pct) },
                pct: Some(self.ram_pct as f32 / 100.0),
            });
        }
        if self.cfg.show_gpu {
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
        if self.cfg.show_ram && out.len() < 2 { let rs = match self.cfg.ram_unit_code { 1 => format!("{:.1}G", self.ram_used_gb), 3 => format!("{:.1}G", (self.ram_tot_gb - self.ram_used_gb).max(0.0)), _ => format!("{}%", self.ram_pct) }; out.push(("RAM", rs)); }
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

        if include_all { if self.cfg.show_net {
            let now = Instant::now();
            let secs = now.duration_since(self.prev_sample).as_secs_f64().max(0.25);
            let (rx, tx) = net_totals();
            if rx >= self.prev_rx && tx >= self.prev_tx {
                self.net_down = fmt_rate_u(((rx - self.prev_rx) as f64 / secs) as u64, self.cfg.net_bits);
                self.net_up = fmt_rate_u(((tx - self.prev_tx) as f64 / secs) as u64, self.cfg.net_bits);
            }
            self.prev_rx = rx;
            self.prev_tx = tx;
            self.prev_sample = now;

            } if self.cfg.show_ssd { let root = to_wide("C:\\");
            let mut avail = 0u64;
            let mut total = 0u64;
            if unsafe { GetDiskFreeSpaceExW(PCWSTR(root.as_ptr()), Some(&mut avail), Some(&mut total), None) }.is_ok() {
                self.ssd_free_gb = (avail / 1_073_741_824) as u32;
            }
            } let mut sps = SYSTEM_POWER_STATUS::default();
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

    fn sync_ambient(&mut self) {
        let want = self.cfg.enabled && self.win_shown && (self.theme == THEME_PRISM || self.theme == THEME_NITRO);
        if want && !self.ambient_on && !self.hwnd.0.is_null() {
            unsafe { let _ = SetTimer(Some(self.hwnd), TIMER_AMBIENT, 40, None); }
            self.ambient_on = true;
        } else if !want && self.ambient_on && !self.hwnd.0.is_null() {
            unsafe { let _ = KillTimer(Some(self.hwnd), TIMER_AMBIENT); }
            self.ambient_on = false;
        }
    }

    fn reload_config(&mut self) {
        self.cfg = load_hud_cfg();
        self.theme = load_theme();
        let (pm, bo, br) = read_prism_bar_style();
        self.prism_mode = pm;
        self.bar_opacity = bo;
        self.bar_radius = br;
        self.mica_accent = windows_accent_rgb();
        if !self.cfg.enabled {
            self.stop_anim();
            self.hide_win();
            self.free_dib();
            return;
        }
        self.position_window();
        self.sync_ambient();
        self.start_anim();
    }

    fn should_be_revealed(&self) -> bool {
        if !self.prism_mode {
            return true;
        }
        if self.hovering || BOTTOM_EDGE_ACTIVE.load(Ordering::Relaxed) {
            return true;
        }
        !app_occupies_bottom(self.hwnd)
    }

    fn tick_poll(&mut self) {
        let now = Instant::now();
        let scale = self.dpi as f32 / 96.0;

        // Anti-stuck-hover guard
        if self.hovering {
            let mut pt = POINT::default();
            if unsafe { GetCursorPos(&mut pt) }.is_ok() {
                let lx = (pt.x - self.win_x) as f32 / scale;
                let ly = (pt.y - self.win_y) as f32 / scale;
                if lx < -6.0 || lx > CANVAS_W + 6.0 || ly < 0.0 || ly > CANVAS_H + 6.0 {
                    self.hovering = false;
                    self.start_anim();
                }
            }
        }

        let want_rev = if self.cfg.enabled && self.should_be_revealed() { 1.0 } else { 0.0 };
        if (want_rev - self.reveal).abs() > 0.04 {
            if want_rev > 0.5 {
                self.sample_metrics(self.hovering);
                self.show_win();
            }
            self.start_anim();
        }

        if now.duration_since(self.last_sample_at) >= Duration::from_millis(self.cfg.refresh_ms as u64) {
            self.last_sample_at = now;
            let new_cfg = load_hud_cfg();
            let (new_prism, new_op, new_rad) = read_prism_bar_style();
            let new_theme = load_theme(); if new_cfg != self.cfg || new_prism != self.prism_mode || new_op != self.bar_opacity || new_rad != self.bar_radius || new_theme != self.theme {
                self.reload_config();
                return;
            }
            if !self.cfg.enabled { return; }
            self.sample_metrics(self.hovering);
            if self.win_shown && self.reveal > 0.05 {
                self.render();
            }
        }
    }

    fn tick_anim(&mut self) {
        if !self.cfg.enabled { self.stop_anim(); return; }
        let now = Instant::now();
        let dt = now.duration_since(self.last_tick).as_secs_f32().clamp(0.001, 0.033);
        self.last_tick = now;

        let rev_target = if self.should_be_revealed() { 1.0 } else { 0.0 };
        let exp_target = if self.hovering { 1.0 } else { 0.0 };
        if rev_target > 0.5 {
            self.show_win();
        }

        if self.theme == THEME_PRISM || self.theme == THEME_NITRO {
            self.prism_phase += dt * if self.hovering { 1.45 } else { 1.12 };
        }

        let f1 = 380.0 * (rev_target - self.reveal) - 30.0 * self.reveal_vel;
        self.reveal_vel += f1 * dt;
        self.reveal += self.reveal_vel * dt;
        let rev_done = (rev_target - self.reveal).abs() < 0.004 && self.reveal_vel.abs() < 0.025;
        if rev_done { self.reveal = rev_target; self.reveal_vel = 0.0; }

        let f2 = 380.0 * (exp_target - self.expand) - 29.0 * self.expand_vel;
        self.expand_vel += f2 * dt;
        self.expand += self.expand_vel * dt;
        let exp_done = (exp_target - self.expand).abs() < 0.004 && self.expand_vel.abs() < 0.025;
        if exp_done { self.expand = exp_target; self.expand_vel = 0.0; }

        if rev_target == 0.0 && self.reveal <= 0.02 {
            self.reveal = 0.0;
            self.reveal_vel = 0.0;
            self.expand = 0.0;
            self.expand_vel = 0.0;
            self.hide_win();
            self.stop_anim();
            return;
        }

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

        let use_prism = self.theme == THEME_PRISM;
        let (bg, rim, accent, dim, fg) = if use_prism {
            (0x090B10_u32, 0x93C5FD_u32, 0x38BDF8_u32, 0x94A3B8_u32, 0xF8FAFC_u32)
        } else {
            match self.theme {
                THEME_NITRO => (0x0C0305_u32, 0xFF1E32_u32, 0xFF1E32_u32, 0xD69CA3_u32, 0xFFF5F6_u32),
                THEME_MICA => (0x12161E_u32, self.mica_accent, self.mica_accent, 0x9AA6B5_u32, 0xF4F7FA_u32),
                _ => (0x060607_u32, 0xE5E5E5_u32, 0xFFFFFF_u32, 0xA3A3A3_u32, 0xFFFFFF_u32),
            }
        };

        let rev = self.reveal.clamp(0.0, 1.0);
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

        let slide_y = (1.0 - rev) * 48.0;
        let bottom = CANVAS_H - 6.0 + slide_y;
        let top = bottom - cur_h;
        let pill_r = D2D_RECT_F { left: 4.0, top, right: 4.0 + PILL_W, bottom };

        let pill_rad = if self.bar_radius == 0 { 12.0 } else { (self.bar_radius as f32).clamp(4.0, 18.0) };
        let glass_a = if use_prism { (0.46 + (self.bar_opacity as f32 / 100.0) * 0.48).clamp(0.46, 0.94) } else { 0.84 };
        let bgc = color_f(bg, glass_a * rev);
        unsafe {
            brush.SetColor(&bgc);
            target.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: pill_r, radiusX: pill_rad, radiusY: pill_rad }, &brush);
        }

        if use_prism {
            draw_optical_prism_animated(&target, &brush, pill_r, pill_rad, rev, 0.25 + 0.5 * exp, self.prism_phase);
        } else if self.theme == THEME_NITRO {
            draw_nitro_demon_effects(&target, &brush, pill_r, pill_rad, rev, 0.25 + 0.5 * exp, self.prism_phase);
        } else {
            let rc = color_f(rim, (if self.hovering { 0.46 } else { 0.22 }) * rev);
            unsafe {
                brush.SetColor(&rc);
                target.DrawRoundedRectangle(&D2D1_ROUNDED_RECT { rect: pill_r, radiusX: pill_rad, radiusY: pill_rad }, &brush, 1.0, None);
            }
        }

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
        WM_TIMER if wparam.0 == TIMER_TICK => { state.tick_poll(); LRESULT(0) }
        WM_TIMER if wparam.0 == TIMER_AMBIENT => { if !state.anim_on && state.win_shown && state.reveal > 0.4 { state.prism_phase += 0.045; state.render(); } LRESULT(0) }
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
            let _ = SetTimer(Some(hwnd), TIMER_TICK, 120, None);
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
                let _ = KillTimer(Some(self.inner.hwnd), TIMER_TICK);
                let _ = KillTimer(Some(self.inner.hwnd), TIMER_AMBIENT);
                SetWindowLongPtrW(self.inner.hwnd, GWLP_USERDATA, 0);
                let _ = DestroyWindow(self.inner.hwnd);
            }
            self.inner.hwnd = HWND::default();
        }
        self.inner.free_dib();
    }
}