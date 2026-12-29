$repo = "C:\dev\wallpaper-engine-1"
$dist = "C:\Apps\WallpaperEngine1"
Set-Location $repo
$u = [System.Text.UTF8Encoding]::new($false)

function WriteUtf8($relPath, $content) {
    [System.IO.File]::WriteAllText((Join-Path $repo $relPath), $content, $u)
}

Write-Host "[1/4] Upgrading app_icons.rs (live uninstall detection + .lnk target logo resolver)..." -ForegroundColor Cyan
$appIconsRs = @'
//! High-DPI full-color app logo extractor & live target validator.
//! Resolves .lnk targets (MS-SHLLINK) so uninstalled apps auto-vanish everywhere
//! and versioned launchers (like Roblox) always load crisp .exe logos.

use crate::strings::to_wide;
use std::collections::HashMap;
use std::path::Path;
use windows::core::PCWSTR;
use windows::Win32::Foundation::SIZE;
use windows::Win32::Graphics::Direct2D::Common::{
    D2D1_ALPHA_MODE_PREMULTIPLIED, D2D1_PIXEL_FORMAT, D2D_SIZE_U,
};
use windows::Win32::Graphics::Direct2D::{
    ID2D1Bitmap, ID2D1DCRenderTarget, D2D1_BITMAP_PROPERTIES,
};
use windows::Win32::Graphics::Dxgi::Common::DXGI_FORMAT_B8G8R8A8_UNORM;
use windows::Win32::Graphics::Gdi::{
    BI_RGB, BITMAP, BITMAPINFO, BITMAPINFOHEADER, CreateCompatibleDC, DIB_RGB_COLORS, DeleteDC,
    DeleteObject, GetDIBits, GetObjectW, HBITMAP, HGDIOBJ,
};
use windows::Win32::System::Com::IBindCtx;
use windows::Win32::UI::Shell::{
    IShellItemImageFactory, SHCreateItemFromParsingName, SIIGBF_BIGGERSIZEOK, SIIGBF_ICONONLY,
    SIIGBF_RESIZETOFIT,
};

#[derive(Clone)]
pub struct RawIcon {
    pub w: u32,
    pub h: u32,
    pub bgra: Vec<u8>,
}

fn read_u16(b: &[u8], off: usize) -> Option<u16> {
    let s = b.get(off..off + 2)?;
    Some(u16::from_le_bytes([s[0], s[1]]))
}

fn read_u32(b: &[u8], off: usize) -> Option<u32> {
    let s = b.get(off..off + 4)?;
    Some(u32::from_le_bytes([s[0], s[1], s[2], s[3]]))
}

/// Parses the MS-SHLLINK LocalBasePath from a Windows .lnk file without COM overhead.
pub fn resolve_lnk_target(lnk_path: &Path) -> Option<String> {
    let data = std::fs::read(lnk_path).ok()?;
    if data.len() < 76 || read_u32(&data, 0)? != 0x4C {
        return None;
    }
    let flags = read_u32(&data, 0x14)?;
    let mut off = 76usize;
    if (flags & 0x01) != 0 {
        let id_len = read_u16(&data, off)? as usize;
        off = off.checked_add(2 + id_len)?;
    }
    if (flags & 0x02) != 0 {
        let info_size = read_u32(&data, off)? as usize;
        let info_hdr = read_u32(&data, off + 4)? as usize;
        let info_flags = read_u32(&data, off + 8)?;
        if (info_flags & 0x01) != 0 && info_size >= 28 && off + info_size <= data.len() {
            if info_hdr >= 36 {
                let u_off = read_u32(&data, off + 28)? as usize;
                if u_off > 0 && u_off < info_size {
                    let slice = &data[off + u_off..off + info_size];
                    let mut u16s = Vec::new();
                    for chunk in slice.chunks_exact(2) {
                        let ch = u16::from_le_bytes([chunk[0], chunk[1]]);
                        if ch == 0 {
                            break;
                        }
                        u16s.push(ch);
                    }
                    if !u16s.is_empty() {
                        return Some(String::from_utf16_lossy(&u16s));
                    }
                }
            }
            let a_off = read_u32(&data, off + 16)? as usize;
            if a_off > 0 && a_off < info_size {
                let slice = &data[off + a_off..off + info_size];
                let end = slice.iter().position(|&c| c == 0).unwrap_or(slice.len());
                if end > 0 {
                    return Some(String::from_utf8_lossy(&slice[..end]).into_owned());
                }
            }
        }
    }
    None
}

/// Returns false if a shortcut, executable, or Store/UWP app was deleted or uninstalled.
pub fn target_exists(target: &str) -> bool {
    let t = target.trim();
    if t.is_empty() {
        return false;
    }
    let tl = t.to_ascii_lowercase();
    if matches!(
        tl.as_str(),
        "explorer.exe" | "taskmgr.exe" | "notepad.exe" | "calc.exe" | "mspaint.exe"
            | "wt.exe" | "ms-settings:" | "windowsdefender:"
    ) {
        return true;
    }
    if tl.starts_with("shell:") {
        let wide = to_wide(t);
        return unsafe {
            SHCreateItemFromParsingName::<_, _, IShellItemImageFactory>(
                PCWSTR(wide.as_ptr()),
                None::<&IBindCtx>,
            )
        }
        .is_ok();
    }
    let p = Path::new(t);
    if !p.exists() {
        return false;
    }
    if tl.ends_with(".lnk") {
        if let Some(resolved) = resolve_lnk_target(p) {
            if resolved.contains(":\\") && !Path::new(&resolved).exists() {
                return false;
            }
        }
    }
    true
}

fn resolve_parse_path(target: &str) -> String {
    let t = target.trim();
    match t.to_ascii_lowercase().as_str() {
        "explorer.exe" => r"C:\Windows\explorer.exe".into(),
        "taskmgr.exe" => r"C:\Windows\System32\Taskmgr.exe".into(),
        "notepad.exe" => r"C:\Windows\System32\notepad.exe".into(),
        "calc.exe" => r"C:\Windows\System32\calc.exe".into(),
        "mspaint.exe" => r"C:\Windows\System32\mspaint.exe".into(),
        "ms-settings:" => r"shell:AppsFolder\windows.immersivecontrolpanel_cw5n1h2txyewy!microsoft.windows.immersivecontrolpanel".into(),
        "windowsdefender:" => r"shell:AppsFolder\Microsoft.SecHealthUI_8wekyb3d8bbwe!SecHealthUI".into(),
        "wt.exe" => {
            if let Ok(local) = std::env::var("LOCALAPPDATA") {
                let p = format!(r"{local}\Microsoft\WindowsApps\wt.exe");
                if Path::new(&p).exists() {
                    return p;
                }
            }
            r"C:\Windows\System32\cmd.exe".into()
        }
        _ => t.to_string(),
    }
}

fn hbitmap_to_raw(hbmp: HBITMAP) -> Option<RawIcon> {
    let mut bm = BITMAP::default();
    let got = unsafe {
        GetObjectW(
            HGDIOBJ(hbmp.0),
            std::mem::size_of::<BITMAP>() as i32,
            Some((&mut bm as *mut BITMAP).cast()),
        )
    };
    if got == 0 || bm.bmWidth <= 0 || bm.bmHeight == 0 {
        return None;
    }
    let w = bm.bmWidth as u32;
    let h = bm.bmHeight.unsigned_abs();
    if w > 512 || h > 512 {
        return None;
    }
    let dc = unsafe { CreateCompatibleDC(None) };
    if dc.0.is_null() {
        return None;
    }
    let mut bmi = BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: w as i32,
            biHeight: -(h as i32),
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB.0,
            ..Default::default()
        },
        ..Default::default()
    };
    let mut buf = vec![0u8; (w * h * 4) as usize];
    let lines = unsafe {
        GetDIBits(dc, hbmp, 0, h, Some(buf.as_mut_ptr().cast()), &mut bmi, DIB_RGB_COLORS)
    };
    unsafe {
        let _ = DeleteDC(dc);
    }
    if lines == 0 {
        return None;
    }

    let has_alpha = buf.chunks_exact(4).any(|px| px[3] != 0);
    if !has_alpha {
        for px in buf.chunks_exact_mut(4) {
            if (px[0] | px[1] | px[2]) != 0 {
                px[3] = 255;
            }
        }
    } else {
        let needs_premul = buf
            .chunks_exact(4)
            .any(|px| px[0] > px[3] || px[1] > px[3] || px[2] > px[3]);
        if needs_premul {
            for px in buf.chunks_exact_mut(4) {
                let a = px[3] as u16;
                px[0] = ((px[0] as u16 * a + 127) / 255) as u8;
                px[1] = ((px[1] as u16 * a + 127) / 255) as u8;
                px[2] = ((px[2] as u16 * a + 127) / 255) as u8;
            }
        }
    }
    Some(RawIcon { w, h, bgra: buf })
}

fn fetch_shell_bitmap(parse_str: &str, size_px: i32) -> Option<RawIcon> {
    let wide = to_wide(parse_str);
    let factory: IShellItemImageFactory = unsafe {
        SHCreateItemFromParsingName(PCWSTR(wide.as_ptr()), None::<&IBindCtx>)
    }
    .ok()?;
    let sz = SIZE {
        cx: size_px,
        cy: size_px,
    };
    let hbmp = unsafe {
        factory
            .GetImage(sz, SIIGBF_ICONONLY | SIIGBF_BIGGERSIZEOK)
            .or_else(|_| factory.GetImage(sz, SIIGBF_RESIZETOFIT | SIIGBF_BIGGERSIZEOK))
            .or_else(|_| factory.GetImage(sz, SIIGBF_RESIZETOFIT))
    }
    .ok()?;
    let raw = hbitmap_to_raw(hbmp);
    unsafe {
        let _ = DeleteObject(HGDIOBJ(hbmp.0));
    }
    raw
}

pub fn extract_app_logo(target: &str, size_px: i32) -> Option<RawIcon> {
    let resolved = resolve_parse_path(target);
    if resolved.is_empty() {
        return None;
    }
    if resolved.to_ascii_lowercase().ends_with(".lnk") {
        if let Some(exe) = resolve_lnk_target(Path::new(&resolved)) {
            if Path::new(&exe).exists() {
                if let Some(raw) = fetch_shell_bitmap(&exe, size_px) {
                    return Some(raw);
                }
            }
        }
    }
    fetch_shell_bitmap(&resolved, size_px)
}

#[derive(Default)]
pub struct IconAtlas {
    raw: HashMap<String, Option<RawIcon>>,
    bitmaps: HashMap<String, ID2D1Bitmap>,
    target_gen: u64,
}

impl IconAtlas {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn release_bitmaps(&mut self) {
        self.bitmaps.clear();
        self.target_gen = 0;
    }

    pub fn get(
        &mut self,
        target: &ID2D1DCRenderTarget,
        gen: u64,
        app_target: &str,
        size_px: i32,
    ) -> Option<ID2D1Bitmap> {
        if self.target_gen != gen {
            self.bitmaps.clear();
            self.target_gen = gen;
        }
        if let Some(bmp) = self.bitmaps.get(app_target) {
            return Some(bmp.clone());
        }
        if self.raw.len() > 110 {
            self.raw.clear();
            self.bitmaps.clear();
        }
        if !self.raw.contains_key(app_target) {
            let loaded = extract_app_logo(app_target, size_px);
            self.raw.insert(app_target.to_string(), loaded);
        }
        let raw = self.raw.get(app_target)?.as_ref()?;
        let props = D2D1_BITMAP_PROPERTIES {
            pixelFormat: D2D1_PIXEL_FORMAT {
                format: DXGI_FORMAT_B8G8R8A8_UNORM,
                alphaMode: D2D1_ALPHA_MODE_PREMULTIPLIED,
            },
            dpiX: 96.0,
            dpiY: 96.0,
        };
        let bmp = unsafe {
            target.CreateBitmap(
                D2D_SIZE_U { width: raw.w, height: raw.h },
                Some(raw.bgra.as_ptr().cast()),
                raw.w * 4,
                &props,
            )
        }
        .ok()?;
        self.bitmaps.insert(app_target.to_string(), bmp.clone());
        Some(bmp)
    }
}
'@
WriteUtf8 "crates\litewall-win\src\app_icons.rs" $appIconsRs

Write-Host "[2/4] Upgrading search_hub.rs (live cleanup, whole-word filter, PushLayer fades, slashed zeros, rock-solid focus)..." -ForegroundColor Cyan
$searchHubRs = @'
//! Native Direct2D + DirectWrite Glass Pill Search Hub.
//! - Live auto-cleanup on open: uninstalled apps vanish from Pinned, Most Used, and Categories.
//! - Whole-word curated filter (zero Windows bloat or substring false positives).
//! - Single-hue surface ramps, eased gradients, PushLayer group opacity fades,
//!   slashed-zero Cascadia Mono code/math readouts, unified 12px radius, focus rings.
//! - 0% CPU and 0 KB DIB when closed.

use crate::app_icons::{target_exists, IconAtlas};
use crate::d2d_shared;
use crate::desktop_icons;
use crate::shell_icons::shell_open;
use crate::strings::to_wide;
use std::collections::{HashMap, HashSet};
use std::ffi::c_void;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};
use windows::core::PCWSTR;
use windows::Win32::Foundation::{COLORREF, HINSTANCE, HWND, LPARAM, LRESULT, POINT, RECT, SIZE, WPARAM};
use windows::Win32::Graphics::Direct2D::Common::{D2D1_COLOR_F, D2D1_GRADIENT_STOP, D2D_RECT_F};
use windows::Win32::Graphics::Direct2D::{
    ID2D1DCRenderTarget, ID2D1SolidColorBrush, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE,
    D2D1_BITMAP_INTERPOLATION_MODE_LINEAR, D2D1_DRAW_TEXT_OPTIONS_CLIP, D2D1_ELLIPSE,
    D2D1_EXTEND_MODE_CLAMP, D2D1_GAMMA_2_2, D2D1_LAYER_OPTIONS_NONE, D2D1_LAYER_PARAMETERS,
    D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES, D2D1_ROUNDED_RECT, D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE,
};
use windows::Win32::Graphics::DirectWrite::{
    IDWriteFactory, IDWriteTextFormat, DWRITE_FONT_FEATURE, DWRITE_FONT_FEATURE_TAG_SLASHED_ZERO,
    DWRITE_FONT_STRETCH_NORMAL, DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_WEIGHT_NORMAL,
    DWRITE_FONT_WEIGHT_SEMI_BOLD, DWRITE_MEASURING_MODE_NATURAL, DWRITE_PARAGRAPH_ALIGNMENT_CENTER,
    DWRITE_TEXT_ALIGNMENT_CENTER, DWRITE_TEXT_ALIGNMENT_LEADING, DWRITE_TEXT_ALIGNMENT_TRAILING,
    DWRITE_TEXT_RANGE, DWRITE_TRIMMING, DWRITE_TRIMMING_GRANULARITY_CHARACTER,
    DWRITE_WORD_WRAPPING_NO_WRAP,
};
use windows::Win32::Graphics::Gdi::{
    BI_RGB, BITMAPINFO, BITMAPINFOHEADER, BLENDFUNCTION, CreateCompatibleDC, CreateDIBSection,
    DIB_RGB_COLORS, DeleteDC, DeleteObject, GetMonitorInfoW, HBITMAP, HDC, HGDIOBJ, MONITORINFO,
    MONITOR_DEFAULTTONEAREST, MonitorFromPoint, SelectObject,
};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Registry::{RegGetValueW, HKEY_CURRENT_USER, RRF_RT_REG_DWORD};
use windows::Win32::System::Threading::{AttachThreadInput, GetCurrentThreadId};
use windows::Win32::UI::HiDpi::GetDpiForWindow;
use windows::Win32::UI::Input::KeyboardAndMouse::{
    SetFocus, TME_LEAVE, TRACKMOUSEEVENT, TrackMouseEvent,
};
use windows::Win32::UI::WindowsAndMessaging::{
    BringWindowToTop, CreateWindowExW, DefWindowProcW, DestroyWindow, FindWindowW, GetCursorPos,
    GetForegroundWindow, GetWindowLongPtrW, GetWindowThreadProcessId, GWLP_USERDATA, IDC_ARROW,
    KillTimer, LoadCursorW, PostMessageW, RegisterClassExW, SetForegroundWindow, SetTimer,
    SetWindowLongPtrW, ShowWindow, SW_HIDE, SW_SHOW, ULW_ALPHA, UpdateLayeredWindow, WM_ACTIVATE,
    WM_CHAR, WM_ERASEBKGND, WM_KEYDOWN, WM_LBUTTONDOWN, WM_LBUTTONUP, WM_MOUSEMOVE, WM_TIMER,
    WNDCLASSEXW, WS_EX_LAYERED, WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_POPUP,
};
use windows_numerics::{Matrix3x2, Vector2};

const WM_MOUSELEAVE_CODE: u32 = 0x02A3;
const TIMER_SPRING: usize = 71;
const HUB_W: f32 = 720.0;
const BASE_H: f32 = 296.0;
const PAD: f32 = 16.0;
const R_OUTER: f32 = 12.0;
const R_INNER: f32 = 8.0;

pub const THEME_OBSIDIAN: u8 = 0;
pub const THEME_NITRO: u8 = 1;
pub const THEME_MICA: u8 = 2;

pub(crate) fn data_dir() -> Option<PathBuf> {
    std::env::var("LOCALAPPDATA")
        .ok()
        .map(|base| PathBuf::from(base).join("WallpaperEngine1"))
}

pub fn load_theme() -> u8 {
    let Some(dir) = data_dir() else { return THEME_OBSIDIAN };
    let Ok(text) = std::fs::read_to_string(dir.join("theme.json")) else { return THEME_OBSIDIAN };
    let lower = text.to_ascii_lowercase();
    if lower.contains("nitro") {
        THEME_NITRO
    } else if lower.contains("mica") {
        THEME_MICA
    } else {
        THEME_OBSIDIAN
    }
}

pub fn save_theme(theme: u8) {
    let Some(dir) = data_dir() else { return };
    let _ = std::fs::create_dir_all(&dir);
    let name = match theme {
        THEME_NITRO => "nitro",
        THEME_MICA => "mica",
        _ => "obsidian",
    };
    let _ = std::fs::write(dir.join("theme.json"), format!("{{\"theme\":\"{name}\"}}"));
    let dock_cls = to_wide("WallpaperEngine1MacDock");
    unsafe {
        if let Ok(dh) = FindWindowW(PCWSTR(dock_cls.as_ptr()), PCWSTR::null()) {
            if !dh.0.is_null() {
                let _ = PostMessageW(Some(dh), 0x8001, WPARAM(0), LPARAM(0));
            }
        }
    }
}

pub fn theme_name(theme: u8) -> &'static str {
    match theme {
        THEME_NITRO => "Nitro",
        THEME_MICA => "Mica",
        _ => "Obsidian",
    }
}

pub fn windows_accent_rgb() -> u32 {
    let subkey = to_wide(r"Software\Microsoft\Windows\DWM");
    let name = to_wide("AccentColor");
    let mut val: u32 = 0;
    let mut cb: u32 = std::mem::size_of::<u32>() as u32;
    let status = unsafe {
        RegGetValueW(
            HKEY_CURRENT_USER,
            PCWSTR(subkey.as_ptr()),
            PCWSTR(name.as_ptr()),
            RRF_RT_REG_DWORD,
            None,
            Some((&mut val as *mut u32).cast()),
            Some(&mut cb),
        )
    };
    if status.0 == 0 && val != 0 {
        let r = val & 0xFF;
        let g = (val >> 8) & 0xFF;
        let b = (val >> 16) & 0xFF;
        (r << 16) | (g << 8) | b
    } else {
        0x38BDF8
    }
}

#[derive(Clone, Copy)]
struct Palette {
    shell_top: u32,
    shell_bot: u32,
    card_bg: u32,
    card_hover: u32,
    accent: u32,
    rim: u32,
    text: u32,
    text_dim: u32,
    pill_active_bg: u32,
    pill_active_fg: u32,
}

fn palette_for(theme: u8, mica_accent: u32) -> Palette {
    // Strictly same-hue surface ramps, one accent color, zero purple gradients.
    match theme {
        THEME_NITRO => Palette {
            shell_top: 0x130E0F,
            shell_bot: 0x0B0809,
            card_bg: 0x1A1315,
            card_hover: 0x261C1F,
            accent: 0xE53935,
            rim: 0xF05450,
            text: 0xF7F3F3,
            text_dim: 0x9C8C8F,
            pill_active_bg: 0xE53935,
            pill_active_fg: 0xFFFFFF,
        },
        THEME_MICA => {
            let r = ((mica_accent >> 16) & 0xFF) as f32;
            let g = ((mica_accent >> 8) & 0xFF) as f32;
            let b = (mica_accent & 0xFF) as f32;
            let mix = |base: f32, c: f32, k: f32| -> u32 {
                (base * (1.0 - k) + c * k).clamp(0.0, 255.0) as u32
            };
            let rgb = |base: f32, k: f32| {
                (mix(base, r, k) << 16) | (mix(base + 2.0, g, k) << 8) | mix(base + 5.0, b, k)
            };
            Palette {
                shell_top: rgb(18.0, 0.14),
                shell_bot: rgb(11.0, 0.10),
                card_bg: rgb(26.0, 0.16),
                card_hover: rgb(38.0, 0.22),
                accent: mica_accent,
                rim: mica_accent,
                text: 0xF4F7FA,
                text_dim: 0x9AA6B5,
                pill_active_bg: mica_accent,
                pill_active_fg: 0x0A0D10,
            }
        }
        _ => Palette {
            shell_top: 0x121316,
            shell_bot: 0x090A0C,
            card_bg: 0x181A1E,
            card_hover: 0x24272D,
            accent: 0xF4F5F7,
            rim: 0xD8DCE3,
            text: 0xF5F6F8,
            text_dim: 0x8C929D,
            pill_active_bg: 0xF5F6F8,
            pill_active_fg: 0x0A0B0D,
        },
    }
}

#[derive(Clone, Copy, Default)]
struct Spring {
    value: f32,
    vel: f32,
    target: f32,
}

impl Spring {
    fn at(v: f32) -> Self {
        Self { value: v, vel: 0.0, target: v }
    }

    fn step(&mut self, dt: f32, stiffness: f32, damping: f32) -> bool {
        let dt = dt.clamp(0.001, 0.033);
        let force = stiffness * (self.target - self.value) - damping * self.vel;
        self.vel += force * dt;
        self.value += self.vel * dt;
        let settled = (self.target - self.value).abs() < 0.003 && self.vel.abs() < 0.02;
        if settled {
            self.value = self.target;
            self.vel = 0.0;
            false
        } else {
            true
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Category {
    Games = 0,
    Create = 1,
    Social = 2,
    Media = 3,
    System = 4,
}

impl Category {
    const ALL: [Category; 5] = [
        Category::Games,
        Category::Create,
        Category::Social,
        Category::Media,
        Category::System,
    ];

    fn label(self) -> &'static str {
        match self {
            Category::Games => "Games",
            Category::Create => "Create & Dev",
            Category::Social => "Web & Social",
            Category::Media => "Media",
            Category::System => "System",
        }
    }
}

#[derive(Clone)]
struct AppEntry {
    id: String,
    name: String,
    target: String,
    category: Category,
    badge_color: u32,
    badge_code: &'static str,
}

fn has_word(haystack: &str, word: &str) -> bool {
    haystack
        .split(|c: char| !c.is_ascii_alphanumeric())
        .any(|w| w.eq_ignore_ascii_case(word))
}

fn is_junk_shortcut(name: &str) -> bool {
    let l = name.to_ascii_lowercase();
    let blocked_sub = [
        "updater", "update", "error reporter", "crash", "reporter", "helper", "uninstall",
        "readme", "documentation", "support", "release notes", "app explorer", "recovery",
        "diagnostic", "wizard", "redistributable", "installer", "setup", "manual", "license",
        "website", "webpage", "visit ", "about ", "troubleshoot", "repair", "daemon",
        "developer command", "developer powershell", "x64 native", "x86 native", "cross tools",
        "idle (", "pydoc", "module docs", "check for", "feedback", "get started", "narrator",
        "magnifier", "character map", "steps recorder", "windows fax", "wordpad", "quick assist",
        "remote desktop", "iscsi", "odbc", "component services", "event viewer", "local security",
        "performance monitor", "print management", "resource monitor", "system configuration",
        "system information", "task scheduler", "firewall", "windows tools", "defragment",
        "disk cleanup", "registry editor", "internet explorer", "adobe offers", "connect site",
        "printer connection", "epson", "legacy launcher", "blender 5.2", "steam support",
        "command prompt", "powershell", "live captions", "voice access", "voiceaccess",
        "computer management", "disk management", "device manager", "services", "sync center",
        "speech recognition", "on-screen keyboard", "windows memory", "hyper-v", "wsl",
        "ea app", "accessibility", "control panel", "run",
    ];
    blocked_sub.iter().any(|b| l.contains(b)) || has_word(&l, "help")
}

fn clean_display_name(raw: &str) -> String {
    let t = raw.trim();
    if t.eq_ignore_ascii_case("Roblox Player") {
        "Roblox".into()
    } else {
        t.to_string()
    }
}

fn classify_app(name: &str) -> Category {
    let l = name.to_ascii_lowercase();
    let game_words = ["steam", "epic", "fortnite", "roblox", "ea", "xbox", "valorant", "riot", "minecraft", "ubisoft", "genshin", "solitaire"];
    let game_phrases = ["need for speed", "google play games", "battle.net"];
    if game_words.iter().any(|w| has_word(&l, w)) || game_phrases.iter().any(|p| l.contains(p)) {
        Category::Games
    } else if ["blender", "code", "capcut", "antigravity", "git", "terminal", "obs", "photoshop", "figma", "unity", "unreal", "cursor", "notepad", "qbittorrent"]
        .iter()
        .any(|w| has_word(&l, w))
        || l.contains("visual studio")
        || l.contains("android studio")
    {
        Category::Create
    } else if ["chrome", "brave", "edge", "firefox", "opera", "discord", "whatsapp", "telegram", "gemini", "dropbox", "slack", "zoom", "teams", "outlook", "chatgpt", "anydesk", "vpn"]
        .iter()
        .any(|w| has_word(&l, w))
    {
        Category::Social
    } else if ["vlc", "youtube", "spotify", "music", "photos", "camera", "audacity", "paint", "clipchamp", "snipping", "movies"]
        .iter()
        .any(|w| has_word(&l, w))
    {
        Category::Media
    } else {
        Category::System
    }
}

fn pinned_defaults() -> Vec<AppEntry> {
    let all = vec![
        AppEntry {
            id: "pin:blender".into(),
            name: "Blender 5.3".into(),
            target: r"shell:AppsFolder\{6D809377-6AF0-444B-8957-A3773F02200E}\Blender Foundation\Blender 5.3\blender-launcher.exe".into(),
            category: Category::Create,
            badge_color: 0xEA7600,
            badge_code: "BL",
        },
        AppEntry {
            id: "pin:steam".into(),
            name: "Steam".into(),
            target: r"shell:AppsFolder\{7C5A40EF-A0FB-4BFC-874A-C0F2E0B9FA8E}\Steam\Steam.exe".into(),
            category: Category::Games,
            badge_color: 0x3B82F6,
            badge_code: "ST",
        },
        AppEntry {
            id: "pin:discord".into(),
            name: "Discord".into(),
            target: r"shell:AppsFolder\com.squirrel.Discord.Discord".into(),
            category: Category::Social,
            badge_color: 0x3B82F6,
            badge_code: "DC",
        },
        AppEntry {
            id: "pin:whatsapp".into(),
            name: "WhatsApp".into(),
            target: r"shell:AppsFolder\5319275A.WhatsAppDesktop_cv1g1gvanyjgm!App".into(),
            category: Category::Social,
            badge_color: 0x22C55E,
            badge_code: "WA",
        },
        AppEntry {
            id: "pin:chrome".into(),
            name: "Chrome".into(),
            target: r"shell:AppsFolder\Chrome".into(),
            category: Category::Social,
            badge_color: 0x38BDF8,
            badge_code: "CH",
        },
        AppEntry {
            id: "pin:gemini".into(),
            name: "Gemini".into(),
            target: r"shell:AppsFolder\com.google.gemini.windows".into(),
            category: Category::Social,
            badge_color: 0x0EA5E9,
            badge_code: "GM",
        },
    ];
    all.into_iter().filter(|a| target_exists(&a.target)).collect()
}

fn scan_shortcuts(dir: &Path, depth: u8, out: &mut Vec<AppEntry>, seen: &mut HashSet<String>) {
    if depth > 4 {
        return;
    }
    let Ok(entries) = std::fs::read_dir(dir) else { return };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            scan_shortcuts(&path, depth + 1, out, seen);
            continue;
        }
        let ext = path.extension().and_then(|s| s.to_str()).unwrap_or("").to_ascii_lowercase();
        if ext != "lnk" {
            continue;
        }
        let target_str = path.to_string_lossy().to_string();
        if !target_exists(&target_str) {
            continue;
        }
        let Some(stem) = path.file_stem().and_then(|s| s.to_str()) else { continue };
        let clean = clean_display_name(stem);
        let lower = clean.to_ascii_lowercase();
        if clean.is_empty() || is_junk_shortcut(&clean) || lower.ends_with("- chrome") || lower == "google chrome" {
            continue;
        }
        if !seen.insert(lower.clone()) {
            continue;
        }
        let category = classify_app(&clean);
        out.push(AppEntry {
            id: format!("app:{lower}"),
            name: clean,
            target: target_str,
            category,
            badge_color: 0x64748B,
            badge_code: "AP",
        });
    }
}

fn load_usage() -> HashMap<String, u32> {
    let mut map = HashMap::new();
    let Some(dir) = data_dir() else { return map };
    let Ok(text) = std::fs::read_to_string(dir.join("search-usage.json")) else { return map };
    for line in text.lines() {
        if let Some((k, v)) = line.split_once('=') {
            let key = k.trim();
            if is_junk_shortcut(key) {
                continue;
            }
            if let Ok(n) = v.trim().parse::<u32>() {
                map.insert(key.to_string(), n);
            }
        }
    }
    map
}

fn save_usage(map: &HashMap<String, u32>) {
    let Some(dir) = data_dir() else { return };
    let _ = std::fs::create_dir_all(&dir);
    let mut out = String::new();
    for (k, v) in map {
        out.push_str(&format!("{k}={v}\n"));
    }
    let _ = std::fs::write(dir.join("search-usage.json"), out);
}

fn eval_quick_math(raw: &str) -> Option<f64> {
    let s: String = raw.chars().filter(|c| !c.is_whitespace()).collect();
    if s.len() < 3 || !s.chars().any(|c| matches!(c, '+' | '-' | '*' | '/')) {
        return None;
    }
    if !s.chars().all(|c| c.is_ascii_digit() || matches!(c, '.' | '+' | '-' | '*' | '/')) {
        return None;
    }
    for op in ['+', '-', '*', '/'] {
        if let Some(pos) = s[1..].find(op).map(|i| i + 1) {
            let a: f64 = s[..pos].parse().ok()?;
            let b: f64 = s[pos + 1..].parse().ok()?;
            let res = match op {
                '+' => a + b,
                '-' => a - b,
                '*' => a * b,
                '/' if b.abs() > 1e-12 => a / b,
                _ => return None,
            };
            if res.is_finite() {
                return Some(res);
            }
        }
    }
    None
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Hit {
    None,
    ThemeBtn,
    IconsBtn,
    Pinned(usize),
    MostUsed(usize),
    Category(usize),
    DrawerItem(usize),
    SearchItem(usize),
}

struct HubInner {
    hwnd: HWND,
    visible: bool,
    closing: bool,
    opened_at: Instant,
    dpi: u32,
    theme: u8,
    mica_accent: u32,
    icons_visible: bool,
    query: String,
    pinned: Vec<AppEntry>,
    apps: Vec<AppEntry>,
    usage: HashMap<String, u32>,
    active_category: Option<usize>,
    hovered: Hit,
    selected_search: usize,
    icons: IconAtlas,
    open_spring: Spring,
    height_spring: Spring,
    drawer_spring: Spring,
    cat_springs: [Spring; 5],
    pin_springs: [Spring; 6],
    item_springs: [Spring; 12],
    last_tick: Instant,
    timer_on: bool,
    mem_dc: HDC,
    hbmp: HBITMAP,
    dib_w: i32,
    dib_h: i32,
    win_x: i32,
    win_y: i32,
    rects: Vec<(Hit, D2D_RECT_F)>,
    current_results: Vec<AppEntry>,
    current_drawer: Vec<AppEntry>,
    current_most_used: Vec<AppEntry>,
}

impl HubInner {
    fn new() -> Self {
        Self {
            hwnd: HWND::default(),
            visible: false,
            closing: false,
            opened_at: Instant::now(),
            dpi: 96,
            theme: THEME_OBSIDIAN,
            mica_accent: 0x38BDF8,
            icons_visible: true,
            query: String::new(),
            pinned: Vec::new(),
            apps: Vec::new(),
            usage: HashMap::new(),
            active_category: None,
            hovered: Hit::None,
            selected_search: 0,
            icons: IconAtlas::new(),
            open_spring: Spring::at(0.0),
            height_spring: Spring::at(BASE_H),
            drawer_spring: Spring::at(0.0),
            cat_springs: [Spring::at(0.0); 5],
            pin_springs: [Spring::at(0.0); 6],
            item_springs: [Spring::at(0.0); 12],
            last_tick: Instant::now(),
            timer_on: false,
            mem_dc: HDC::default(),
            hbmp: HBITMAP::default(),
            dib_w: 0,
            dib_h: 0,
            win_x: 100,
            win_y: 100,
            rects: Vec::with_capacity(48),
            current_results: Vec::new(),
            current_drawer: Vec::new(),
            current_most_used: Vec::new(),
        }
    }

    /// Re-scans live apps & automatically purges any deleted or uninstalled apps from everywhere.
    fn refresh_catalog(&mut self) {
        self.pinned = pinned_defaults();
        self.apps.clear();
        let mut seen = HashSet::new();
        for p in &self.pinned {
            seen.insert(p.name.to_ascii_lowercase());
            if let Some(first) = p.name.split_whitespace().next() {
                seen.insert(first.to_ascii_lowercase());
            }
        }

        let builtins: [(&str, &str, Category); 8] = [
            ("NitroSense", r"shell:AppsFolder\ULICTekInc.NitroSenseforNotebook_nt9dgb7efx6bt!NitroSense", Category::System),
            ("Settings", "ms-settings:", Category::System),
            ("Task Manager", "taskmgr.exe", Category::System),
            ("File Explorer", "explorer.exe", Category::System),
            ("Terminal", "wt.exe", Category::Create),
            ("Calculator", "calc.exe", Category::System),
            ("Notepad", "notepad.exe", Category::Create),
            ("Paint", "mspaint.exe", Category::Media),
        ];
        for (name, target, cat) in builtins {
            if target_exists(target) && seen.insert(name.to_ascii_lowercase()) {
                self.apps.push(AppEntry {
                    id: format!("sys:{}", name.to_ascii_lowercase()),
                    name: name.into(),
                    target: target.into(),
                    category: cat,
                    badge_color: 0x64748B,
                    badge_code: "SY",
                });
            }
        }

        for key in ["ProgramData", "APPDATA"] {
            if let Ok(base) = std::env::var(key) {
                let dir = PathBuf::from(base).join("Microsoft").join("Windows").join("Start Menu").join("Programs");
                scan_shortcuts(&dir, 0, &mut self.apps, &mut seen);
            }
        }
        if let Ok(profile) = std::env::var("USERPROFILE") {
            scan_shortcuts(&PathBuf::from(profile).join("Desktop"), 0, &mut self.apps, &mut seen);
        }
        scan_shortcuts(Path::new(r"C:\Users\Public\Desktop"), 0, &mut self.apps, &mut seen);
        self.apps.sort_by(|a, b| a.name.to_ascii_lowercase().cmp(&b.name.to_ascii_lowercase()));

        // Purge deleted/uninstalled apps from Most Used history automatically
        let valid_ids: HashSet<String> = self.pinned.iter().chain(self.apps.iter()).map(|a| a.id.clone()).collect();
        self.usage = load_usage();
        let before = self.usage.len();
        self.usage.retain(|id, _| valid_ids.contains(id));
        if self.usage.len() != before {
            save_usage(&self.usage);
        }
    }

    fn rebuild_lists(&mut self) {
        let mut all_refs: Vec<AppEntry> = self.pinned.iter().chain(self.apps.iter()).cloned().collect();
        all_refs.sort_by(|a, b| {
            let ca = self.usage.get(&a.id).copied().unwrap_or(0);
            let cb = self.usage.get(&b.id).copied().unwrap_or(0);
            cb.cmp(&ca).then_with(|| a.name.cmp(&b.name))
        });
        self.current_most_used = all_refs
            .iter()
            .filter(|a| self.usage.get(&a.id).copied().unwrap_or(0) > 0)
            .take(4)
            .cloned()
            .collect();

        self.current_results.clear();
        let q = self.query.trim();
        if !q.is_empty() {
            if let Some(val) = eval_quick_math(q) {
                let s = if (val - val.round()).abs() < 1e-6 {
                    format!("= {}", val.round() as i64)
                } else {
                    format!("= {:.4}", val).trim_end_matches('0').trim_end_matches('.').to_string()
                };
                self.current_results.push(AppEntry {
                    id: "math".into(),
                    name: s,
                    target: String::new(),
                    category: Category::System,
                    badge_color: 0x22C55E,
                    badge_code: "=",
                });
            }
            let ql = q.to_ascii_lowercase();
            let mut scored: Vec<(i32, AppEntry)> = Vec::new();
            for app in self.pinned.iter().chain(self.apps.iter()) {
                let nl = app.name.to_ascii_lowercase();
                let mut score = if nl == ql {
                    1000
                } else if nl.starts_with(&ql) {
                    700 - (nl.len() as i32).min(60)
                } else if nl.split_whitespace().any(|w| w.starts_with(&ql)) {
                    500
                } else if nl.contains(&ql) {
                    320
                } else {
                    let mut it = nl.chars();
                    if ql.chars().all(|qc| it.any(|nc| nc == qc)) { 140 } else { 0 }
                };
                if score > 0 {
                    let uses = self.usage.get(&app.id).copied().unwrap_or(0) as i32;
                    score += (uses * 18).min(180);
                    if app.id.starts_with("pin:") {
                        score += 35;
                    }
                    scored.push((score, app.clone()));
                }
            }
            scored.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.name.cmp(&b.1.name)));
            for (_, app) in scored.into_iter().take(7) {
                self.current_results.push(app);
            }
            if self.selected_search >= self.current_results.len() {
                self.selected_search = 0;
            }
        }

        self.current_drawer.clear();
        if let Some(cat_idx) = self.active_category {
            if let Some(&cat) = Category::ALL.get(cat_idx) {
                let mut list: Vec<AppEntry> = self
                    .pinned
                    .iter()
                    .chain(self.apps.iter())
                    .filter(|a| a.category == cat)
                    .cloned()
                    .collect();
                list.sort_by(|a, b| {
                    let ca = self.usage.get(&a.id).copied().unwrap_or(0);
                    let cb = self.usage.get(&b.id).copied().unwrap_or(0);
                    cb.cmp(&ca).then_with(|| a.name.to_ascii_lowercase().cmp(&b.name.to_ascii_lowercase()))
                });
                self.current_drawer = list.into_iter().take(12).collect();
            }
        }
    }

    fn target_height(&self) -> f32 {
        if !self.query.trim().is_empty() {
            let rows = self.current_results.len().max(1) as f32;
            if self.current_results.is_empty() { 184.0 } else { 88.0 + rows * 48.0 + 16.0 }
        } else {
            let most_used_h = if self.current_most_used.is_empty() { 0.0 } else { 48.0 };
            let drawer_h = if self.active_category.is_some() {
                if self.current_drawer.is_empty() {
                    84.0
                } else {
                    let rows = ((self.current_drawer.len() + 2) / 3) as f32;
                    24.0 + rows * 48.0 + 16.0
                }
            } else {
                0.0
            };
            BASE_H + most_used_h + drawer_h
        }
    }

    fn free_dib(&mut self) {
        self.icons.release_bitmaps();
        unsafe {
            if !self.hbmp.0.is_null() {
                let _ = DeleteObject(HGDIOBJ(self.hbmp.0));
                self.hbmp = HBITMAP::default();
            }
            if !self.mem_dc.0.is_null() {
                let _ = DeleteDC(self.mem_dc);
                self.mem_dc = HDC::default();
            }
        }
        self.dib_w = 0;
        self.dib_h = 0;
    }

    fn ensure_dib(&mut self, w: i32, h: i32) -> bool {
        let w = w.max(64);
        let h = h.max(64);
        if self.dib_w == w && self.dib_h == h && !self.mem_dc.0.is_null() && !self.hbmp.0.is_null() {
            return true;
        }
        self.free_dib();
        let dc = unsafe { CreateCompatibleDC(None) };
        if dc.0.is_null() { return false; }
        let bmi = BITMAPINFO {
            bmiHeader: BITMAPINFOHEADER {
                biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                biWidth: w,
                biHeight: -h,
                biPlanes: 1,
                biBitCount: 32,
                biCompression: BI_RGB.0,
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

    fn start_timer(&mut self) {
        if !self.timer_on && !self.hwnd.0.is_null() {
            self.last_tick = Instant::now();
            unsafe { let _ = SetTimer(Some(self.hwnd), TIMER_SPRING, 10, None); }
            self.timer_on = true;
        }
    }

    fn stop_timer(&mut self) {
        if self.timer_on && !self.hwnd.0.is_null() {
            unsafe { let _ = KillTimer(Some(self.hwnd), TIMER_SPRING); }
            self.timer_on = false;
        }
    }

    fn force_foreground(&self) {
        unsafe {
            let fg = GetForegroundWindow();
            let fg_tid = if fg.0.is_null() { 0 } else { GetWindowThreadProcessId(fg, None) };
            let cur_tid = GetCurrentThreadId();
            let attached = fg_tid != 0 && fg_tid != cur_tid && AttachThreadInput(cur_tid, fg_tid, true).as_bool();
            let _ = ShowWindow(self.hwnd, SW_SHOW);
            let _ = BringWindowToTop(self.hwnd);
            let _ = SetForegroundWindow(self.hwnd);
            let _ = SetFocus(Some(self.hwnd));
            if attached {
                let _ = AttachThreadInput(cur_tid, fg_tid, false);
            }
        }
    }

    fn open(&mut self) {
        self.refresh_catalog();
        self.theme = load_theme();
        self.mica_accent = windows_accent_rgb();
        self.icons_visible = desktop_icons::desktop_icons_visible();
        self.query.clear();
        self.active_category = None;
        self.hovered = Hit::None;
        self.selected_search = 0;
        self.closing = false;
        self.visible = true;
        self.opened_at = Instant::now();
        self.rebuild_lists();

        self.dpi = unsafe { GetDpiForWindow(self.hwnd) }.max(96);
        let scale = self.dpi as f32 / 96.0;
        let mut cur = POINT::default();
        let _ = unsafe { GetCursorPos(&mut cur) };
        let hmon = unsafe { MonitorFromPoint(cur, MONITOR_DEFAULTTONEAREST) };
        let mut mi = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
        let _ = unsafe { GetMonitorInfoW(hmon, &mut mi) };
        let mon_w = mi.rcWork.right - mi.rcWork.left;
        let mon_h = mi.rcWork.bottom - mi.rcWork.top;
        let px_w = (HUB_W * scale).round() as i32;
        self.win_x = mi.rcWork.left + (mon_w - px_w) / 2;
        self.win_y = mi.rcWork.top + ((mon_h as f32) * 0.13).round() as i32;

        self.open_spring = Spring::at(0.0);
        self.open_spring.target = 1.0;
        let th = self.target_height();
        self.height_spring = Spring::at(th - 16.0);
        self.height_spring.target = th;
        self.drawer_spring = Spring::at(0.0);
        for s in &mut self.cat_springs { *s = Spring::at(0.0); }
        for s in &mut self.pin_springs { *s = Spring::at(0.0); }
        for s in &mut self.item_springs { *s = Spring::at(0.0); }

        self.render();
        self.force_foreground();
        self.start_timer();
    }

    fn begin_close(&mut self) {
        if !self.visible || self.closing { return; }
        self.closing = true;
        self.open_spring.target = 0.0;
        self.start_timer();
    }

    fn finish_hide(&mut self) {
        self.visible = false;
        self.closing = false;
        self.stop_timer();
        unsafe { let _ = ShowWindow(self.hwnd, SW_HIDE); }
        self.free_dib();
    }

    fn launch_app(&mut self, app: &AppEntry) {
        if app.target.is_empty() { return; }
        if !target_exists(&app.target) {
            self.refresh_catalog();
            self.rebuild_lists();
            self.render();
            return;
        }
        *self.usage.entry(app.id.clone()).or_insert(0) += 1;
        save_usage(&self.usage);
        let t = app.target.trim();
        if t.starts_with("shell:") {
            let _ = shell_open(HWND::default(), "open", r"C:\Windows\explorer.exe", t);
        } else {
            let _ = shell_open(HWND::default(), "open", t, "");
        }
        self.begin_close();
    }

    fn tick_springs(&mut self) {
        let now = Instant::now();
        let dt = now.duration_since(self.last_tick).as_secs_f32();
        self.last_tick = now;

        self.height_spring.target = self.target_height();
        self.drawer_spring.target = if self.query.trim().is_empty() && self.active_category.is_some() { 1.0 } else { 0.0 };
        for i in 0..5 {
            self.cat_springs[i].target = if self.active_category == Some(i) || self.hovered == Hit::Category(i) { 1.0 } else { 0.0 };
        }
        for i in 0..6 {
            self.pin_springs[i].target = if self.hovered == Hit::Pinned(i) { 1.0 } else { 0.0 };
        }
        for i in 0..12 {
            let active = self.hovered == Hit::DrawerItem(i)
                || self.hovered == Hit::SearchItem(i)
                || (!self.query.trim().is_empty() && self.selected_search == i);
            self.item_springs[i].target = if active { 1.0 } else { 0.0 };
        }

        let mut moving = false;
        moving |= self.open_spring.step(dt, 440.0, 31.0);
        moving |= self.height_spring.step(dt, 360.0, 30.0);
        moving |= self.drawer_spring.step(dt, 380.0, 29.0);
        for s in &mut self.cat_springs { moving |= s.step(dt, 480.0, 30.0); }
        for s in &mut self.pin_springs { moving |= s.step(dt, 520.0, 30.0); }
        for s in &mut self.item_springs { moving |= s.step(dt, 500.0, 30.0); }

        if self.closing && self.open_spring.value <= 0.02 {
            self.finish_hide();
            return;
        }
        self.render();
        if !moving {
            self.stop_timer();
        }
    }

    fn draw_app_icon(
        &mut self,
        target: &ID2D1DCRenderTarget,
        dwrite: &IDWriteFactory,
        brush: &ID2D1SolidColorBrush,
        gen: u64,
        app: &AppEntry,
        rect: D2D_RECT_F,
    ) {
        if !app.target.is_empty() {
            if let Some(bmp) = self.icons.get(target, gen, &app.target, 64) {
                unsafe {
                    target.DrawBitmap(&bmp, Some(&rect), 1.0, D2D1_BITMAP_INTERPOLATION_MODE_LINEAR, None);
                }
                return;
            }
        }
        fill_rr(target, brush, rect, R_INNER, app.badge_color, 0.24);
        stroke_rr(target, brush, rect, R_INNER, app.badge_color, 0.72, 1.0);
        draw_text(target, dwrite, brush, app.badge_code, rect, 11.0, true, false, DWRITE_TEXT_ALIGNMENT_CENTER, 0xFFFFFF, 1.0);
    }

    fn render(&mut self) {
        let Some((_, dwrite, target, brush, gen)) = d2d_shared::acquire() else { return };
        let scale = self.dpi as f32 / 96.0;
        let logical_h = self.height_spring.value.clamp(120.0, 580.0);
        let px_w = (HUB_W * scale).round() as i32;
        let px_h = ((logical_h + 24.0) * scale).round() as i32;
        if !self.ensure_dib(px_w, px_h) { return; }

        let bind_rect = RECT { left: 0, top: 0, right: px_w, bottom: px_h };
        if unsafe { target.BindDC(self.mem_dc, &bind_rect) }.is_err() {
            d2d_shared::invalidate_target();
            return;
        }

        let pal = palette_for(self.theme, self.mica_accent);
        let group_alpha = self.open_spring.value.clamp(0.0, 1.0);
        let y_off = (1.0 - group_alpha) * 10.0;
        self.rects.clear();

        unsafe {
            target.BeginDraw();
            target.SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
            target.SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE);
            target.SetTransform(&Matrix3x2 {
                M11: scale, M12: 0.0, M21: 0.0, M22: scale, M31: 0.0, M32: y_off * scale,
            });
            target.Clear(Some(&D2D1_COLOR_F { r: 0.0, g: 0.0, b: 0.0, a: 0.0 }));
        }

        // True group-opacity fade via Direct2D PushLayer (zero double-alpha overlap seams)
        let root_layer = push_group_layer(&target, HUB_W, logical_h + 24.0, group_alpha);

        let shell_r = D2D_RECT_F { left: 8.0, top: 8.0, right: HUB_W - 8.0, bottom: logical_h - 4.0 };
        fill_rr(&target, &brush, offset_r(shell_r, 0.0, 4.0), R_OUTER, 0x000000, 0.42);
        fill_eased_grad(&target, &brush, shell_r, R_OUTER, pal.shell_top, pal.shell_bot, 0.94);
        stroke_rr(&target, &brush, shell_r, R_OUTER, pal.rim, 0.22, 1.0);
        set_brush(&brush, pal.rim, 0.34);
        unsafe {
            target.DrawLine(
                Vector2 { X: shell_r.left + 16.0, Y: shell_r.top + 1.0 },
                Vector2 { X: shell_r.right - 16.0, Y: shell_r.top + 1.0 },
                &brush, 1.0, None,
            );
        }

        // Search input bar (unified R_INNER radius, crisp focus ring)
        let bar_r = D2D_RECT_F { left: PAD + 8.0, top: PAD + 8.0, right: HUB_W - PAD - 8.0, bottom: PAD + 56.0 };
        fill_rr(&target, &brush, bar_r, R_INNER, pal.card_bg, 0.98);
        stroke_rr(&target, &brush, bar_r, R_INNER, pal.accent, 0.55, 1.4);

        let gx = bar_r.left + 20.0;
        let gy = (bar_r.top + bar_r.bottom) * 0.5;
        set_brush(&brush, pal.text_dim, 0.92);
        unsafe {
            target.DrawEllipse(&D2D1_ELLIPSE { point: Vector2 { X: gx - 1.5, Y: gy - 1.5 }, radiusX: 5.8, radiusY: 5.8 }, &brush, 1.6, None);
            target.DrawLine(Vector2 { X: gx + 2.8, Y: gy + 2.8 }, Vector2 { X: gx + 7.2, Y: gy + 7.2 }, &brush, 1.7, None);
        }

        let theme_r = D2D_RECT_F { left: bar_r.right - 88.0, top: bar_r.top + 8.0, right: bar_r.right - 8.0, bottom: bar_r.bottom - 8.0 };
        let icons_r = D2D_RECT_F { left: theme_r.left - 96.0, top: bar_r.top + 8.0, right: theme_r.left - 8.0, bottom: bar_r.bottom - 8.0 };
        self.rects.push((Hit::ThemeBtn, theme_r));
        self.rects.push((Hit::IconsBtn, icons_r));

        let icons_hov = self.hovered == Hit::IconsBtn;
        fill_rr(&target, &brush, icons_r, R_INNER, if !self.icons_visible { pal.pill_active_bg } else if icons_hov { pal.card_hover } else { pal.shell_bot }, 0.92);
        stroke_rr(&target, &brush, icons_r, R_INNER, pal.rim, 0.16, 1.0);
        draw_text(&target, &dwrite, &brush, if self.icons_visible { "Icons: On" } else { "Icons: Off" }, icons_r, 11.0, true, false, DWRITE_TEXT_ALIGNMENT_CENTER, if !self.icons_visible { pal.pill_active_fg } else { pal.text_dim }, 1.0);

        let theme_hov = self.hovered == Hit::ThemeBtn;
        fill_rr(&target, &brush, theme_r, R_INNER, if theme_hov { pal.card_hover } else { pal.shell_bot }, 0.92);
        stroke_rr(&target, &brush, theme_r, R_INNER, pal.accent, if theme_hov { 0.65 } else { 0.25 }, 1.0);
        draw_text(&target, &dwrite, &brush, theme_name(self.theme), theme_r, 11.0, true, false, DWRITE_TEXT_ALIGNMENT_CENTER, pal.text, 1.0);

        let text_r = D2D_RECT_F { left: bar_r.left + 40.0, top: bar_r.top, right: icons_r.left - 12.0, bottom: bar_r.bottom };
        if self.query.is_empty() {
            draw_text(&target, &dwrite, &brush, "Launch apps, calculate, or hover a category...", text_r, 14.0, false, false, DWRITE_TEXT_ALIGNMENT_LEADING, pal.text_dim, 0.92);
        } else {
            let shown = format!("{}|", self.query);
            let is_math_expr = self.query.chars().any(|c| c.is_ascii_digit());
            draw_text(&target, &dwrite, &brush, &shown, text_r, 14.5, false, is_math_expr, DWRITE_TEXT_ALIGNMENT_LEADING, pal.text, 1.0);
        }

        let body_y = bar_r.bottom + 16.0;
        if !self.query.trim().is_empty() {
            let results = self.current_results.clone();
            if results.is_empty() {
                // Custom designed Empty State
                let er = D2D_RECT_F { left: PAD + 8.0, top: body_y, right: HUB_W - PAD - 8.0, bottom: body_y + 84.0 };
                fill_rr(&target, &brush, er, R_INNER, pal.card_bg, 0.55);
                stroke_rr(&target, &brush, er, R_INNER, pal.rim, 0.12, 1.0);
                draw_text(&target, &dwrite, &brush, "No installed app matches that query", D2D_RECT_F { left: er.left, top: er.top + 18.0, right: er.right, bottom: er.top + 42.0 }, 13.5, true, false, DWRITE_TEXT_ALIGNMENT_CENTER, pal.text, 1.0);
                draw_text(&target, &dwrite, &brush, "Press Backspace to refine or Esc to close", D2D_RECT_F { left: er.left, top: er.top + 44.0, right: er.right, bottom: er.top + 66.0 }, 11.5, false, false, DWRITE_TEXT_ALIGNMENT_CENTER, pal.text_dim, 1.0);
            } else {
                for (idx, app) in results.iter().enumerate() {
                    let row_y = body_y + idx as f32 * 48.0;
                    let row_r = D2D_RECT_F { left: PAD + 8.0, top: row_y, right: HUB_W - PAD - 8.0, bottom: row_y + 42.0 };
                    self.rects.push((Hit::SearchItem(idx), row_r));
                    let t = self.item_springs.get(idx).map(|s| s.value).unwrap_or(0.0);
                    let focused = idx == self.selected_search;
                    fill_rr(&target, &brush, row_r, R_INNER, if t > 0.1 || focused { pal.card_hover } else { pal.card_bg }, 0.45 + 0.50 * t);
                    if focused || t > 0.08 {
                        stroke_rr(&target, &brush, row_r, R_INNER, pal.accent, if focused { 0.80 } else { 0.42 * t }, if focused { 1.4 } else { 1.0 });
                    }
                    let icon_r = D2D_RECT_F { left: row_r.left + 8.0, top: row_r.top + 7.0, right: row_r.left + 36.0, bottom: row_r.bottom - 7.0 };
                    self.draw_app_icon(&target, &dwrite, &brush, gen, app, icon_r);
                    draw_text(&target, &dwrite, &brush, &app.name, D2D_RECT_F { left: icon_r.right + 12.0, top: row_r.top, right: row_r.right - 120.0, bottom: row_r.bottom }, 13.5, focused || t > 0.3, app.id == "math", DWRITE_TEXT_ALIGNMENT_LEADING, pal.text, 1.0);
                    draw_text(&target, &dwrite, &brush, if app.id == "math" { "Result" } else { app.category.label() }, D2D_RECT_F { left: row_r.right - 116.0, top: row_r.top, right: row_r.right - 12.0, bottom: row_r.bottom }, 11.0, false, false, DWRITE_TEXT_ALIGNMENT_TRAILING, pal.text_dim, 1.0);
                }
            }
        } else {
            draw_text(&target, &dwrite, &brush, "PINNED", D2D_RECT_F { left: PAD + 8.0, top: body_y, right: 200.0, bottom: body_y + 14.0 }, 10.0, true, false, DWRITE_TEXT_ALIGNMENT_LEADING, pal.text_dim, 0.9);
            draw_text(&target, &dwrite, &brush, "Ctrl+Shift+Space", D2D_RECT_F { left: HUB_W - 180.0, top: body_y, right: HUB_W - PAD - 8.0, bottom: body_y + 14.0 }, 10.0, false, true, DWRITE_TEXT_ALIGNMENT_TRAILING, pal.text_dim, 0.72);

            let pin_y = body_y + 20.0;
            let inner_w = HUB_W - 2.0 * (PAD + 8.0);
            let gap = 8.0;
            let count = self.pinned.len().clamp(1, 6);
            let tile_w = (inner_w - gap * (count as f32 - 1.0)) / count as f32;
            let tile_h = 84.0;
            let pinned_copy = self.pinned.clone();

            for (i, app) in pinned_copy.iter().take(6).enumerate() {
                let t = self.pin_springs[i].value;
                let lift = t * 3.5;
                let tx = PAD + 8.0 + i as f32 * (tile_w + gap);
                let tr = D2D_RECT_F { left: tx, top: pin_y - lift, right: tx + tile_w, bottom: pin_y + tile_h - lift };
                self.rects.push((Hit::Pinned(i), D2D_RECT_F { left: tx, top: pin_y, right: tx + tile_w, bottom: pin_y + tile_h }));
                fill_rr(&target, &brush, tr, R_INNER, if t > 0.15 { pal.card_hover } else { pal.card_bg }, 0.86 + 0.12 * t);
                stroke_rr(&target, &brush, tr, R_INNER, if t > 0.15 { pal.accent } else { pal.rim }, 0.10 + 0.42 * t, if t > 0.2 { 1.25 } else { 1.0 });
                let cx = (tr.left + tr.right) * 0.5;
                let half = 17.0 + t * 2.5;
                let icon_r = D2D_RECT_F { left: cx - half, top: tr.top + 30.0 - half, right: cx + half, bottom: tr.top + 30.0 + half };
                self.draw_app_icon(&target, &dwrite, &brush, gen, app, icon_r);
                draw_text(&target, &dwrite, &brush, &app.name, D2D_RECT_F { left: tr.left + 4.0, top: tr.top + 56.0, right: tr.right - 4.0, bottom: tr.bottom - 6.0 }, 11.2, t > 0.3, false, DWRITE_TEXT_ALIGNMENT_CENTER, pal.text, 1.0);
            }

            let mut next_y = pin_y + tile_h + 16.0;
            if !self.current_most_used.is_empty() {
                let most_copy = self.current_most_used.clone();
                draw_text(&target, &dwrite, &brush, "MOST USED", D2D_RECT_F { left: PAD + 8.0, top: next_y + 6.0, right: PAD + 88.0, bottom: next_y + 28.0 }, 9.8, true, false, DWRITE_TEXT_ALIGNMENT_LEADING, pal.text_dim, 0.9);
                let mut mx = PAD + 92.0;
                for (i, app) in most_copy.iter().enumerate() {
                    let mw = 140.0;
                    let mr = D2D_RECT_F { left: mx, top: next_y + 2.0, right: (mx + mw).min(HUB_W - PAD - 8.0), bottom: next_y + 34.0 };
                    self.rects.push((Hit::MostUsed(i), mr));
                    let hov = self.hovered == Hit::MostUsed(i);
                    fill_rr(&target, &brush, mr, R_INNER, if hov { pal.card_hover } else { pal.card_bg }, 0.88);
                    stroke_rr(&target, &brush, mr, R_INNER, if hov { pal.accent } else { pal.rim }, if hov { 0.45 } else { 0.12 }, 1.0);
                    let mini_r = D2D_RECT_F { left: mr.left + 6.0, top: mr.top + 6.0, right: mr.left + 26.0, bottom: mr.bottom - 6.0 };
                    self.draw_app_icon(&target, &dwrite, &brush, gen, app, mini_r);
                    draw_text(&target, &dwrite, &brush, &app.name, D2D_RECT_F { left: mini_r.right + 8.0, top: mr.top, right: mr.right - 8.0, bottom: mr.bottom }, 11.2, hov, false, DWRITE_TEXT_ALIGNMENT_LEADING, pal.text, 1.0);
                    mx += mw + 8.0;
                }
                next_y += 48.0;
            }

            draw_text(&target, &dwrite, &brush, "CATEGORIES  \u{00B7}  HOVER TO EXPAND", D2D_RECT_F { left: PAD + 8.0, top: next_y, right: 380.0, bottom: next_y + 14.0 }, 10.0, true, false, DWRITE_TEXT_ALIGNMENT_LEADING, pal.text_dim, 0.9);

            let cat_y = next_y + 20.0;
            let cat_gap = 8.0;
            let cat_w = (inner_w - cat_gap * 4.0) / 5.0;
            let cat_h = 38.0;

            for (i, cat) in Category::ALL.iter().enumerate() {
                let t = self.cat_springs[i].value;
                let cx = PAD + 8.0 + i as f32 * (cat_w + cat_gap);
                let cr = D2D_RECT_F { left: cx, top: cat_y - t * 1.5, right: cx + cat_w, bottom: cat_y + cat_h + t * 1.5 };
                self.rects.push((Hit::Category(i), D2D_RECT_F { left: cx, top: cat_y - 2.0, right: cx + cat_w, bottom: cat_y + cat_h + 6.0 }));
                let is_active = self.active_category == Some(i);
                fill_rr(&target, &brush, cr, R_INNER, if is_active { pal.pill_active_bg } else if t > 0.1 { pal.card_hover } else { pal.card_bg }, 0.88 + 0.12 * t);
                stroke_rr(&target, &brush, cr, R_INNER, if is_active { pal.accent } else { pal.rim }, 0.14 + 0.45 * t, if is_active { 1.3 } else { 1.0 });
                draw_text(&target, &dwrite, &brush, cat.label(), cr, 12.0, is_active || t > 0.3, false, DWRITE_TEXT_ALIGNMENT_CENTER, if is_active { pal.pill_active_fg } else { pal.text }, 1.0);
            }

            // Category drawer faded cleanly as a single group layer
            let d_alpha = self.drawer_spring.value.clamp(0.0, 1.0);
            if d_alpha > 0.03 {
                let drawer_layer = push_group_layer(&target, HUB_W, logical_h + 24.0, d_alpha);
                let drawer_top = cat_y + cat_h + 12.0;
                if self.current_drawer.is_empty() {
                    let er = D2D_RECT_F { left: PAD + 8.0, top: drawer_top, right: HUB_W - PAD - 8.0, bottom: drawer_top + 52.0 };
                    fill_rr(&target, &brush, er, R_INNER, pal.card_bg, 0.55);
                    draw_text(&target, &dwrite, &brush, "No installed apps in this category yet", er, 12.0, false, false, DWRITE_TEXT_ALIGNMENT_CENTER, pal.text_dim, 1.0);
                } else {
                    let drawer_copy = self.current_drawer.clone();
                    let cols = 3usize;
                    let col_gap = 8.0;
                    let col_w = (inner_w - col_gap * 2.0) / 3.0;
                    let row_h = 40.0;
                    for (idx, app) in drawer_copy.iter().take(12).enumerate() {
                        let col = idx % cols;
                        let row = idx / cols;
                        let ix = PAD + 8.0 + col as f32 * (col_w + col_gap);
                        let iy = drawer_top + row as f32 * (row_h + 8.0) + (1.0 - d_alpha) * 8.0;
                        if iy + row_h > logical_h - 6.0 { continue; }
                        let ir = D2D_RECT_F { left: ix, top: iy, right: ix + col_w, bottom: iy + row_h };
                        self.rects.push((Hit::DrawerItem(idx), ir));
                        let ht = self.item_springs[idx].value;
                        fill_rr(&target, &brush, ir, R_INNER, if ht > 0.15 { pal.card_hover } else { pal.card_bg }, 0.72 + 0.25 * ht);
                        stroke_rr(&target, &brush, ir, R_INNER, if ht > 0.15 { pal.accent } else { pal.rim }, 0.10 + 0.42 * ht, 1.0);
                        let icon_r = D2D_RECT_F { left: ir.left + 8.0, top: ir.top + 7.0, right: ir.left + 34.0, bottom: ir.bottom - 7.0 };
                        self.draw_app_icon(&target, &dwrite, &brush, gen, app, icon_r);
                        draw_text(&target, &dwrite, &brush, &app.name, D2D_RECT_F { left: icon_r.right + 10.0, top: ir.top, right: ir.right - 8.0, bottom: ir.bottom }, 12.0, ht > 0.3, false, DWRITE_TEXT_ALIGNMENT_LEADING, pal.text, 1.0);
                    }
                }
                if drawer_layer { unsafe { target.PopLayer(); } }
            }
        }

        if root_layer { unsafe { target.PopLayer(); } }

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

    fn hit_test(&self, x: f32, y: f32) -> Hit {
        for &(hit, r) in self.rects.iter().rev() {
            if x >= r.left && x <= r.right && y >= r.top && y <= r.bottom {
                return hit;
            }
        }
        Hit::None
    }

    fn handle_mouse_move(&mut self, x: f32, y: f32) {
        let mut track = TRACKMOUSEEVENT {
            cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32,
            dwFlags: TME_LEAVE,
            hwndTrack: self.hwnd,
            dwHoverTime: 0,
        };
        unsafe { let _ = TrackMouseEvent(&mut track); }
        let hit = self.hit_test(x, y);
        let mut changed = hit != self.hovered;
        self.hovered = hit;

        if self.query.trim().is_empty() {
            if let Hit::Category(cat_idx) = hit {
                if self.active_category != Some(cat_idx) {
                    self.active_category = Some(cat_idx);
                    self.rebuild_lists();
                    changed = true;
                }
            } else if let Hit::Pinned(_) = hit {
                if self.active_category.is_some() {
                    self.active_category = None;
                    self.rebuild_lists();
                    changed = true;
                }
            }
        } else if let Hit::SearchItem(idx) = hit {
            if self.selected_search != idx {
                self.selected_search = idx;
                changed = true;
            }
        }
        if changed { self.start_timer(); }
    }

    fn handle_click(&mut self, x: f32, y: f32) {
        match self.hit_test(x, y) {
            Hit::ThemeBtn => {
                self.theme = (self.theme + 1) % 3;
                save_theme(self.theme);
                self.mica_accent = windows_accent_rgb();
                self.render();
            }
            Hit::IconsBtn => {
                self.icons_visible = desktop_icons::toggle_desktop_icons();
                self.render();
            }
            Hit::Pinned(i) => if let Some(app) = self.pinned.get(i).cloned() { self.launch_app(&app); },
            Hit::MostUsed(i) => if let Some(app) = self.current_most_used.get(i).cloned() { self.launch_app(&app); },
            Hit::Category(i) => {
                self.active_category = if self.active_category == Some(i) { None } else { Some(i) };
                self.rebuild_lists();
                self.start_timer();
            }
            Hit::DrawerItem(i) => if let Some(app) = self.current_drawer.get(i).cloned() { self.launch_app(&app); },
            Hit::SearchItem(i) => if let Some(app) = self.current_results.get(i).cloned() { self.launch_app(&app); },
            Hit::None => {}
        }
    }
}

fn push_group_layer(target: &ID2D1DCRenderTarget, w: f32, h: f32, opacity: f32) -> bool {
    if opacity >= 0.995 { return false; }
    let Ok(layer) = (unsafe { target.CreateLayer(None) }) else { return false; };
    let mut lp = D2D1_LAYER_PARAMETERS::default();
    lp.contentBounds = D2D_RECT_F { left: 0.0, top: 0.0, right: w, bottom: h };
    lp.maskAntialiasMode = D2D1_ANTIALIAS_MODE_PER_PRIMITIVE;
    lp.maskTransform = Matrix3x2 { M11: 1.0, M12: 0.0, M21: 0.0, M22: 1.0, M31: 0.0, M32: 0.0 };
    lp.opacity = opacity.clamp(0.0, 1.0);
    lp.layerOptions = D2D1_LAYER_OPTIONS_NONE;
    unsafe { target.PushLayer(&lp, Some(&layer)); }
    true
}

fn color_f(rgb: u32, alpha: f32) -> D2D1_COLOR_F {
    D2D1_COLOR_F {
        r: ((rgb >> 16) & 0xFF) as f32 / 255.0,
        g: ((rgb >> 8) & 0xFF) as f32 / 255.0,
        b: (rgb & 0xFF) as f32 / 255.0,
        a: alpha.clamp(0.0, 1.0),
    }
}

fn lerp_rgb(a: u32, b: u32, t: f32) -> u32 {
    let ch = |shift: u32| -> u32 {
        let av = ((a >> shift) & 0xFF) as f32;
        let bv = ((b >> shift) & 0xFF) as f32;
        (av + (bv - av) * t).clamp(0.0, 255.0) as u32
    };
    (ch(16) << 16) | (ch(8) << 8) | ch(0)
}

fn fill_eased_grad(target: &ID2D1DCRenderTarget, fallback: &ID2D1SolidColorBrush, rect: D2D_RECT_F, radius: f32, top_rgb: u32, bot_rgb: u32, alpha: f32) {
    // 5-stop cubic eased gradient (avoids flat banding of 2-stop linear fills)
    let stops = [
        D2D1_GRADIENT_STOP { position: 0.00, color: color_f(top_rgb, alpha) },
        D2D1_GRADIENT_STOP { position: 0.25, color: color_f(lerp_rgb(top_rgb, bot_rgb, 0.14), alpha) },
        D2D1_GRADIENT_STOP { position: 0.55, color: color_f(lerp_rgb(top_rgb, bot_rgb, 0.50), alpha) },
        D2D1_GRADIENT_STOP { position: 0.82, color: color_f(lerp_rgb(top_rgb, bot_rgb, 0.86), alpha) },
        D2D1_GRADIENT_STOP { position: 1.00, color: color_f(bot_rgb, alpha) },
    ];
    let rr = D2D1_ROUNDED_RECT { rect, radiusX: radius, radiusY: radius };
    if let Ok(coll) = unsafe { target.CreateGradientStopCollection(&stops, D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP) } {
        let props = D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES {
            startPoint: Vector2 { X: rect.left, Y: rect.top },
            endPoint: Vector2 { X: rect.left, Y: rect.bottom },
        };
        if let Ok(grad) = unsafe { target.CreateLinearGradientBrush(&props, None, &coll) } {
            unsafe { target.FillRoundedRectangle(&rr, &grad); }
            return;
        }
    }
    fill_rr(target, fallback, rect, radius, top_rgb, alpha);
}

fn set_brush(brush: &ID2D1SolidColorBrush, rgb: u32, alpha: f32) {
    let c = color_f(rgb, alpha);
    unsafe { brush.SetColor(&c) };
}

fn offset_r(r: D2D_RECT_F, dx: f32, dy: f32) -> D2D_RECT_F {
    D2D_RECT_F { left: r.left + dx, top: r.top + dy, right: r.right + dx, bottom: r.bottom + dy }
}

fn fill_rr(target: &ID2D1DCRenderTarget, brush: &ID2D1SolidColorBrush, rect: D2D_RECT_F, radius: f32, rgb: u32, alpha: f32) {
    set_brush(brush, rgb, alpha);
    let rr = D2D1_ROUNDED_RECT { rect, radiusX: radius, radiusY: radius };
    unsafe { target.FillRoundedRectangle(&rr, brush) };
}

fn stroke_rr(target: &ID2D1DCRenderTarget, brush: &ID2D1SolidColorBrush, rect: D2D_RECT_F, radius: f32, rgb: u32, alpha: f32, width: f32) {
    set_brush(brush, rgb, alpha);
    let rr = D2D1_ROUNDED_RECT { rect, radiusX: radius, radiusY: radius };
    unsafe { target.DrawRoundedRectangle(&rr, brush, width, None) };
}

#[allow(clippy::too_many_arguments)]
fn draw_text(
    target: &ID2D1DCRenderTarget,
    dwrite: &IDWriteFactory,
    brush: &ID2D1SolidColorBrush,
    text: &str,
    rect: D2D_RECT_F,
    size: f32,
    bold: bool,
    mono_slashed: bool,
    align: windows::Win32::Graphics::DirectWrite::DWRITE_TEXT_ALIGNMENT,
    rgb: u32,
    alpha: f32,
) {
    let font_name = if mono_slashed {
        "Cascadia Mono"
    } else if size <= 11.5 {
        "Segoe UI"
    } else {
        "Segoe UI Variable Display"
    };
    let font = to_wide(font_name);
    let locale = to_wide("en-us");
    let Ok(fmt): std::result::Result<IDWriteTextFormat, _> = (unsafe {
        dwrite.CreateTextFormat(
            PCWSTR(font.as_ptr()),
            None,
            if bold { DWRITE_FONT_WEIGHT_SEMI_BOLD } else { DWRITE_FONT_WEIGHT_NORMAL },
            DWRITE_FONT_STYLE_NORMAL,
            DWRITE_FONT_STRETCH_NORMAL,
            size,
            PCWSTR(locale.as_ptr()),
        )
    }) else { return };
    unsafe {
        let _ = fmt.SetTextAlignment(align);
        let _ = fmt.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
        let _ = fmt.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
        let trim = DWRITE_TRIMMING { granularity: DWRITE_TRIMMING_GRANULARITY_CHARACTER, delimiter: 0, delimiterCount: 0 };
        let _ = fmt.SetTrimming(&trim, None);
    }
    set_brush(brush, rgb, alpha);
    let wide: Vec<u16> = text.encode_utf16().collect();
    if mono_slashed {
        let w = (rect.right - rect.left).max(1.0);
        let h = (rect.bottom - rect.top).max(1.0);
        if let Ok(layout) = unsafe { dwrite.CreateTextLayout(&wide, &fmt, w, h) } {
            if let Ok(typo) = unsafe { dwrite.CreateTypography() } {
                let _ = unsafe {
                    typo.AddFontFeature(DWRITE_FONT_FEATURE { nameTag: DWRITE_FONT_FEATURE_TAG_SLASHED_ZERO, parameter: 1 })
                };
                let _ = unsafe {
                    layout.SetTypography(&typo, DWRITE_TEXT_RANGE { startPosition: 0, length: wide.len() as u32 })
                };
            }
            unsafe {
                target.DrawTextLayout(Vector2 { X: rect.left, Y: rect.top }, &layout, brush, D2D1_DRAW_TEXT_OPTIONS_CLIP);
            }
            return;
        }
    }
    unsafe {
        target.DrawText(&wide, &fmt, &rect, brush, D2D1_DRAW_TEXT_OPTIONS_CLIP, DWRITE_MEASURING_MODE_NATURAL);
    }
}

unsafe extern "system" fn hub_wndproc(hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    let ptr = GetWindowLongPtrW(hwnd, GWLP_USERDATA) as *mut HubInner;
    if ptr.is_null() { return DefWindowProcW(hwnd, msg, wparam, lparam); }
    let state = &mut *ptr;
    match msg {
        WM_ERASEBKGND => LRESULT(1),
        WM_TIMER if wparam.0 == TIMER_SPRING => { state.tick_springs(); LRESULT(0) }
        WM_ACTIVATE => {
            if (wparam.0 & 0xFFFF) == 0
                && state.visible
                && !state.closing
                && state.opened_at.elapsed() > Duration::from_millis(180)
            {
                state.begin_close();
            }
            LRESULT(0)
        }
        WM_MOUSEMOVE => {
            let scale = state.dpi as f32 / 96.0;
            state.handle_mouse_move((lparam.0 & 0xFFFF) as i16 as f32 / scale, ((lparam.0 >> 16) & 0xFFFF) as i16 as f32 / scale);
            LRESULT(0)
        }
        WM_MOUSELEAVE_CODE => { state.hovered = Hit::None; state.start_timer(); LRESULT(0) }
        WM_LBUTTONDOWN => LRESULT(0),
        WM_LBUTTONUP => {
            let scale = state.dpi as f32 / 96.0;
            state.handle_click((lparam.0 & 0xFFFF) as i16 as f32 / scale, ((lparam.0 >> 16) & 0xFFFF) as i16 as f32 / scale);
            LRESULT(0)
        }
        WM_KEYDOWN => {
            match wparam.0 as u32 {
                0x1B => state.begin_close(),
                0x08 => if state.query.pop().is_some() { state.rebuild_lists(); state.start_timer(); },
                0x0D => {
                    if !state.query.trim().is_empty() {
                        if let Some(app) = state.current_results.get(state.selected_search).cloned() { state.launch_app(&app); }
                    } else if state.active_category.is_some() {
                        if let Some(app) = state.current_drawer.first().cloned() { state.launch_app(&app); }
                    }
                }
                0x26 => if !state.current_results.is_empty() { state.selected_search = state.selected_search.saturating_sub(1); state.start_timer(); },
                0x28 => if !state.current_results.is_empty() { state.selected_search = (state.selected_search + 1).min(state.current_results.len() - 1); state.start_timer(); },
                0x09 => if state.query.trim().is_empty() {
                    state.active_category = Some(match state.active_category { Some(i) => (i + 1) % 5, None => 0 });
                    state.rebuild_lists();
                    state.start_timer();
                },
                _ => {}
            }
            LRESULT(0)
        }
        WM_CHAR => {
            let ch_u32 = wparam.0 as u32;
            if ch_u32 >= 0x20 && ch_u32 != 0x7F {
                if let Some(ch) = char::from_u32(ch_u32) {
                    if state.query.len() < 64 {
                        state.query.push(ch);
                        state.selected_search = 0;
                        state.rebuild_lists();
                        state.start_timer();
                    }
                }
            }
            LRESULT(0)
        }
        _ => DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

pub struct SearchHubOverlay {
    inner: Box<HubInner>,
}

impl Default for SearchHubOverlay {
    fn default() -> Self { Self::new() }
}

impl SearchHubOverlay {
    pub fn new() -> Self { Self { inner: Box::new(HubInner::new()) } }

    fn ensure_window(&mut self) -> bool {
        if !self.inner.hwnd.0.is_null() { return true; }
        let cls = to_wide("WallpaperEngine1SearchHub");
        let title = to_wide("Wallpaper Engine 1.0 Search Hub");
        let hinst = unsafe { GetModuleHandleW(PCWSTR::null()).map(|m| HINSTANCE(m.0)).unwrap_or_default() };
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(hub_wndproc),
            hInstance: hinst,
            hCursor: unsafe { LoadCursorW(None, IDC_ARROW).unwrap_or_default() },
            lpszClassName: PCWSTR(cls.as_ptr()),
            ..Default::default()
        };
        unsafe { let _ = RegisterClassExW(&wc); }
        let Ok(hwnd) = (unsafe {
            CreateWindowExW(
                WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW,
                PCWSTR(cls.as_ptr()), PCWSTR(title.as_ptr()), WS_POPUP,
                100, 100, 720, 320, None, None, Some(hinst), None,
            )
        }) else { return false; };
        let raw_ptr: *mut HubInner = &mut *self.inner;
        unsafe { SetWindowLongPtrW(hwnd, GWLP_USERDATA, raw_ptr as isize); }
        self.inner.hwnd = hwnd;
        true
    }

    pub fn toggle(&mut self) {
        if !self.ensure_window() { return; }
        if self.inner.visible && !self.inner.closing {
            self.inner.begin_close();
        } else {
            self.inner.open();
        }
    }
}

impl Drop for SearchHubOverlay {
    fn drop(&mut self) {
        self.inner.stop_timer();
        self.inner.free_dib();
        if !self.inner.hwnd.0.is_null() {
            unsafe {
                SetWindowLongPtrW(self.inner.hwnd, GWLP_USERDATA, 0);
                let _ = DestroyWindow(self.inner.hwnd);
            }
            self.inner.hwnd = HWND::default();
        }
    }
}
'@
WriteUtf8 "crates\litewall-win\src\search_hub.rs" $searchHubRs

Write-Host "[3/4] Compiling Build 4A..." -ForegroundColor Cyan
cargo build --release --workspace
if ($LASTEXITCODE -ne 0) {
    Write-Host "`nCompile failed! Paste the red error lines above." -ForegroundColor Red
    return
}

Write-Host "[4/4] Deploying & launching Wallpaper Engine 1.0 (Build 4A)..." -ForegroundColor Green
Stop-Process -Name "WallpaperEngine1","WallpaperEngine1.Runtime" -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 600
Copy-Item "$repo\target\release\WallpaperEngine1.exe"        "$dist\WallpaperEngine1.exe" -Force
Copy-Item "$repo\target\release\WallpaperEngine1Runtime.exe" "$dist\WallpaperEngine1.Runtime.exe" -Force
Copy-Item "$repo\target\release\litewall_taskbar_tap.dll"    "$dist\WallpaperEngine1.TaskbarTap.dll" -Force

Start-Process "$dist\WallpaperEngine1.exe"
Write-Host "`nBUILD 4A LIVE! Press Ctrl+Shift+Space or click the Dock Search icon to test." -ForegroundColor Green