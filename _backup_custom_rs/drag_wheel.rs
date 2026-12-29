//! Transparent Drag-Action Wheel (0% idle CPU, wakes on Explorer/Desktop file drags).
//! Drop files onto any of the 4 crystal slices:
//!   - Top:    Copy to Clipboard (CF_HDROP)
//!   - Right:  Move To... (Windows 11 folder picker on background thread)
//!   - Bottom: Properties (native Windows File Properties dialog)
//!   - Left:   Share -> expands into a ring of your open apps (click to focus & paste/send!)

use crate::app_icons::IconAtlas;
use crate::d2d_shared;
use crate::mac_dock::{bring_window_forward, enumerate_open_apps, RunningWin, DRAG_ACTIVE_FLAG};
use crate::search_hub::{
    color_f, draw_nitro_demon_effects, draw_optical_prism_animated, load_theme, windows_accent_rgb,
    THEME_MICA, THEME_NITRO, THEME_OBSIDIAN, THEME_PRISM,
};
use crate::strings::to_wide;
use std::ffi::c_void;
use std::path::Path;
use std::sync::atomic::Ordering;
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
    CreateWindowExW, DefWindowProcW, DestroyWindow, FindWindowW, GetAncestor, GetClassNameW,
    GetCursorPos, GetWindowLongPtrW, GetWindowRect, GA_ROOT, GWLP_USERDATA, HWND_TOPMOST,
    IDC_ARROW, IsWindowVisible, KillTimer, LoadCursorW, RegisterClassExW, SetTimer,
    SetWindowLongPtrW, SetWindowPos, ShowWindow, SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOSIZE, SW_HIDE,
    SW_SHOWNOACTIVATE, ULW_ALPHA, UpdateLayeredWindow, WM_ERASEBKGND, WM_KEYDOWN, WM_LBUTTONUP,
    WM_MOUSEMOVE, WM_RBUTTONUP, WM_TIMER, WNDCLASSEXW, WS_EX_LAYERED, WS_EX_NOACTIVATE,
    WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_POPUP,
};
use windows_numerics::{Matrix3x2, Vector2};

const WM_DROPFILES: u32 = 0x0233;
const WM_COPYDATA: u32 = 0x004A;
const WM_COPYGLOBALDATA: u32 = 0x0049;
const MSGFLT_ALLOW: u32 = 1;
const TIMER_WATCH: usize = 95;
const TIMER_ANIM: usize = 96;
const WHEEL_SIZE: f32 = 288.0;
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
    fn ChangeWindowMessageFilterEx(hwnd: HWND, message: u32, action: u32, pchangefilterstruct: *mut c_void) -> i32;
    fn WindowFromPoint(point: POINT) -> HWND;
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
            keybd_event(0x11, 0, KEYBD_EVENT_FLAGS(0), 0);
            keybd_event(0x56, 0, KEYBD_EVENT_FLAGS(0), 0);
            keybd_event(0x56, 0, KEYEVENTF_KEYUP, 0);
            keybd_event(0x11, 0, KEYEVENTF_KEYUP, 0);
        }
    });
}

fn lmb_pressed() -> bool {
    unsafe { (GetAsyncKeyState(0x01) as u16 & 0x8000) != 0 }
}

fn sys_drag_image_visible() -> bool {
    let cls = to_wide("SysDragImage");
    unsafe {
        if let Ok(h) = FindWindowW(PCWSTR(cls.as_ptr()), PCWSTR::null()) {
            return !h.0.is_null() && IsWindowVisible(h).as_bool();
        }
    }
    false
}

/// Checks if a left-click originated inside the Desktop icons area or File Explorer file list
/// (strictly ignoring Explorer titlebar/tabs & window resize borders!).
fn point_in_file_surface(pt: POINT) -> bool {
    unsafe {
        let hwnd = WindowFromPoint(pt);
        if hwnd.0.is_null() { return false; }
        let mut buf = [0u16; 64];
        let n = GetClassNameW(hwnd, &mut buf) as usize;
        let cls = String::from_utf16_lossy(&buf[..n]);
        let root = GetAncestor(hwnd, GA_ROOT);
        let mut rbuf = [0u16; 64];
        let rn = if !root.0.is_null() { GetClassNameW(root, &mut rbuf) as usize } else { 0 };
        let rcls = String::from_utf16_lossy(&rbuf[..rn]);

        if matches!(cls.as_str(), "SysListView32" | "SHELLDLL_DefView")
            || matches!(rcls.as_str(), "Progman" | "WorkerW")
        {
            return true;
        }
        if rcls == "CabinetWClass" {
            let mut wr = RECT::default();
            if GetWindowRect(root, &mut wr).is_ok() {
                // Exclude top 108px (tabs + toolbar/address bar) and 10px resize edges
                if pt.y < wr.top + 108 || pt.x < wr.left + 10 || pt.x > wr.right - 10 || pt.y > wr.bottom - 10 {
                    return false;
                }
            }
            return matches!(cls.as_str(), "DirectUIHWND" | "UIItemsView" | "SysListView32" | "SHELLDLL_DefView" | "Microsoft.UI.Content.DesktopChildSiteBridge");
        }
        false
    }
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
    theme: u8,
    mica_accent: u32,
    mode: WheelMode,
    open_val: f32,
    open_vel: f32,
    prism_phase: f32,
    hovered_idx: Option<usize>,
    prev_lmb: bool,
    drag_armed: bool,
    drag_start_pt: POINT,
    release_grace_until: Option<Instant>,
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
            theme: load_theme(),
            mica_accent: windows_accent_rgb(),
            mode: WheelMode::Hidden,
            open_val: 0.0,
            open_vel: 0.0,
            prism_phase: 0.0,
            hovered_idx: None,
            prev_lmb: false,
            drag_armed: false,
            drag_start_pt: POINT::default(),
            release_grace_until: None,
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
            win_y: 44,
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
        self.win_y = mi.rcMonitor.top + (38.0 * scale).round() as i32;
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
        self.theme = load_theme();
        self.mica_accent = windows_accent_rgb();
        self.position_window();
        self.mode = WheelMode::Actions;
        self.release_grace_until = None;
        self.hovered_idx = None;
        self.open_val = 0.08;
        self.open_vel = 0.0;
        DRAG_ACTIVE_FLAG.store(true, Ordering::Relaxed);
        self.render();
        unsafe {
            let _ = ShowWindow(self.hwnd, SW_SHOWNOACTIVATE);
            let _ = SetWindowPos(self.hwnd, Some(HWND_TOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        }
        self.start_anim();
    }

    fn show_toast(&mut self, msg: String) {
        self.mode = WheelMode::Toast;
        self.release_grace_until = None;
        self.toast_msg = msg;
        self.toast_until = Some(Instant::now() + Duration::from_millis(1200));
        DRAG_ACTIVE_FLAG.store(false, Ordering::Relaxed);
        self.start_anim();
    }

    fn hide_now(&mut self) {
        self.mode = WheelMode::Hidden;
        self.open_val = 0.0;
        self.open_vel = 0.0;
        self.hovered_idx = None;
        self.release_grace_until = None;
        self.dropped_files.clear();
        self.open_apps.clear();
        DRAG_ACTIVE_FLAG.store(false, Ordering::Relaxed);
        self.stop_anim();
        unsafe { let _ = ShowWindow(self.hwnd, SW_HIDE); }
        self.free_dib();
    }

    fn watch_tick(&mut self) {
        let down = lmb_pressed();
        if down && !self.prev_lmb {
            let mut pt = POINT::default();
            if unsafe { GetCursorPos(&mut pt) }.is_ok() {
                self.drag_start_pt = pt;
                self.drag_armed = point_in_file_surface(pt);
            } else {
                self.drag_armed = false;
            }
        } else if !down {
            self.drag_armed = false;
        }
        self.prev_lmb = down;

        let active_drag = if down {
            if sys_drag_image_visible() {
                true
            } else if self.drag_armed {
                let mut pt = POINT::default();
                if unsafe { GetCursorPos(&mut pt) }.is_ok() {
                    let dx = (pt.x - self.drag_start_pt.x).abs();
                    let dy = (pt.y - self.drag_start_pt.y).abs();
                    dx * dx + dy * dy >= 36 * 36
                } else {
                    false
                }
            } else {
                false
            }
        } else {
            false
        };

        if self.mode == WheelMode::Hidden && active_drag {
            self.show_actions();
        } else if self.mode == WheelMode::Actions {
            if down {
                self.release_grace_until = None;
            } else {
                // Keep wheel alive 240ms after mouse-up so Windows delivers WM_DROPFILES reliably!
                match self.release_grace_until {
                    None => self.release_grace_until = Some(Instant::now() + Duration::from_millis(240)),
                    Some(until) if Instant::now() >= until => self.hide_now(),
                    _ => {}
                }
            }
        }
    }

    fn anim_tick(&mut self) {
        let now = Instant::now();
        let dt = now.duration_since(self.last_tick).as_secs_f32().clamp(0.001, 0.033);
        self.last_tick = now;

        if self.mode == WheelMode::Toast {
            if let Some(until) = self.toast_until {
                if now >= until { self.hide_now(); return; }
            }
        } else if self.mode == WheelMode::Actions {
            let mut pt = POINT::default();
            if unsafe { GetCursorPos(&mut pt) }.is_ok() {
                let scale = self.dpi as f32 / 96.0;
                let lx = (pt.x - self.win_x) as f32 / scale;
                let ly = (pt.y - self.win_y) as f32 / scale;
                self.hovered_idx = self.hit_slice(lx, ly);
            }
        }

        self.prism_phase += dt * 1.45;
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
        // Fallback quadrant detection anywhere inside the wheel circle during file drops
        if self.mode == WheelMode::Actions {
            let dx = x - WHEEL_SIZE * 0.5;
            let dy = y - WHEEL_SIZE * 0.5;
            let dist = dx.hypot(dy);
            if dist >= 18.0 && dist <= 136.0 {
                return Some(if dx.abs() > dy.abs() {
                    if dx > 0.0 { 1 } else { 3 }
                } else if dy < 0.0 {
                    0
                } else {
                    2
                });
            }
        }
        None
    }

    fn handle_drop(&mut self, hdrop: *mut c_void) {
        self.release_grace_until = None;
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
        let idx = self.hit_slice(lx, ly).or(self.hovered_idx).unwrap_or(0);
        match idx {
            0 => {
                if copy_files_to_clipboard(&paths) {
                    self.show_toast(format!("Copied {} item(s)", paths.len()));
                } else {
                    self.hide_now();
                }
            }
            1 => {
                let n = paths.len();
                move_files_with_picker(paths);
                self.show_toast(format!("Moving {} item(s)...", n));
            }
            2 => {
                if let Some(first) = paths.first() { open_file_properties(first); }
                self.hide_now();
            }
            _ => {
                self.dropped_files = paths;
                self.open_apps = enumerate_open_apps().into_iter().take(6).collect();
                if self.open_apps.is_empty() {
                    self.show_toast("No open apps to share to".into());
                } else {
                    self.mode = WheelMode::ShareTargets;
                    self.hovered_idx = None;
                    DRAG_ACTIVE_FLAG.store(false, Ordering::Relaxed);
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

        let (bg, card, hover_card, accent, dim) = match self.theme {
            THEME_OBSIDIAN => (0x060607_u32, 0x111113_u32, 0x222226_u32, 0xFFFFFF_u32, 0xA3A3A3_u32),
            THEME_NITRO => (0x0B0305_u32, 0x1A070B_u32, 0x330C14_u32, 0xFF1E32_u32, 0xD69CA3_u32),
            THEME_MICA => (0x101520_u32, 0x182132_u32, 0x233047_u32, self.mica_accent, 0xA3B2C4_u32),
            _ => (0x090B10_u32, 0x131722_u32, 0x1E293B_u32, 0x38BDF8_u32, 0x94A3B8_u32),
        };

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
            let bgc = color_f(bg, 0.90 * a);
            unsafe {
                brush.SetColor(&bgc);
                target.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: tr, radiusX: 12.0, radiusY: 12.0 }, &brush);
            }
            if self.theme == THEME_PRISM {
                draw_optical_prism_animated(&target, &brush, tr, 12.0, a, 0.5, self.prism_phase);
            } else if self.theme == THEME_NITRO {
                draw_nitro_demon_effects(&target, &brush, tr, 12.0, a, 0.5, self.prism_phase);
            } else {
                let sc = color_f(accent, 0.55 * a);
                unsafe {
                    brush.SetColor(&sc);
                    target.DrawRoundedRectangle(&D2D1_ROUNDED_RECT { rect: tr, radiusX: 12.0, radiusY: 12.0 }, &brush, 1.2, None);
                }
            }
            let msg = self.toast_msg.clone();
            self.draw_text(&target, &dwrite, &brush, &msg, tr, 0xF8FAFC, a);
        } else {
            let wheel_r = 128.0 * (0.86 + 0.14 * a);
            let bgc = color_f(bg, 0.72 * a);
            let rimc = color_f(accent, 0.58 * a);
            unsafe {
                brush.SetColor(&bgc);
                target.FillEllipse(&D2D1_ELLIPSE { point: Vector2 { X: cx, Y: cy }, radiusX: wheel_r, radiusY: wheel_r }, &brush);
                brush.SetColor(&rimc);
                target.DrawEllipse(&D2D1_ELLIPSE { point: Vector2 { X: cx, Y: cy }, radiusX: wheel_r, radiusY: wheel_r }, &brush, 1.8, None);
            }
            let hub_r = D2D_RECT_F { left: cx - 36.0, top: cy - 16.0, right: cx + 36.0, bottom: cy + 16.0 };
            let hub_lbl = if self.mode == WheelMode::Actions { "DROP" } else { "SHARE" };
            self.draw_text(&target, &dwrite, &brush, hub_lbl, hub_r, dim, a);

            if self.mode == WheelMode::Actions {
                let items: [(usize, &str, f32, f32); 4] = [
                    (0, "Copy", cx, cy - 80.0),
                    (1, "Move To", cx + 80.0, cy),
                    (2, "Properties", cx, cy + 80.0),
                    (3, "Share", cx - 80.0, cy),
                ];
                for (idx, label, ix, iy) in items {
                    let hov = self.hovered_idx == Some(idx);
                    let r = D2D_RECT_F { left: ix - 44.0, top: iy - 21.0, right: ix + 44.0, bottom: iy + 21.0 };
                    self.slice_rects.push((idx, r));
                    let fill = color_f(if hov { hover_card } else { card }, (if hov { 0.96 } else { 0.84 }) * a);
                    unsafe {
                        brush.SetColor(&fill);
                        target.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: r, radiusX: 10.0, radiusY: 10.0 }, &brush);
                    }
                    if hov && self.theme == THEME_PRISM {
                        draw_optical_prism_animated(&target, &brush, r, 10.0, a, 0.5, self.prism_phase);
                    } else if hov && self.theme == THEME_NITRO {
                        draw_nitro_demon_effects(&target, &brush, r, 10.0, a, 0.5, self.prism_phase);
                    } else {
                        let sc = color_f(accent, (if hov { 0.85 } else { 0.28 }) * a);
                        unsafe {
                            brush.SetColor(&sc);
                            target.DrawRoundedRectangle(&D2D1_ROUNDED_RECT { rect: r, radiusX: 10.0, radiusY: 10.0 }, &brush, if hov { 1.5 } else { 1.0 }, None);
                        }
                    }
                    self.draw_text(&target, &dwrite, &brush, label, r, 0xF8FAFC, a);
                }
            } else if self.mode == WheelMode::ShareTargets {
                let n = self.open_apps.len().max(1);
                let step = std::f32::consts::TAU / n as f32;
                let ring_r = 82.0;
                for i in 0..self.open_apps.len() {
                    let angle = -std::f32::consts::FRAC_PI_2 + i as f32 * step;
                    let ix = cx + angle.cos() * ring_r;
                    let iy = cy + angle.sin() * ring_r;
                    let hov = self.hovered_idx == Some(i);
                    let r = D2D_RECT_F { left: ix - 35.0, top: iy - 26.0, right: ix + 35.0, bottom: iy + 26.0 };
                    self.slice_rects.push((i, r));
                    let fill = color_f(if hov { hover_card } else { card }, (if hov { 0.96 } else { 0.86 }) * a);
                    unsafe {
                        brush.SetColor(&fill);
                        target.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: r, radiusX: 10.0, radiusY: 10.0 }, &brush);
                    }
                    if hov && self.theme == THEME_PRISM {
                        draw_optical_prism_animated(&target, &brush, r, 10.0, a, 0.5, self.prism_phase);
                    } else if hov && self.theme == THEME_NITRO {
                        draw_nitro_demon_effects(&target, &brush, r, 10.0, a, 0.5, self.prism_phase);
                    }
                    let exe = self.open_apps[i].exe_path.clone();
                    let name = self.open_apps[i].clean_name.clone();
                    let ir = D2D_RECT_F { left: ix - 14.0, top: iy - 21.0, right: ix + 14.0, bottom: iy + 7.0 };
                    if let Some(bmp) = self.icons.get_themed(&target, gen, &exe, 48, self.theme) {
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
        WM_DROPFILES => { state.handle_drop(wparam.0 as *mut c_void); LRESULT(0) }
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
                0, 38, 288, 288, None, None, Some(hinst), None,
            )
        }) else { return; };
        let raw_ptr: *mut WheelInner = &mut *self.inner;
        unsafe {
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, raw_ptr as isize);
            let _ = ChangeWindowMessageFilterEx(hwnd, WM_DROPFILES, MSGFLT_ALLOW, std::ptr::null_mut());
            let _ = ChangeWindowMessageFilterEx(hwnd, WM_COPYDATA, MSGFLT_ALLOW, std::ptr::null_mut());
            let _ = ChangeWindowMessageFilterEx(hwnd, WM_COPYGLOBALDATA, MSGFLT_ALLOW, std::ptr::null_mut());
            DragAcceptFiles(hwnd, 1);
            let _ = SetTimer(Some(hwnd), TIMER_WATCH, 80, None);
        }
        self.inner.hwnd = hwnd;
    }
}

impl Drop for DragWheelOverlay {
    fn drop(&mut self) {
        self.inner.stop_anim();
        DRAG_ACTIVE_FLAG.store(false, Ordering::Relaxed);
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