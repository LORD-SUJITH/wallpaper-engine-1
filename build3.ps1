$repo = "C:\dev\wallpaper-engine-1"
$dist = "C:\Apps\WallpaperEngine1"
$data = "$env:LOCALAPPDATA\WallpaperEngine1"
Set-Location $repo
$u = [System.Text.UTF8Encoding]::new($false)

function WriteUtf8($relPath, $content) {
    $full = Join-Path $repo $relPath
    [System.IO.File]::WriteAllText($full, $content, $u)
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
        Write-Host "WARNING: anchor not found in $relPath" -ForegroundColor Yellow
        return
    }
    [System.IO.File]::WriteAllText($full, $c, $u)
}

Write-Host "[1/7] Creating native high-DPI Shell Icon Atlas (app_icons.rs)..." -ForegroundColor Cyan
$appIconsRs = @'
//! High-DPI full-color app logo extractor via IShellItemImageFactory.
//! Supports .exe, .lnk shortcuts, and UWP/MSIX shell:AppsFolder AUMIDs.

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

fn resolve_parse_path(target: &str) -> String {
    let t = target.trim();
    match t.to_ascii_lowercase().as_str() {
        "explorer.exe" => r"C:\Windows\explorer.exe".into(),
        "taskmgr.exe" => r"C:\Windows\System32\Taskmgr.exe".into(),
        "notepad.exe" => r"C:\Windows\System32\notepad.exe".into(),
        "calc.exe" => r"C:\Windows\System32\calc.exe".into(),
        "control.exe" => r"C:\Windows\System32\control.exe".into(),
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
        GetDIBits(
            dc,
            hbmp,
            0,
            h,
            Some(buf.as_mut_ptr().cast()),
            &mut bmi,
            DIB_RGB_COLORS,
        )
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

pub fn extract_app_logo(target: &str, size_px: i32) -> Option<RawIcon> {
    let resolved = resolve_parse_path(target);
    if resolved.is_empty() {
        return None;
    }
    let wide = to_wide(&resolved);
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
                D2D_SIZE_U {
                    width: raw.w,
                    height: raw.h,
                },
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

Write-Host "[2/7] Upgrading Search Hub with real full-color logos & strict modern-app curator (search_hub.rs)..." -ForegroundColor Cyan
$searchHubRs = @'
//! Native Direct2D + DirectWrite Glass Pill Search Bar & Hover-Expand Category Hub.
//! Triggered globally via Ctrl+Shift+Space. Uses 0% CPU and 0 KB DIB when hidden.

use crate::app_icons::IconAtlas;
use crate::d2d_shared;
use crate::desktop_icons;
use crate::shell_icons::shell_open;
use crate::strings::to_wide;
use std::collections::{HashMap, HashSet};
use std::ffi::c_void;
use std::path::{Path, PathBuf};
use std::time::Instant;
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
    DWRITE_FONT_WEIGHT_NORMAL, DWRITE_FONT_WEIGHT_SEMI_BOLD, DWRITE_MEASURING_MODE_NATURAL,
    DWRITE_PARAGRAPH_ALIGNMENT_CENTER, DWRITE_TEXT_ALIGNMENT_CENTER, DWRITE_TEXT_ALIGNMENT_LEADING,
    DWRITE_TEXT_ALIGNMENT_TRAILING, DWRITE_TRIMMING, DWRITE_TRIMMING_GRANULARITY_CHARACTER,
    DWRITE_WORD_WRAPPING_NO_WRAP,
};
use windows::Win32::Graphics::Gdi::{
    BI_RGB, BITMAPINFO, BITMAPINFOHEADER, BLENDFUNCTION, CreateCompatibleDC, CreateDIBSection,
    DIB_RGB_COLORS, DeleteDC, DeleteObject, GetMonitorInfoW, HBITMAP, HDC, HGDIOBJ, MONITORINFO,
    MONITOR_DEFAULTTONEAREST, MonitorFromPoint, SelectObject,
};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Registry::{RegGetValueW, HKEY_CURRENT_USER, RRF_RT_REG_DWORD};
use windows::Win32::UI::HiDpi::GetDpiForWindow;
use windows::Win32::UI::Input::KeyboardAndMouse::{
    SetFocus, TME_LEAVE, TRACKMOUSEEVENT, TrackMouseEvent,
};
use windows::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DefWindowProcW, DestroyWindow, FindWindowW, GetCursorPos, GetWindowLongPtrW,
    GWLP_USERDATA, IDC_ARROW, KillTimer, LoadCursorW, PostMessageW, RegisterClassExW,
    SetForegroundWindow, SetTimer, SetWindowLongPtrW, ShowWindow, SW_HIDE, SW_SHOW, ULW_ALPHA,
    UpdateLayeredWindow, WM_ACTIVATE, WM_CHAR, WM_ERASEBKGND, WM_KEYDOWN, WM_LBUTTONDOWN,
    WM_LBUTTONUP, WM_MOUSEMOVE, WM_TIMER, WNDCLASSEXW, WS_EX_LAYERED, WS_EX_TOOLWINDOW,
    WS_EX_TOPMOST, WS_POPUP,
};
use windows_numerics::{Matrix3x2, Vector2};

const WM_MOUSELEAVE_CODE: u32 = 0x02A3;
const TIMER_SPRING: usize = 71;
const HUB_W: f32 = 740.0;
const BASE_H: f32 = 294.0;
const PAD: f32 = 16.0;

// -------------------- Theme Persistence --------------------

pub const THEME_OBSIDIAN: u8 = 0;
pub const THEME_NITRO: u8 = 1;
pub const THEME_MICA: u8 = 2;

pub(crate) fn data_dir() -> Option<PathBuf> {
    std::env::var("LOCALAPPDATA")
        .ok()
        .map(|base| PathBuf::from(base).join("WallpaperEngine1"))
}

pub fn load_theme() -> u8 {
    let Some(dir) = data_dir() else {
        return THEME_OBSIDIAN;
    };
    let Ok(text) = std::fs::read_to_string(dir.join("theme.json")) else {
        return THEME_OBSIDIAN;
    };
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
        0x60A5FA
    }
}

#[derive(Clone, Copy)]
struct Palette {
    shell_bg: u32,
    shell_alpha: f32,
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
    match theme {
        THEME_NITRO => Palette {
            shell_bg: 0x0C0A0B,
            shell_alpha: 0.93,
            card_bg: 0x161214,
            card_hover: 0x241B1E,
            accent: 0xE53935,
            rim: 0xFF5A54,
            text: 0xF7F5F5,
            text_dim: 0x9E9295,
            pill_active_bg: 0xE53935,
            pill_active_fg: 0xFFFFFF,
        },
        THEME_MICA => {
            let r = ((mica_accent >> 16) & 0xFF) as f32;
            let g = ((mica_accent >> 8) & 0xFF) as f32;
            let b = (mica_accent & 0xFF) as f32;
            let blend = |base: f32, c: f32, k: f32| -> u32 {
                (base * (1.0 - k) + c * k).clamp(0.0, 255.0) as u32
            };
            let bg = (blend(16.0, r, 0.14) << 16)
                | (blend(18.0, g, 0.14) << 8)
                | blend(22.0, b, 0.14);
            let card = (blend(26.0, r, 0.16) << 16)
                | (blend(29.0, g, 0.16) << 8)
                | blend(34.0, b, 0.16);
            let hover = (blend(38.0, r, 0.24) << 16)
                | (blend(42.0, g, 0.24) << 8)
                | blend(48.0, b, 0.24);
            Palette {
                shell_bg: bg,
                shell_alpha: 0.91,
                card_bg: card,
                card_hover: hover,
                accent: mica_accent,
                rim: mica_accent,
                text: 0xF5F7FA,
                text_dim: 0xA6B0BD,
                pill_active_bg: mica_accent,
                pill_active_fg: 0x0B0D10,
            }
        }
        _ => Palette {
            shell_bg: 0x0A0B0D,
            shell_alpha: 0.92,
            card_bg: 0x15171A,
            card_hover: 0x22252A,
            accent: 0xFFFFFF,
            rim: 0xFFFFFF,
            text: 0xF5F6F8,
            text_dim: 0x9297A0,
            pill_active_bg: 0xF5F6F8,
            pill_active_fg: 0x0A0B0D,
        },
    }
}

// -------------------- Critically-Damped Spring --------------------

#[derive(Clone, Copy, Default)]
struct Spring {
    value: f32,
    vel: f32,
    target: f32,
}

impl Spring {
    fn at(v: f32) -> Self {
        Self {
            value: v,
            vel: 0.0,
            target: v,
        }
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

// -------------------- Curated App Catalog --------------------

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

    fn tag(self) -> &'static str {
        match self {
            Category::Games => "GM",
            Category::Create => "DV",
            Category::Social => "WB",
            Category::Media => "MD",
            Category::System => "SY",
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

fn is_junk_shortcut(name: &str) -> bool {
    let l = name.to_ascii_lowercase();
    let blocked = [
        "updater",
        "update",
        "error reporter",
        "crash",
        "reporter",
        "helper",
        "uninstall",
        "readme",
        "help",
        "documentation",
        "support",
        "release notes",
        "app explorer",
        "recovery",
        "diagnostic",
        "wizard",
        "redistributable",
        "installer",
        "setup",
        "manual",
        "license",
        "website",
        "webpage",
        "visit ",
        "about ",
        "troubleshoot",
        "repair",
        "service",
        "daemon",
        "developer command",
        "developer powershell",
        "x64 native",
        "x86 native",
        "cross tools",
        "idle (",
        "pydoc",
        "module docs",
        "check for",
        "feedback",
        "get started",
        "narrator",
        "magnifier",
        "character map",
        "steps recorder",
        "windows fax",
        "wordpad",
        "quick assist",
        "remote desktop",
        "iscsi",
        "odbc",
        "component services",
        "event viewer",
        "local security",
        "performance monitor",
        "print management",
        "resource monitor",
        "system configuration",
        "system information",
        "task scheduler",
        "firewall",
        "windows tools",
        "defragment",
        "disk cleanup",
        "registry editor",
        "internet explorer",
        "adobe offers",
        "connect site",
        "printer connection",
        "epson",
        "legacy launcher",
        "roblox player",
        "blender 5.2",
        "steam support",
        "ea app",
        "command prompt",
        "powershell ise",
        "powershell (x86)",
        "windows powershell (x86)",
        "live captions",
        "voice access",
        "sync center",
        "speech recognition",
    ];
    blocked.iter().any(|b| l.contains(b))
}

fn classify_app(name: &str) -> Category {
    let l = name.to_ascii_lowercase();
    if [
        "steam", "epic", "fortnite", "roblox", "need for speed", "ea", "xbox",
        "valorant", "riot", "minecraft", "ubisoft", "battle.net", "genshin",
        "google play games", "solitaire", "game",
    ]
    .iter()
    .any(|k| l == *k || l.contains(k))
    {
        Category::Games
    } else if [
        "blender", "visual studio", "code", "capcut", "antigravity", "git", "terminal",
        "powershell", "obs", "photoshop", "figma", "unity", "unreal", "android studio",
        "cursor", "notepad", "qbittorrent",
    ]
    .iter()
    .any(|k| l.contains(k))
    {
        Category::Create
    } else if [
        "chrome", "brave", "edge", "firefox", "opera", "discord", "whatsapp", "telegram",
        "gemini", "dropbox", "slack", "zoom", "teams", "outlook", "chatgpt", "anydesk", "vpn",
    ]
    .iter()
    .any(|k| l.contains(k))
    {
        Category::Social
    } else if [
        "vlc", "youtube", "spotify", "music", "media", "photo", "camera", "audacity", "video",
        "paint", "clipchamp", "snipping", "movies",
    ]
    .iter()
    .any(|k| l.contains(k))
    {
        Category::Media
    } else {
        Category::System
    }
}

fn pinned_defaults() -> Vec<AppEntry> {
    vec![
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
            badge_color: 0x5865F2,
            badge_code: "DC",
        },
        AppEntry {
            id: "pin:whatsapp".into(),
            name: "WhatsApp".into(),
            target: r"shell:AppsFolder\5319275A.WhatsAppDesktop_cv1g1gvanyjgm!App".into(),
            category: Category::Social,
            badge_color: 0x25D366,
            badge_code: "WA",
        },
        AppEntry {
            id: "pin:chrome".into(),
            name: "Chrome".into(),
            target: r"shell:AppsFolder\Chrome".into(),
            category: Category::Social,
            badge_color: 0x4285F4,
            badge_code: "CH",
        },
        AppEntry {
            id: "pin:gemini".into(),
            name: "Gemini".into(),
            target: r"shell:AppsFolder\com.google.gemini.windows".into(),
            category: Category::Social,
            badge_color: 0x8B5CF6,
            badge_code: "GM",
        },
    ]
}

fn scan_shortcuts(dir: &Path, depth: u8, out: &mut Vec<AppEntry>, seen: &mut HashSet<String>) {
    if depth > 4 {
        return;
    }
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            scan_shortcuts(&path, depth + 1, out, seen);
            continue;
        }
        let ext = path
            .extension()
            .and_then(|s| s.to_str())
            .unwrap_or("")
            .to_ascii_lowercase();
        if ext != "lnk" {
            continue;
        }
        let Some(stem) = path.file_stem().and_then(|s| s.to_str()) else {
            continue;
        };
        let clean = stem.trim();
        let lower = clean.to_ascii_lowercase();
        if clean.is_empty() || is_junk_shortcut(clean) {
            continue;
        }
        // Skip duplicate Chrome profile shortcuts like "LORD SUJITH - Chrome"
        if lower.ends_with("- chrome") || lower == "google chrome" {
            continue;
        }
        if !seen.insert(lower) {
            continue;
        }
        let category = classify_app(clean);
        let color = match category {
            Category::Games => 0x3B82F6,
            Category::Create => 0xF59E0B,
            Category::Social => 0x10B981,
            Category::Media => 0xEC4899,
            Category::System => 0x64748B,
        };
        out.push(AppEntry {
            id: format!("app:{}", clean.to_ascii_lowercase()),
            name: clean.to_string(),
            target: path.to_string_lossy().to_string(),
            category,
            badge_color: color,
            badge_code: category.tag(),
        });
    }
}

fn load_usage() -> HashMap<String, u32> {
    let mut map = HashMap::new();
    let Some(dir) = data_dir() else { return map };
    let Ok(text) = std::fs::read_to_string(dir.join("search-usage.json")) else {
        return map;
    };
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
    if !s
        .chars()
        .all(|c| c.is_ascii_digit() || matches!(c, '.' | '+' | '-' | '*' | '/'))
    {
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

// -------------------- Hit Zones --------------------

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

// -------------------- Overlay State --------------------

struct HubInner {
    hwnd: HWND,
    visible: bool,
    closing: bool,
    dpi: u32,
    theme: u8,
    mica_accent: u32,
    icons_visible: bool,
    query: String,
    pinned: Vec<AppEntry>,
    apps: Vec<AppEntry>,
    indexed: bool,
    usage: HashMap<String, u32>,
    active_category: Option<usize>,
    hovered: Hit,
    selected_search: usize,
    icons: IconAtlas,
    // Springs
    open_spring: Spring,
    height_spring: Spring,
    drawer_spring: Spring,
    cat_springs: [Spring; 5],
    pin_springs: [Spring; 6],
    item_springs: [Spring; 12],
    last_tick: Instant,
    timer_on: bool,
    // Reusable GDI DIB (freed when hidden -> 0 KB at rest)
    mem_dc: HDC,
    hbmp: HBITMAP,
    dib_w: i32,
    dib_h: i32,
    win_x: i32,
    win_y: i32,
    // Layout hit rects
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
            dpi: 96,
            theme: THEME_OBSIDIAN,
            mica_accent: 0x60A5FA,
            icons_visible: true,
            query: String::new(),
            pinned: pinned_defaults(),
            apps: Vec::new(),
            indexed: false,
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

    fn ensure_indexed(&mut self) {
        if self.indexed {
            return;
        }
        self.indexed = true;
        self.usage = load_usage();
        save_usage(&self.usage);
        let mut seen = HashSet::new();
        for p in &self.pinned {
            seen.insert(p.name.to_ascii_lowercase());
            if let Some(first) = p.name.split_whitespace().next() {
                seen.insert(first.to_ascii_lowercase());
            }
        }
        // Clean modern daily apps only
        let builtins: [(&str, &str, Category, u32, &str); 8] = [
            (
                "NitroSense",
                r"shell:AppsFolder\ULICTekInc.NitroSenseforNotebook_nt9dgb7efx6bt!NitroSense",
                Category::System,
                0xE53935,
                "NS",
            ),
            ("Settings", "ms-settings:", Category::System, 0x3B82F6, "ST"),
            ("Task Manager", "taskmgr.exe", Category::System, 0x10B981, "TM"),
            ("File Explorer", "explorer.exe", Category::System, 0xF59E0B, "FE"),
            ("Terminal", "wt.exe", Category::Create, 0x6366F1, "WT"),
            ("Calculator", "calc.exe", Category::System, 0x64748B, "CA"),
            ("Notepad", "notepad.exe", Category::Create, 0x64748B, "NP"),
            ("Paint", "mspaint.exe", Category::Media, 0xEC4899, "PT"),
        ];
        for (name, target, cat, color, code) in builtins {
            if seen.insert(name.to_ascii_lowercase()) {
                self.apps.push(AppEntry {
                    id: format!("sys:{}", name.to_ascii_lowercase()),
                    name: name.into(),
                    target: target.into(),
                    category: cat,
                    badge_color: color,
                    badge_code: code,
                });
            }
        }
        for key in ["ProgramData", "APPDATA"] {
            if let Ok(base) = std::env::var(key) {
                let dir = PathBuf::from(base)
                    .join("Microsoft")
                    .join("Windows")
                    .join("Start Menu")
                    .join("Programs");
                scan_shortcuts(&dir, 0, &mut self.apps, &mut seen);
            }
        }
        if let Ok(profile) = std::env::var("USERPROFILE") {
            scan_shortcuts(&PathBuf::from(profile).join("Desktop"), 0, &mut self.apps, &mut seen);
        }
        scan_shortcuts(Path::new(r"C:\Users\Public\Desktop"), 0, &mut self.apps, &mut seen);
        self.apps
            .sort_by(|a, b| a.name.to_ascii_lowercase().cmp(&b.name.to_ascii_lowercase()));
    }

    fn rebuild_lists(&mut self) {
        let mut all_refs: Vec<AppEntry> = self
            .pinned
            .iter()
            .chain(self.apps.iter())
            .cloned()
            .collect();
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
                    format!("= {:.4}", val)
                        .trim_end_matches('0')
                        .trim_end_matches('.')
                        .to_string()
                };
                self.current_results.push(AppEntry {
                    id: "math".into(),
                    name: s,
                    target: String::new(),
                    category: Category::System,
                    badge_color: 0x10B981,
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
                    let ok = ql.chars().all(|qc| it.any(|nc| nc == qc));
                    if ok { 140 } else { 0 }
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
                    cb.cmp(&ca)
                        .then_with(|| a.name.to_ascii_lowercase().cmp(&b.name.to_ascii_lowercase()))
                });
                self.current_drawer = list.into_iter().take(12).collect();
            }
        }
    }

    fn target_height(&self) -> f32 {
        if !self.query.trim().is_empty() {
            let rows = self.current_results.len().max(1) as f32;
            86.0 + rows * 50.0 + 18.0
        } else {
            let most_used_h = if self.current_most_used.is_empty() { 0.0 } else { 48.0 };
            let drawer_h = if self.active_category.is_some() {
                let rows = ((self.current_drawer.len().max(1) + 2) / 3) as f32;
                26.0 + rows * 48.0 + 14.0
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
        if dc.0.is_null() {
            return false;
        }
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
        let Ok(hbmp) =
            (unsafe { CreateDIBSection(Some(dc), &bmi, DIB_RGB_COLORS, &mut bits, None, 0) })
        else {
            unsafe {
                let _ = DeleteDC(dc);
            }
            return false;
        };
        unsafe {
            let _ = SelectObject(dc, HGDIOBJ(hbmp.0));
        }
        self.mem_dc = dc;
        self.hbmp = hbmp;
        self.dib_w = w;
        self.dib_h = h;
        true
    }

    fn start_timer(&mut self) {
        if !self.timer_on && !self.hwnd.0.is_null() {
            self.last_tick = Instant::now();
            unsafe {
                let _ = SetTimer(Some(self.hwnd), TIMER_SPRING, 10, None);
            }
            self.timer_on = true;
        }
    }

    fn stop_timer(&mut self) {
        if self.timer_on && !self.hwnd.0.is_null() {
            unsafe {
                let _ = KillTimer(Some(self.hwnd), TIMER_SPRING);
            }
            self.timer_on = false;
        }
    }

    fn open(&mut self) {
        self.ensure_indexed();
        self.theme = load_theme();
        self.mica_accent = windows_accent_rgb();
        self.icons_visible = desktop_icons::desktop_icons_visible();
        self.query.clear();
        self.active_category = None;
        self.hovered = Hit::None;
        self.selected_search = 0;
        self.closing = false;
        self.visible = true;
        self.rebuild_lists();

        self.dpi = unsafe { GetDpiForWindow(self.hwnd) }.max(96);
        let scale = self.dpi as f32 / 96.0;
        let mut cur = POINT::default();
        let _ = unsafe { GetCursorPos(&mut cur) };
        let hmon = unsafe { MonitorFromPoint(cur, MONITOR_DEFAULTTONEAREST) };
        let mut mi = MONITORINFO {
            cbSize: std::mem::size_of::<MONITORINFO>() as u32,
            ..Default::default()
        };
        let _ = unsafe { GetMonitorInfoW(hmon, &mut mi) };
        let mon_w = mi.rcWork.right - mi.rcWork.left;
        let mon_h = mi.rcWork.bottom - mi.rcWork.top;
        let px_w = (HUB_W * scale).round() as i32;
        self.win_x = mi.rcWork.left + (mon_w - px_w) / 2;
        self.win_y = mi.rcWork.top + ((mon_h as f32) * 0.13).round() as i32;

        self.open_spring = Spring::at(0.0);
        self.open_spring.target = 1.0;
        let th = self.target_height();
        self.height_spring = Spring::at(th - 22.0);
        self.height_spring.target = th;
        self.drawer_spring = Spring::at(0.0);
        for s in &mut self.cat_springs {
            *s = Spring::at(0.0);
        }
        for s in &mut self.pin_springs {
            *s = Spring::at(0.0);
        }
        for s in &mut self.item_springs {
            *s = Spring::at(0.0);
        }

        self.render();
        unsafe {
            let _ = ShowWindow(self.hwnd, SW_SHOW);
            let _ = SetForegroundWindow(self.hwnd);
            let _ = SetFocus(Some(self.hwnd));
        }
        self.start_timer();
    }

    fn begin_close(&mut self) {
        if !self.visible || self.closing {
            return;
        }
        self.closing = true;
        self.open_spring.target = 0.0;
        self.start_timer();
    }

    fn finish_hide(&mut self) {
        self.visible = false;
        self.closing = false;
        self.stop_timer();
        unsafe {
            let _ = ShowWindow(self.hwnd, SW_HIDE);
        }
        self.free_dib();
    }

    fn launch_app(&mut self, app: &AppEntry) {
        if app.target.is_empty() {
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
        self.drawer_spring.target = if self.query.trim().is_empty() && self.active_category.is_some() {
            1.0
        } else {
            0.0
        };
        for i in 0..5 {
            self.cat_springs[i].target =
                if self.active_category == Some(i) || self.hovered == Hit::Category(i) {
                    1.0
                } else {
                    0.0
                };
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
        moving |= self.open_spring.step(dt, 420.0, 30.0);
        moving |= self.height_spring.step(dt, 340.0, 29.0);
        moving |= self.drawer_spring.step(dt, 360.0, 28.0);
        for s in &mut self.cat_springs {
            moving |= s.step(dt, 480.0, 30.0);
        }
        for s in &mut self.pin_springs {
            moving |= s.step(dt, 520.0, 30.0);
        }
        for s in &mut self.item_springs {
            moving |= s.step(dt, 500.0, 30.0);
        }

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
        alpha: f32,
        radius: f32,
    ) {
        if !app.target.is_empty() {
            if let Some(bmp) = self.icons.get(target, gen, &app.target, 64) {
                unsafe {
                    target.DrawBitmap(
                        &bmp,
                        Some(&rect),
                        alpha,
                        D2D1_BITMAP_INTERPOLATION_MODE_LINEAR,
                        None,
                    );
                }
                return;
            }
        }
        fill_rr(target, brush, rect, radius, app.badge_color, 0.28 * alpha);
        stroke_rr(target, brush, rect, radius, app.badge_color, 0.72 * alpha, 1.0);
        draw_text(
            target,
            dwrite,
            brush,
            app.badge_code,
            rect,
            11.0,
            true,
            DWRITE_TEXT_ALIGNMENT_CENTER,
            0xFFFFFF,
            alpha,
        );
    }

    fn render(&mut self) {
        let Some((_, dwrite, target, brush, gen)) = d2d_shared::acquire() else {
            return;
        };
        let scale = self.dpi as f32 / 96.0;
        let logical_h = self.height_spring.value.clamp(120.0, 580.0);
        let px_w = (HUB_W * scale).round() as i32;
        let px_h = ((logical_h + 24.0) * scale).round() as i32;
        if !self.ensure_dib(px_w, px_h) {
            return;
        }

        let bind_rect = RECT {
            left: 0,
            top: 0,
            right: px_w,
            bottom: px_h,
        };
        if unsafe { target.BindDC(self.mem_dc, &bind_rect) }.is_err() {
            d2d_shared::invalidate_target();
            return;
        }

        let pal = palette_for(self.theme, self.mica_accent);
        let alpha = self.open_spring.value.clamp(0.0, 1.0);
        let y_off = (1.0 - alpha) * 12.0;

        self.rects.clear();

        unsafe {
            target.BeginDraw();
            target.SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
            target.SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE);
            target.SetTransform(&Matrix3x2 {
                M11: scale,
                M12: 0.0,
                M21: 0.0,
                M22: scale,
                M31: 0.0,
                M32: y_off * scale,
            });
            target.Clear(Some(&D2D1_COLOR_F {
                r: 0.0,
                g: 0.0,
                b: 0.0,
                a: 0.0,
            }));
        }

        let shell_r = D2D_RECT_F {
            left: 6.0,
            top: 6.0,
            right: HUB_W - 6.0,
            bottom: logical_h - 4.0,
        };
        fill_rr(&target, &brush, offset_r(shell_r, 0.0, 5.0), 22.0, 0x000000, 0.44 * alpha);
        fill_rr(&target, &brush, shell_r, 22.0, pal.shell_bg, pal.shell_alpha * alpha);
        stroke_rr(&target, &brush, shell_r, 22.0, pal.rim, 0.24 * alpha, 1.0);
        set_brush(&brush, pal.rim, 0.36 * alpha);
        unsafe {
            target.DrawLine(
                Vector2 { X: shell_r.left + 28.0, Y: shell_r.top + 1.0 },
                Vector2 { X: shell_r.right - 28.0, Y: shell_r.top + 1.0 },
                &brush,
                1.0,
                None,
            );
        }

        // --- Glass Pill Search Bar ---
        let bar_r = D2D_RECT_F {
            left: PAD + 6.0,
            top: PAD + 6.0,
            right: HUB_W - PAD - 6.0,
            bottom: PAD + 56.0,
        };
        fill_rr(&target, &brush, bar_r, 25.0, pal.card_bg, 0.96 * alpha);
        stroke_rr(&target, &brush, bar_r, 25.0, pal.accent, 0.38 * alpha, 1.15);

        let gx = bar_r.left + 22.0;
        let gy = (bar_r.top + bar_r.bottom) * 0.5;
        set_brush(&brush, pal.text_dim, 0.9 * alpha);
        unsafe {
            target.DrawEllipse(
                &D2D1_ELLIPSE {
                    point: Vector2 { X: gx - 1.5, Y: gy - 1.5 },
                    radiusX: 6.2,
                    radiusY: 6.2,
                },
                &brush,
                1.6,
                None,
            );
            target.DrawLine(
                Vector2 { X: gx + 3.0, Y: gy + 3.0 },
                Vector2 { X: gx + 7.5, Y: gy + 7.5 },
                &brush,
                1.7,
                None,
            );
        }

        let theme_r = D2D_RECT_F {
            left: bar_r.right - 92.0,
            top: bar_r.top + 10.0,
            right: bar_r.right - 12.0,
            bottom: bar_r.bottom - 10.0,
        };
        let icons_r = D2D_RECT_F {
            left: theme_r.left - 96.0,
            top: bar_r.top + 10.0,
            right: theme_r.left - 8.0,
            bottom: bar_r.bottom - 10.0,
        };
        self.rects.push((Hit::ThemeBtn, theme_r));
        self.rects.push((Hit::IconsBtn, icons_r));

        let icons_hov = self.hovered == Hit::IconsBtn;
        fill_rr(
            &target,
            &brush,
            icons_r,
            14.0,
            if !self.icons_visible { pal.pill_active_bg } else if icons_hov { pal.card_hover } else { pal.shell_bg },
            0.9 * alpha,
        );
        stroke_rr(&target, &brush, icons_r, 14.0, pal.rim, 0.16 * alpha, 1.0);
        draw_text(
            &target,
            &dwrite,
            &brush,
            if self.icons_visible { "Icons: On" } else { "Icons: Off" },
            icons_r,
            11.0,
            true,
            DWRITE_TEXT_ALIGNMENT_CENTER,
            if !self.icons_visible { pal.pill_active_fg } else { pal.text_dim },
            alpha,
        );

        let theme_hov = self.hovered == Hit::ThemeBtn;
        fill_rr(
            &target,
            &brush,
            theme_r,
            14.0,
            if theme_hov { pal.card_hover } else { pal.shell_bg },
            0.9 * alpha,
        );
        stroke_rr(&target, &brush, theme_r, 14.0, pal.accent, if theme_hov { 0.55 } else { 0.25 } * alpha, 1.0);
        draw_text(
            &target,
            &dwrite,
            &brush,
            theme_name(self.theme),
            theme_r,
            11.0,
            true,
            DWRITE_TEXT_ALIGNMENT_CENTER,
            pal.text,
            alpha,
        );

        let text_r = D2D_RECT_F {
            left: bar_r.left + 42.0,
            top: bar_r.top,
            right: icons_r.left - 10.0,
            bottom: bar_r.bottom,
        };
        if self.query.is_empty() {
            draw_text(
                &target,
                &dwrite,
                &brush,
                "Search apps, calculate, or hover a category...",
                text_r,
                14.5,
                false,
                DWRITE_TEXT_ALIGNMENT_LEADING,
                pal.text_dim,
                0.85 * alpha,
            );
        } else {
            let shown = format!("{}|", self.query);
            draw_text(
                &target,
                &dwrite,
                &brush,
                &shown,
                text_r,
                15.0,
                false,
                DWRITE_TEXT_ALIGNMENT_LEADING,
                pal.text,
                alpha,
            );
        }

        let body_y = bar_r.bottom + 14.0;
        if !self.query.trim().is_empty() {
            let results = self.current_results.clone();
            if results.is_empty() {
                draw_text(
                    &target,
                    &dwrite,
                    &brush,
                    "No matching apps found",
                    D2D_RECT_F {
                        left: PAD + 14.0,
                        top: body_y,
                        right: HUB_W - PAD - 14.0,
                        bottom: body_y + 40.0,
                    },
                    13.0,
                    false,
                    DWRITE_TEXT_ALIGNMENT_CENTER,
                    pal.text_dim,
                    alpha,
                );
            } else {
                for (idx, app) in results.iter().enumerate() {
                    let row_y = body_y + idx as f32 * 50.0;
                    let row_r = D2D_RECT_F {
                        left: PAD + 6.0,
                        top: row_y,
                        right: HUB_W - PAD - 6.0,
                        bottom: row_y + 44.0,
                    };
                    self.rects.push((Hit::SearchItem(idx), row_r));
                    let t = self.item_springs.get(idx).map(|s| s.value).unwrap_or(0.0);
                    fill_rr(
                        &target,
                        &brush,
                        row_r,
                        12.0,
                        if t > 0.1 { pal.card_hover } else { pal.card_bg },
                        (0.45 + 0.50 * t) * alpha,
                    );
                    if t > 0.05 {
                        stroke_rr(&target, &brush, row_r, 12.0, pal.accent, 0.42 * t * alpha, 1.1);
                    }
                    let icon_r = D2D_RECT_F {
                        left: row_r.left + 10.0,
                        top: row_r.top + 8.0,
                        right: row_r.left + 38.0,
                        bottom: row_r.bottom - 8.0,
                    };
                    self.draw_app_icon(&target, &dwrite, &brush, gen, app, icon_r, alpha, 8.0);
                    draw_text(
                        &target,
                        &dwrite,
                        &brush,
                        &app.name,
                        D2D_RECT_F {
                            left: icon_r.right + 12.0,
                            top: row_r.top,
                            right: row_r.right - 120.0,
                            bottom: row_r.bottom,
                        },
                        13.5,
                        t > 0.3,
                        DWRITE_TEXT_ALIGNMENT_LEADING,
                        pal.text,
                        alpha,
                    );
                    draw_text(
                        &target,
                        &dwrite,
                        &brush,
                        app.category.label(),
                        D2D_RECT_F {
                            left: row_r.right - 118.0,
                            top: row_r.top,
                            right: row_r.right - 14.0,
                            bottom: row_r.bottom,
                        },
                        11.0,
                        false,
                        DWRITE_TEXT_ALIGNMENT_TRAILING,
                        pal.text_dim,
                        alpha,
                    );
                }
            }
        } else {
            // --- Pinned 6-Tile Dock with Real Full-Color Logos ---
            draw_text(
                &target,
                &dwrite,
                &brush,
                "PINNED",
                D2D_RECT_F {
                    left: PAD + 10.0,
                    top: body_y,
                    right: 220.0,
                    bottom: body_y + 16.0,
                },
                10.0,
                true,
                DWRITE_TEXT_ALIGNMENT_LEADING,
                pal.text_dim,
                0.9 * alpha,
            );

            let pin_y = body_y + 22.0;
            let inner_w = HUB_W - 2.0 * (PAD + 6.0);
            let gap = 10.0;
            let tile_w = (inner_w - gap * 5.0) / 6.0;
            let tile_h = 88.0;
            let pinned_copy = self.pinned.clone();

            for (i, app) in pinned_copy.iter().take(6).enumerate() {
                let t = self.pin_springs[i].value;
                let lift = t * 4.0;
                let tx = PAD + 6.0 + i as f32 * (tile_w + gap);
                let tr = D2D_RECT_F {
                    left: tx,
                    top: pin_y - lift,
                    right: tx + tile_w,
                    bottom: pin_y + tile_h - lift,
                };
                self.rects.push((Hit::Pinned(i), D2D_RECT_F {
                    left: tx,
                    top: pin_y,
                    right: tx + tile_w,
                    bottom: pin_y + tile_h,
                }));
                fill_rr(
                    &target,
                    &brush,
                    tr,
                    15.0,
                    if t > 0.15 { pal.card_hover } else { pal.card_bg },
                    (0.84 + 0.14 * t) * alpha,
                );
                stroke_rr(
                    &target,
                    &brush,
                    tr,
                    15.0,
                    if t > 0.15 { pal.accent } else { pal.rim },
                    (0.11 + 0.36 * t) * alpha,
                    if t > 0.2 { 1.2 } else { 1.0 },
                );
                let cx = (tr.left + tr.right) * 0.5;
                let half = 18.0 + t * 2.5;
                let icon_r = D2D_RECT_F {
                    left: cx - half,
                    top: tr.top + 32.0 - half,
                    right: cx + half,
                    bottom: tr.top + 32.0 + half,
                };
                self.draw_app_icon(&target, &dwrite, &brush, gen, app, icon_r, alpha, 10.0);
                draw_text(
                    &target,
                    &dwrite,
                    &brush,
                    &app.name,
                    D2D_RECT_F {
                        left: tr.left + 4.0,
                        top: tr.top + 58.0,
                        right: tr.right - 4.0,
                        bottom: tr.bottom - 6.0,
                    },
                    11.2,
                    t > 0.3,
                    DWRITE_TEXT_ALIGNMENT_CENTER,
                    pal.text,
                    alpha,
                );
            }

            let mut next_y = pin_y + tile_h + 14.0;
            if !self.current_most_used.is_empty() {
                let most_copy = self.current_most_used.clone();
                draw_text(
                    &target,
                    &dwrite,
                    &brush,
                    "MOST USED",
                    D2D_RECT_F {
                        left: PAD + 10.0,
                        top: next_y + 7.0,
                        right: PAD + 92.0,
                        bottom: next_y + 29.0,
                    },
                    9.8,
                    true,
                    DWRITE_TEXT_ALIGNMENT_LEADING,
                    pal.text_dim,
                    0.9 * alpha,
                );
                let mut mx = PAD + 96.0;
                for (i, app) in most_copy.iter().enumerate() {
                    let mw = 142.0;
                    let mr = D2D_RECT_F {
                        left: mx,
                        top: next_y + 2.0,
                        right: (mx + mw).min(HUB_W - PAD - 6.0),
                        bottom: next_y + 34.0,
                    };
                    self.rects.push((Hit::MostUsed(i), mr));
                    let hov = self.hovered == Hit::MostUsed(i);
                    fill_rr(
                        &target,
                        &brush,
                        mr,
                        16.0,
                        if hov { pal.card_hover } else { pal.card_bg },
                        0.88 * alpha,
                    );
                    stroke_rr(&target, &brush, mr, 16.0, pal.rim, if hov { 0.35 } else { 0.12 } * alpha, 1.0);
                    let mini_r = D2D_RECT_F {
                        left: mr.left + 8.0,
                        top: mr.top + 6.0,
                        right: mr.left + 28.0,
                        bottom: mr.bottom - 6.0,
                    };
                    self.draw_app_icon(&target, &dwrite, &brush, gen, app, mini_r, alpha, 6.0);
                    draw_text(
                        &target,
                        &dwrite,
                        &brush,
                        &app.name,
                        D2D_RECT_F {
                            left: mini_r.right + 7.0,
                            top: mr.top,
                            right: mr.right - 8.0,
                            bottom: mr.bottom,
                        },
                        11.2,
                        hov,
                        DWRITE_TEXT_ALIGNMENT_LEADING,
                        pal.text,
                        alpha,
                    );
                    mx += mw + 8.0;
                }
                next_y += 48.0;
            }

            // --- Hover-Expand Category Pills (clean Unicode middle dot) ---
            draw_text(
                &target,
                &dwrite,
                &brush,
                "CATEGORIES  \u{00B7}  HOVER TO EXPAND",
                D2D_RECT_F {
                    left: PAD + 10.0,
                    top: next_y,
                    right: 380.0,
                    bottom: next_y + 16.0,
                },
                10.0,
                true,
                DWRITE_TEXT_ALIGNMENT_LEADING,
                pal.text_dim,
                0.9 * alpha,
            );

            let cat_y = next_y + 22.0;
            let cat_gap = 8.0;
            let cat_w = (inner_w - cat_gap * 4.0) / 5.0;
            let cat_h = 40.0;

            for (i, cat) in Category::ALL.iter().enumerate() {
                let t = self.cat_springs[i].value;
                let cx = PAD + 6.0 + i as f32 * (cat_w + cat_gap);
                let cr = D2D_RECT_F {
                    left: cx,
                    top: cat_y - t * 2.0,
                    right: cx + cat_w,
                    bottom: cat_y + cat_h + t * 2.0,
                };
                self.rects.push((Hit::Category(i), D2D_RECT_F {
                    left: cx,
                    top: cat_y - 2.0,
                    right: cx + cat_w,
                    bottom: cat_y + cat_h + 6.0,
                }));
                let is_active = self.active_category == Some(i);
                fill_rr(
                    &target,
                    &brush,
                    cr,
                    18.0,
                    if is_active { pal.pill_active_bg } else if t > 0.1 { pal.card_hover } else { pal.card_bg },
                    (0.85 + 0.15 * t) * alpha,
                );
                stroke_rr(
                    &target,
                    &brush,
                    cr,
                    18.0,
                    if is_active { pal.accent } else { pal.rim },
                    (0.14 + 0.35 * t) * alpha,
                    1.0,
                );
                draw_text(
                    &target,
                    &dwrite,
                    &brush,
                    cat.label(),
                    cr,
                    12.0,
                    is_active || t > 0.3,
                    DWRITE_TEXT_ALIGNMENT_CENTER,
                    if is_active { pal.pill_active_fg } else { pal.text },
                    alpha,
                );
            }

            let d_alpha = self.drawer_spring.value.clamp(0.0, 1.0);
            if d_alpha > 0.03 && !self.current_drawer.is_empty() {
                let drawer_copy = self.current_drawer.clone();
                let drawer_top = cat_y + cat_h + 14.0;
                let cols = 3usize;
                let col_gap = 8.0;
                let col_w = (inner_w - col_gap * 2.0) / 3.0;
                let row_h = 42.0;

                for (idx, app) in drawer_copy.iter().take(12).enumerate() {
                    let col = idx % cols;
                    let row = idx / cols;
                    let ix = PAD + 6.0 + col as f32 * (col_w + col_gap);
                    let iy = drawer_top + row as f32 * (row_h + 6.0) + (1.0 - d_alpha) * 10.0;
                    if iy + row_h > logical_h - 6.0 {
                        continue;
                    }
                    let ir = D2D_RECT_F {
                        left: ix,
                        top: iy,
                        right: ix + col_w,
                        bottom: iy + row_h,
                    };
                    self.rects.push((Hit::DrawerItem(idx), ir));
                    let ht = self.item_springs[idx].value;
                    fill_rr(
                        &target,
                        &brush,
                        ir,
                        12.0,
                        if ht > 0.15 { pal.card_hover } else { pal.card_bg },
                        (0.65 + 0.30 * ht) * d_alpha * alpha,
                    );
                    stroke_rr(
                        &target,
                        &brush,
                        ir,
                        12.0,
                        if ht > 0.15 { pal.accent } else { pal.rim },
                        (0.10 + 0.34 * ht) * d_alpha * alpha,
                        1.0,
                    );
                    let icon_r = D2D_RECT_F {
                        left: ir.left + 8.0,
                        top: ir.top + 8.0,
                        right: ir.left + 34.0,
                        bottom: ir.bottom - 8.0,
                    };
                    self.draw_app_icon(&target, &dwrite, &brush, gen, app, icon_r, d_alpha * alpha, 7.0);
                    draw_text(
                        &target,
                        &dwrite,
                        &brush,
                        &app.name,
                        D2D_RECT_F {
                            left: icon_r.right + 9.0,
                            top: ir.top,
                            right: ir.right - 8.0,
                            bottom: ir.bottom,
                        },
                        12.0,
                        ht > 0.3,
                        DWRITE_TEXT_ALIGNMENT_LEADING,
                        pal.text,
                        d_alpha * alpha,
                    );
                }
            }
        }

        if unsafe { target.EndDraw(None, None) }.is_err() {
            d2d_shared::invalidate_target();
            return;
        }

        let pt_dst = POINT {
            x: self.win_x,
            y: self.win_y,
        };
        let sz = SIZE { cx: px_w, cy: px_h };
        let pt_src = POINT { x: 0, y: 0 };
        let blend = BLENDFUNCTION {
            BlendOp: 0,
            BlendFlags: 0,
            SourceConstantAlpha: 255,
            AlphaFormat: 1,
        };
        let _ = unsafe {
            UpdateLayeredWindow(
                self.hwnd,
                None,
                Some(&pt_dst),
                Some(&sz),
                Some(self.mem_dc),
                Some(&pt_src),
                COLORREF(0),
                Some(&blend),
                ULW_ALPHA,
            )
        };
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
        unsafe {
            let _ = TrackMouseEvent(&mut track);
        }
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

        if changed {
            self.start_timer();
        }
    }

    fn handle_click(&mut self, x: f32, y: f32) {
        let hit = self.hit_test(x, y);
        match hit {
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
            Hit::Pinned(i) => {
                if let Some(app) = self.pinned.get(i).cloned() {
                    self.launch_app(&app);
                }
            }
            Hit::MostUsed(i) => {
                if let Some(app) = self.current_most_used.get(i).cloned() {
                    self.launch_app(&app);
                }
            }
            Hit::Category(i) => {
                self.active_category = if self.active_category == Some(i) { None } else { Some(i) };
                self.rebuild_lists();
                self.start_timer();
            }
            Hit::DrawerItem(i) => {
                if let Some(app) = self.current_drawer.get(i).cloned() {
                    self.launch_app(&app);
                }
            }
            Hit::SearchItem(i) => {
                if let Some(app) = self.current_results.get(i).cloned() {
                    self.launch_app(&app);
                }
            }
            Hit::None => {}
        }
    }
}

fn set_brush(brush: &ID2D1SolidColorBrush, rgb: u32, alpha: f32) {
    let color = D2D1_COLOR_F {
        r: ((rgb >> 16) & 0xFF) as f32 / 255.0,
        g: ((rgb >> 8) & 0xFF) as f32 / 255.0,
        b: (rgb & 0xFF) as f32 / 255.0,
        a: alpha.clamp(0.0, 1.0),
    };
    unsafe { brush.SetColor(&color) };
}

fn offset_r(r: D2D_RECT_F, dx: f32, dy: f32) -> D2D_RECT_F {
    D2D_RECT_F {
        left: r.left + dx,
        top: r.top + dy,
        right: r.right + dx,
        bottom: r.bottom + dy,
    }
}

fn fill_rr(
    target: &ID2D1DCRenderTarget,
    brush: &ID2D1SolidColorBrush,
    rect: D2D_RECT_F,
    radius: f32,
    rgb: u32,
    alpha: f32,
) {
    set_brush(brush, rgb, alpha);
    let rr = D2D1_ROUNDED_RECT {
        rect,
        radiusX: radius,
        radiusY: radius,
    };
    unsafe { target.FillRoundedRectangle(&rr, brush) };
}

fn stroke_rr(
    target: &ID2D1DCRenderTarget,
    brush: &ID2D1SolidColorBrush,
    rect: D2D_RECT_F,
    radius: f32,
    rgb: u32,
    alpha: f32,
    width: f32,
) {
    set_brush(brush, rgb, alpha);
    let rr = D2D1_ROUNDED_RECT {
        rect,
        radiusX: radius,
        radiusY: radius,
    };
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
    align: windows::Win32::Graphics::DirectWrite::DWRITE_TEXT_ALIGNMENT,
    rgb: u32,
    alpha: f32,
) {
    let font = to_wide("Segoe UI Variable Display");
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
    }) else {
        return;
    };
    unsafe {
        let _ = fmt.SetTextAlignment(align);
        let _ = fmt.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
        let _ = fmt.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
        let trim = DWRITE_TRIMMING {
            granularity: DWRITE_TRIMMING_GRANULARITY_CHARACTER,
            delimiter: 0,
            delimiterCount: 0,
        };
        let _ = fmt.SetTrimming(&trim, None);
    }
    set_brush(brush, rgb, alpha);
    let wide: Vec<u16> = text.encode_utf16().collect();
    unsafe {
        target.DrawText(
            &wide,
            &fmt,
            &rect,
            brush,
            D2D1_DRAW_TEXT_OPTIONS_CLIP,
            DWRITE_MEASURING_MODE_NATURAL,
        );
    }
}

unsafe extern "system" fn hub_wndproc(
    hwnd: HWND,
    msg: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    let ptr = GetWindowLongPtrW(hwnd, GWLP_USERDATA) as *mut HubInner;
    if ptr.is_null() {
        return DefWindowProcW(hwnd, msg, wparam, lparam);
    }
    let state = &mut *ptr;
    match msg {
        WM_ERASEBKGND => LRESULT(1),
        WM_TIMER if wparam.0 == TIMER_SPRING => {
            state.tick_springs();
            LRESULT(0)
        }
        WM_ACTIVATE => {
            if (wparam.0 & 0xFFFF) == 0 && state.visible && !state.closing {
                state.begin_close();
            }
            LRESULT(0)
        }
        WM_MOUSEMOVE => {
            let scale = state.dpi as f32 / 96.0;
            let x = (lparam.0 & 0xFFFF) as i16 as f32 / scale;
            let y = ((lparam.0 >> 16) & 0xFFFF) as i16 as f32 / scale;
            state.handle_mouse_move(x, y);
            LRESULT(0)
        }
        WM_MOUSELEAVE_CODE => {
            state.hovered = Hit::None;
            state.start_timer();
            LRESULT(0)
        }
        WM_LBUTTONDOWN => LRESULT(0),
        WM_LBUTTONUP => {
            let scale = state.dpi as f32 / 96.0;
            let x = (lparam.0 & 0xFFFF) as i16 as f32 / scale;
            let y = ((lparam.0 >> 16) & 0xFFFF) as i16 as f32 / scale;
            state.handle_click(x, y);
            LRESULT(0)
        }
        WM_KEYDOWN => {
            let vk = wparam.0 as u32;
            match vk {
                0x1B => state.begin_close(),
                0x08 => {
                    if state.query.pop().is_some() {
                        state.rebuild_lists();
                        state.start_timer();
                    }
                }
                0x0D => {
                    if !state.query.trim().is_empty() {
                        if let Some(app) = state.current_results.get(state.selected_search).cloned() {
                            state.launch_app(&app);
                        }
                    } else if state.active_category.is_some() {
                        if let Some(app) = state.current_drawer.first().cloned() {
                            state.launch_app(&app);
                        }
                    }
                }
                0x26 => {
                    if !state.current_results.is_empty() {
                        state.selected_search = state.selected_search.saturating_sub(1);
                        state.start_timer();
                    }
                }
                0x28 => {
                    if !state.current_results.is_empty() {
                        state.selected_search =
                            (state.selected_search + 1).min(state.current_results.len() - 1);
                        state.start_timer();
                    }
                }
                0x09 => {
                    if state.query.trim().is_empty() {
                        state.active_category = Some(match state.active_category {
                            Some(i) => (i + 1) % 5,
                            None => 0,
                        });
                        state.rebuild_lists();
                        state.start_timer();
                    }
                }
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
    fn default() -> Self {
        Self::new()
    }
}

impl SearchHubOverlay {
    pub fn new() -> Self {
        Self {
            inner: Box::new(HubInner::new()),
        }
    }

    fn ensure_window(&mut self) -> bool {
        if !self.inner.hwnd.0.is_null() {
            return true;
        }
        let cls = to_wide("WallpaperEngine1SearchHub");
        let title = to_wide("Wallpaper Engine 1.0 Search Hub");
        let hinst = unsafe {
            GetModuleHandleW(PCWSTR::null())
                .map(|m| HINSTANCE(m.0))
                .unwrap_or_default()
        };
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(hub_wndproc),
            hInstance: hinst,
            hCursor: unsafe { LoadCursorW(None, IDC_ARROW).unwrap_or_default() },
            lpszClassName: PCWSTR(cls.as_ptr()),
            ..Default::default()
        };
        unsafe {
            let _ = RegisterClassExW(&wc);
        }
        let Ok(hwnd) = (unsafe {
            CreateWindowExW(
                WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW,
                PCWSTR(cls.as_ptr()),
                PCWSTR(title.as_ptr()),
                WS_POPUP,
                100,
                100,
                740,
                320,
                None,
                None,
                Some(hinst),
                None,
            )
        }) else {
            return false;
        };
        let raw_ptr: *mut HubInner = &mut *self.inner;
        unsafe {
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, raw_ptr as isize);
        }
        self.inner.hwnd = hwnd;
        true
    }

    pub fn toggle(&mut self) {
        if !self.ensure_window() {
            return;
        }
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

Write-Host "[3/7] Creating macOS Liquid Glass Floating Dock with Parabolic Magnification (mac_dock.rs)..." -ForegroundColor Cyan
$macDockRs = @'
//! macOS-style Liquid Glass Floating Dock with Parabolic Hover Magnification,
//! adjustable expansion scale (mouse wheel / right-click / Preferences),
//! live running-app switching, spring launch bounce, and 0% idle CPU sleep.

use crate::app_icons::IconAtlas;
use crate::d2d_shared;
use crate::search_hub::{data_dir, load_theme, windows_accent_rgb, THEME_MICA, THEME_NITRO};
use crate::shell_icons::shell_open;
use crate::strings::to_wide;
use std::collections::HashSet;
use std::ffi::c_void;
use std::path::Path;
use std::time::Instant;
use windows::core::{PCWSTR, PWSTR};
use windows::Win32::Foundation::{
    BOOL, CloseHandle, COLORREF, HINSTANCE, HWND, LPARAM, LRESULT, POINT, RECT, SIZE, WPARAM,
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
    MONITOR_DEFAULTTONEAREST, MonitorFromPoint, SelectObject,
};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Threading::{
    OpenProcess, QueryFullProcessImageNameW, PROCESS_NAME_WIN32, PROCESS_QUERY_LIMITED_INFORMATION,
};
use windows::Win32::UI::HiDpi::GetDpiForWindow;
use windows::Win32::UI::Input::KeyboardAndMouse::{TME_LEAVE, TRACKMOUSEEVENT, TrackMouseEvent};
use windows::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DefWindowProcW, DestroyWindow, EnumWindows, FindWindowW, GetAncestor,
    GetClassNameW, GetCursorPos, GetForegroundWindow, GetWindowLongPtrW, GetWindowLongW,
    GetWindowTextLengthW, GetWindowTextW, GetWindowThreadProcessId, GA_ROOTOWNER, GWL_EXSTYLE,
    GWLP_USERDATA, IDC_ARROW, IsIconic, IsWindowVisible, IsZoomed, KillTimer, LoadCursorW,
    PostMessageW, RegisterClassExW, SetForegroundWindow, SetTimer, SetWindowLongPtrW, ShowWindow,
    SW_HIDE, SW_MINIMIZE, SW_RESTORE, SW_SHOWNOACTIVATE, ULW_ALPHA, UpdateLayeredWindow,
    WM_ERASEBKGND, WM_LBUTTONDOWN, WM_LBUTTONUP, WM_MOUSEMOVE, WM_MOUSEWHEEL, WM_RBUTTONUP,
    WM_TIMER, WNDCLASSEXW, WS_EX_LAYERED, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_EX_TOPMOST,
    WS_POPUP,
};
use windows_numerics::{Matrix3x2, Vector2};

const WM_MOUSELEAVE_CODE: u32 = 0x02A3;
const WM_DOCK_RELOAD: u32 = 0x8001;
const TIMER_ANIM: usize = 81;
const TIMER_POLL: usize = 82;

const CANVAS_W: f32 = 1120.0;
const CANVAS_H: f32 = 150.0;
const BASE_ICON: f32 = 44.0;
const ICON_GAP: f32 = 10.0;
const DOCK_PAD_X: f32 = 16.0;
const DOCK_H: f32 = 62.0;

// -------------------- Config Persistence --------------------

#[derive(Clone, Copy)]
pub struct DockConfig {
    pub enabled: bool,
    pub zoom: f32,
    pub auto_hide: bool,
}

impl Default for DockConfig {
    fn default() -> Self {
        Self {
            enabled: true,
            zoom: 1.55,
            auto_hide: true,
        }
    }
}

pub fn load_dock_config() -> DockConfig {
    let mut cfg = DockConfig::default();
    let Some(dir) = data_dir() else { return cfg };
    let Ok(text) = std::fs::read_to_string(dir.join("dock.json")) else {
        return cfg;
    };
    for line in text.lines() {
        if let Some((k, v)) = line.split_once('=') {
            match k.trim() {
                "enabled" => cfg.enabled = v.trim() != "0",
                "auto_hide" => cfg.auto_hide = v.trim() != "0",
                "zoom" => {
                    if let Ok(z) = v.trim().parse::<f32>() {
                        cfg.zoom = z.clamp(1.0, 2.05);
                    }
                }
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
        cfg.zoom.clamp(1.0, 2.05),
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
    fn at(v: f32) -> Self {
        Self {
            value: v,
            vel: 0.0,
            target: v,
        }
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

// -------------------- Dock Items & Live Window Discovery --------------------

#[derive(Clone)]
enum DockAction {
    App {
        target: String,
        match_exe: String,
        hwnd: Option<HWND>,
    },
    Running {
        hwnd: HWND,
        exe_path: String,
    },
    SearchHub,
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
            action: DockAction::App {
                target: target.into(),
                match_exe: match_exe.to_ascii_lowercase(),
                hwnd: None,
            },
            running: false,
            focused: false,
            scale: Spring::at(1.0),
            bounce: Spring::at(0.0),
        }
    }

    fn is_divider(&self) -> bool {
        matches!(self.action, DockAction::Divider)
    }
}

struct RunningWin {
    hwnd: HWND,
    title: String,
    exe_path: String,
    exe_name: String,
    focused: bool,
}

fn process_exe_path(pid: u32) -> Option<String> {
    let h = unsafe { OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) }.ok()?;
    let mut buf = vec![0u16; 512];
    let mut len = buf.len() as u32;
    let ok = unsafe {
        QueryFullProcessImageNameW(h, PROCESS_NAME_WIN32, PWSTR(buf.as_mut_ptr()), &mut len)
    }
    .is_ok();
    unsafe {
        let _ = CloseHandle(h);
    }
    if !ok || len == 0 {
        return None;
    }
    Some(String::from_utf16_lossy(&buf[..len as usize]))
}

struct EnumCtx {
    own_pid: u32,
    fg: HWND,
    out: Vec<RunningWin>,
}

unsafe extern "system" fn enum_windows_cb(hwnd: HWND, lparam: LPARAM) -> BOOL {
    let ctx = &mut *(lparam.0 as *mut EnumCtx);
    if !IsWindowVisible(hwnd).as_bool() {
        return BOOL(1);
    }
    let ex = GetWindowLongW(hwnd, GWL_EXSTYLE) as u32;
    if (ex & WS_EX_TOOLWINDOW.0) != 0 {
        return BOOL(1);
    }
    if GetAncestor(hwnd, GA_ROOTOWNER) != hwnd {
        return BOOL(1);
    }
    let mut cloaked: u32 = 0;
    if DwmGetWindowAttribute(
        hwnd,
        DWMWA_CLOAKED,
        (&mut cloaked as *mut u32).cast(),
        std::mem::size_of::<u32>() as u32,
    )
    .is_ok()
        && cloaked != 0
    {
        return BOOL(1);
    }
    let tlen = GetWindowTextLengthW(hwnd);
    if tlen <= 0 {
        return BOOL(1);
    }
    let mut pid: u32 = 0;
    let _ = GetWindowThreadProcessId(hwnd, Some(&mut pid));
    if pid == 0 || pid == ctx.own_pid {
        return BOOL(1);
    }
    let mut cls_buf = [0u16; 64];
    let clen = GetClassNameW(hwnd, &mut cls_buf) as usize;
    let cls = String::from_utf16_lossy(&cls_buf[..clen]);
    if matches!(
        cls.as_str(),
        "Progman" | "WorkerW" | "Shell_TrayWnd" | "Windows.UI.Core.CoreWindow" | "ApplicationFrameWindow"
    ) && cls != "ApplicationFrameWindow"
    {
        return BOOL(1);
    }
    let mut tbuf = vec![0u16; (tlen + 1) as usize];
    let got = GetWindowTextW(hwnd, &mut tbuf) as usize;
    let title = String::from_utf16_lossy(&tbuf[..got]).trim().to_string();
    if title.is_empty() || title == "Program Manager" {
        return BOOL(1);
    }
    let Some(exe_path) = process_exe_path(pid) else {
        return BOOL(1);
    };
    let exe_name = Path::new(&exe_path)
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    if matches!(
        exe_name.as_str(),
        "textinputhost.exe"
            | "searchhost.exe"
            | "startmenuexperiencehost.exe"
            | "shellexperiencehost.exe"
            | "lockapp.exe"
            | "wallpaperengine1.runtime.exe"
            | "applicationframehost.exe"
    ) {
        return BOOL(1);
    }
    ctx.out.push(RunningWin {
        hwnd,
        title,
        exe_path,
        exe_name,
        focused: hwnd == ctx.fg,
    });
    BOOL(1)
}

fn foreground_is_maximized(own_hwnd: HWND) -> bool {
    unsafe {
        let fg = GetForegroundWindow();
        if fg.0.is_null() || fg == own_hwnd {
            return false;
        }
        let mut cls_buf = [0u16; 64];
        let clen = GetClassNameW(fg, &mut cls_buf) as usize;
        let cls = String::from_utf16_lossy(&cls_buf[..clen]);
        if matches!(
            cls.as_str(),
            "Progman" | "WorkerW" | "Shell_TrayWnd" | "WallpaperEngine1SearchHub"
        ) {
            return false;
        }
        IsZoomed(fg).as_bool()
    }
}

// -------------------- Dock State --------------------

struct DockInner {
    hwnd: HWND,
    cfg: DockConfig,
    theme: u8,
    mica_accent: u32,
    dpi: u32,
    items: Vec<DockItem>,
    icons: IconAtlas,
    hovering: bool,
    mouse_x: f32,
    mouse_y: f32,
    hovered_idx: Option<usize>,
    reveal: Spring,
    label_alpha: Spring,
    toast_text: String,
    toast_until: Option<Instant>,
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
            items: Vec::new(),
            icons: IconAtlas::new(),
            hovering: false,
            mouse_x: -1000.0,
            mouse_y: -1000.0,
            hovered_idx: None,
            reveal: Spring::at(1.0),
            label_alpha: Spring::at(0.0),
            toast_text: String::new(),
            toast_until: None,
            last_tick: Instant::now(),
            anim_on: false,
            mem_dc: HDC::default(),
            hbmp: HBITMAP::default(),
            dib_w: 0,
            dib_h: 0,
            win_x: 0,
            win_y: 0,
            item_rects: Vec::with_capacity(20),
        };
        s.rebuild_items();
        s
    }

    fn base_pinned() -> Vec<DockItem> {
        vec![
            DockItem::pinned(
                "Blender 5.3",
                r"shell:AppsFolder\{6D809377-6AF0-444B-8957-A3773F02200E}\Blender Foundation\Blender 5.3\blender-launcher.exe",
                "blender.exe",
            ),
            DockItem::pinned(
                "Steam",
                r"shell:AppsFolder\{7C5A40EF-A0FB-4BFC-874A-C0F2E0B9FA8E}\Steam\Steam.exe",
                "steam.exe",
            ),
            DockItem::pinned(
                "Discord",
                r"shell:AppsFolder\com.squirrel.Discord.Discord",
                "discord.exe",
            ),
            DockItem::pinned(
                "WhatsApp",
                r"shell:AppsFolder\5319275A.WhatsAppDesktop_cv1g1gvanyjgm!App",
                "whatsapp.exe",
            ),
            DockItem::pinned("Chrome", r"shell:AppsFolder\Chrome", "chrome.exe"),
            DockItem::pinned("Gemini", r"shell:AppsFolder\com.google.gemini.windows", "gemini.exe"),
            DockItem::pinned(
                "NitroSense",
                r"shell:AppsFolder\ULICTekInc.NitroSenseforNotebook_nt9dgb7efx6bt!NitroSense",
                "nitrosense.exe",
            ),
            DockItem::pinned("File Explorer", "explorer.exe", "explorer.exe"),
        ]
    }

    fn rebuild_items(&mut self) {
        let mut ctx = EnumCtx {
            own_pid: std::process::id(),
            fg: unsafe { GetForegroundWindow() },
            out: Vec::new(),
        };
        unsafe {
            let _ = EnumWindows(Some(enum_windows_cb), LPARAM((&mut ctx as *mut EnumCtx) as isize));
        }

        // Preserve existing spring values by icon_path/name so icons never jump on refresh
        let old_items = std::mem::take(&mut self.items);
        let find_springs = |key: &str| -> (Spring, Spring) {
            old_items
                .iter()
                .find(|it| it.icon_path == key || it.name == key)
                .map(|it| (it.scale, it.bounce))
                .unwrap_or((Spring::at(1.0), Spring::at(0.0)))
        };

        let mut list = Self::base_pinned();
        let mut matched_exes = HashSet::new();

        for item in &mut list {
            let (sc, bn) = find_springs(&item.icon_path);
            item.scale = sc;
            item.bounce = bn;
            if let DockAction::App { match_exe, hwnd, .. } = &mut item.action {
                if let Some(rw) = ctx.out.iter().find(|w| w.exe_name == *match_exe) {
                    item.running = true;
                    item.focused = rw.focused;
                    *hwnd = Some(rw.hwnd);
                    matched_exes.insert(rw.exe_name.clone());
                }
            }
        }

        // Collect extra live running apps (up to 6)
        let mut extras: Vec<DockItem> = Vec::new();
        let mut seen_extra = HashSet::new();
        for rw in ctx.out {
            if matched_exes.contains(&rw.exe_name) || !seen_extra.insert(rw.exe_name.clone()) {
                continue;
            }
            if extras.len() >= 6 {
                break;
            }
            let display = Path::new(&rw.exe_path)
                .file_stem()
                .and_then(|s| s.to_str())
                .unwrap_or(&rw.title)
                .to_string();
            let clean_name = if display.eq_ignore_ascii_case("code") {
                "VS Code".into()
            } else if display.eq_ignore_ascii_case("windowsterminal") {
                "Terminal".into()
            } else if display.eq_ignore_ascii_case("wallpaperengine1") {
                "Wallpaper Engine".into()
            } else {
                display
            };
            let (sc, bn) = find_springs(&rw.exe_path);
            extras.push(DockItem {
                name: clean_name,
                icon_path: rw.exe_path.clone(),
                action: DockAction::Running {
                    hwnd: rw.hwnd,
                    exe_path: rw.exe_path,
                },
                running: true,
                focused: rw.focused,
                scale: sc,
                bounce: bn,
            });
        }

        if !extras.is_empty() {
            list.push(DockItem {
                name: String::new(),
                icon_path: String::new(),
                action: DockAction::Divider,
                running: false,
                focused: false,
                scale: Spring::at(1.0),
                bounce: Spring::at(0.0),
            });
            list.extend(extras);
        }

        // Divider + Search Hub orb on right end
        list.push(DockItem {
            name: String::new(),
            icon_path: String::new(),
            action: DockAction::Divider,
            running: false,
            focused: false,
            scale: Spring::at(1.0),
            bounce: Spring::at(0.0),
        });
        let (sc, bn) = find_springs("Search Hub");
        list.push(DockItem {
            name: "Search Hub".into(),
            icon_path: String::new(),
            action: DockAction::SearchHub,
            running: false,
            focused: false,
            scale: sc,
            bounce: bn,
        });

        self.items = list;
    }

    fn position_window(&mut self) {
        self.dpi = unsafe { GetDpiForWindow(self.hwnd) }.max(96);
        let scale = self.dpi as f32 / 96.0;
        let mut cur = POINT::default();
        let _ = unsafe { GetCursorPos(&mut cur) };
        let hmon = unsafe { MonitorFromPoint(cur, MONITOR_DEFAULTTONEAREST) };
        let mut mi = MONITORINFO {
            cbSize: std::mem::size_of::<MONITORINFO>() as u32,
            ..Default::default()
        };
        let _ = unsafe { GetMonitorInfoW(hmon, &mut mi) };
        let mon_w = mi.rcMonitor.right - mi.rcMonitor.left;
        let px_w = (CANVAS_W * scale).round() as i32;
        let px_h = (CANVAS_H * scale).round() as i32;
        let base_bottom = if mi.rcWork.bottom < mi.rcMonitor.bottom {
            mi.rcWork.bottom - (4.0 * scale).round() as i32
        } else {
            mi.rcMonitor.bottom - (6.0 * scale).round() as i32
        };
        self.win_x = mi.rcMonitor.left + (mon_w - px_w) / 2;
        self.win_y = base_bottom - px_h;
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
        if self.dib_w == w && self.dib_h == h && !self.mem_dc.0.is_null() && !self.hbmp.0.is_null() {
            return true;
        }
        self.free_dib();
        let dc = unsafe { CreateCompatibleDC(None) };
        if dc.0.is_null() {
            return false;
        }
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
        let Ok(hbmp) =
            (unsafe { CreateDIBSection(Some(dc), &bmi, DIB_RGB_COLORS, &mut bits, None, 0) })
        else {
            unsafe {
                let _ = DeleteDC(dc);
            }
            return false;
        };
        unsafe {
            let _ = SelectObject(dc, HGDIOBJ(hbmp.0));
        }
        self.mem_dc = dc;
        self.hbmp = hbmp;
        self.dib_w = w;
        self.dib_h = h;
        true
    }

    fn start_anim(&mut self) {
        if !self.anim_on && !self.hwnd.0.is_null() {
            self.last_tick = Instant::now();
            unsafe {
                let _ = SetTimer(Some(self.hwnd), TIMER_ANIM, 10, None);
            }
            self.anim_on = true;
        }
    }

    fn stop_anim(&mut self) {
        if self.anim_on && !self.hwnd.0.is_null() {
            unsafe {
                let _ = KillTimer(Some(self.hwnd), TIMER_ANIM);
            }
            self.anim_on = false;
        }
    }

    fn reload_config(&mut self) {
        self.cfg = load_dock_config();
        self.theme = load_theme();
        self.mica_accent = windows_accent_rgb();
        if !self.cfg.enabled {
            self.stop_anim();
            unsafe {
                let _ = ShowWindow(self.hwnd, SW_HIDE);
            }
            self.free_dib();
        } else {
            self.position_window();
            self.rebuild_items();
            unsafe {
                let _ = ShowWindow(self.hwnd, SW_SHOWNOACTIVATE);
            }
            self.start_anim();
        }
    }

    fn show_toast(&mut self, msg: String) {
        self.toast_text = msg;
        self.toast_until = Some(Instant::now() + std::time::Duration::from_millis(1400));
        self.start_anim();
    }

    fn poll_housekeeping(&mut self) {
        if !self.cfg.enabled {
            return;
        }
        let new_theme = load_theme();
        let new_cfg = load_dock_config();
        let mut dirty = false;
        if new_theme != self.theme || (new_cfg.zoom - self.cfg.zoom).abs() > 0.01 || new_cfg.enabled != self.cfg.enabled {
            self.reload_config();
            return;
        }
        if !self.hovering {
            self.rebuild_items();
            let want_reveal = if self.cfg.auto_hide && foreground_is_maximized(self.hwnd) {
                0.0
            } else {
                1.0
            };
            if (self.reveal.target - want_reveal).abs() > 0.01 {
                self.reveal.target = want_reveal;
                dirty = true;
            } else {
                dirty = true;
            }
        }
        if dirty {
            self.start_anim();
        }
    }

    fn tick_anim(&mut self) {
        if !self.cfg.enabled {
            self.stop_anim();
            return;
        }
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

        // Compute parabolic hover magnification targets from base layout
        let mut base_w = DOCK_PAD_X * 2.0;
        for (idx, it) in self.items.iter().enumerate() {
            if idx > 0 {
                base_w += ICON_GAP;
            }
            base_w += if it.is_divider() { 6.0 } else { BASE_ICON };
        }
        let start_x = (CANVAS_W - base_w) * 0.5 + DOCK_PAD_X;
        let mut cursor_x = start_x;
        let radius = 128.0_f32;
        let max_zoom = self.cfg.zoom.clamp(1.0, 2.05);

        for it in &mut self.items {
            let w = if it.is_divider() { 6.0 } else { BASE_ICON };
            let center = cursor_x + w * 0.5;
            if self.hovering && !it.is_divider() && self.reveal.value > 0.45 {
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

        self.label_alpha.target = if self.hovering && self.hovered_idx.is_some() && self.reveal.value > 0.7 {
            1.0
        } else {
            0.0
        };

        let mut moving = false;
        moving |= self.reveal.step(dt, 340.0, 28.0);
        moving |= self.label_alpha.step(dt, 460.0, 30.0);
        for it in &mut self.items {
            moving |= it.scale.step(dt, 460.0, 29.0);
            moving |= it.bounce.step(dt, 360.0, 16.0);
        }

        if let Some(until) = self.toast_until {
            if now >= until {
                self.toast_until = None;
                self.toast_text.clear();
            } else {
                moving = true;
            }
        }

        self.render();
        if !moving {
            self.stop_anim();
        }
    }

    fn render(&mut self) {
        let Some((_, dwrite, target, brush, gen)) = d2d_shared::acquire() else {
            return;
        };
        let scale = self.dpi as f32 / 96.0;
        let px_w = (CANVAS_W * scale).round() as i32;
        let px_h = (CANVAS_H * scale).round() as i32;
        if !self.ensure_dib(px_w, px_h) {
            return;
        }
        let bind_rect = RECT {
            left: 0,
            top: 0,
            right: px_w,
            bottom: px_h,
        };
        if unsafe { target.BindDC(self.mem_dc, &bind_rect) }.is_err() {
            d2d_shared::invalidate_target();
            return;
        }

        let (glass_bg, accent, rim) = match self.theme {
            THEME_NITRO => (0x0E0A0C_u32, 0xE53935_u32, 0xFF6B66_u32),
            THEME_MICA => (0x12161E_u32, self.mica_accent, self.mica_accent),
            _ => (0x0B0C0F_u32, 0xFFFFFF_u32, 0xFFFFFF_u32),
        };

        let rev = self.reveal.value.clamp(0.0, 1.0);
        self.item_rects.clear();

        unsafe {
            target.BeginDraw();
            target.SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
            target.SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE);
            target.SetTransform(&Matrix3x2 {
                M11: scale,
                M12: 0.0,
                M21: 0.0,
                M22: scale,
                M31: 0.0,
                M32: 0.0,
            });
            target.Clear(Some(&D2D1_COLOR_F {
                r: 0.0,
                g: 0.0,
                b: 0.0,
                a: 0.0,
            }));
        }

        // Hidden edge handle when auto-hidden behind maximized windows (0% CPU hover trigger)
        if rev < 0.08 {
            let cushion = D2D_RECT_F {
                left: CANVAS_W * 0.5 - 150.0,
                top: CANVAS_H - 18.0,
                right: CANVAS_W * 0.5 + 150.0,
                bottom: CANVAS_H,
            };
            fill_rr(&target, &brush, cushion, 9.0, glass_bg, 0.02);
            let pill = D2D_RECT_F {
                left: CANVAS_W * 0.5 - 64.0,
                top: CANVAS_H - 7.0,
                right: CANVAS_W * 0.5 + 64.0,
                bottom: CANVAS_H - 2.0,
            };
            fill_rr(&target, &brush, pill, 2.5, rim, 0.42);
        } else {
            // Dynamic Liquid Glass capsule width breathing smoothly with magnified icons
            let mut total_w = DOCK_PAD_X * 2.0;
            for (idx, it) in self.items.iter().enumerate() {
                if idx > 0 {
                    total_w += ICON_GAP;
                }
                total_w += if it.is_divider() {
                    6.0
                } else {
                    BASE_ICON * it.scale.value
                };
            }
            let total_w = total_w.min(CANVAS_W - 24.0);
            let slide_y = (1.0 - rev) * 76.0;
            let dock_bottom = CANVAS_H - 8.0 + slide_y;
            let dock_top = dock_bottom - DOCK_H;
            let dock_left = (CANVAS_W - total_w) * 0.5;
            let dock_right = dock_left + total_w;

            let dock_r = D2D_RECT_F {
                left: dock_left,
                top: dock_top,
                right: dock_right,
                bottom: dock_bottom,
            };
            // Grounded shadow + Liquid Glass body + crisp optical rim
            fill_rr(
                &target,
                &brush,
                D2D_RECT_F {
                    left: dock_r.left + 2.0,
                    top: dock_r.top + 4.0,
                    right: dock_r.right - 2.0,
                    bottom: dock_r.bottom + 5.0,
                },
                22.0,
                0x000000,
                0.42 * rev,
            );
            fill_rr(&target, &brush, dock_r, 22.0, glass_bg, 0.80 * rev);
            // Subtle inner top frost band for Liquid Glass depth
            fill_rr(
                &target,
                &brush,
                D2D_RECT_F {
                    left: dock_r.left + 2.0,
                    top: dock_r.top + 1.5,
                    right: dock_r.right - 2.0,
                    bottom: dock_r.top + 22.0,
                },
                18.0,
                rim,
                0.055 * rev,
            );
            stroke_rr(&target, &brush, dock_r, 22.0, rim, 0.24 * rev, 1.1);

            // Cursor-tracked top specular highlight along the glass rim
            let sheen_cx = if self.hovering {
                self.mouse_x.clamp(dock_r.left + 32.0, dock_r.right - 32.0)
            } else {
                CANVAS_W * 0.5
            };
            set_brush(&brush, accent, (if self.hovering { 0.55 } else { 0.28 }) * rev);
            unsafe {
                target.DrawLine(
                    Vector2 { X: (sheen_cx - 64.0).max(dock_r.left + 20.0), Y: dock_r.top + 1.0 },
                    Vector2 { X: (sheen_cx + 64.0).min(dock_r.right - 20.0), Y: dock_r.top + 1.0 },
                    &brush,
                    1.3,
                    None,
                );
            }

            // Draw dock icons with parabolic upward lift & launch bounce
            let mut x = dock_left + DOCK_PAD_X;
            let icon_baseline = dock_bottom - 12.0;
            let mut hovered_label: Option<(String, f32, f32)> = None;

            let item_count = self.items.len();
            for i in 0..item_count {
                let is_div = self.items[i].is_divider();
                if is_div {
                    let dx = x + 3.0;
                    set_brush(&brush, rim, 0.20 * rev);
                    unsafe {
                        target.DrawLine(
                            Vector2 { X: dx, Y: dock_top + 13.0 },
                            Vector2 { X: dx, Y: dock_bottom - 13.0 },
                            &brush,
                            1.0,
                            None,
                        );
                    }
                    x += 6.0 + ICON_GAP;
                    continue;
                }

                let sc = self.items[i].scale.value;
                let bounce_y = self.items[i].bounce.value.max(0.0);
                let sz = BASE_ICON * sc;
                let left = x;
                let right = x + sz;
                let bottom = icon_baseline - (sc - 1.0) * 14.0 - bounce_y;
                let top = bottom - sz;
                let ir = D2D_RECT_F {
                    left,
                    top,
                    right,
                    bottom,
                };
                self.item_rects.push((
                    i,
                    D2D_RECT_F {
                        left: left - 3.0,
                        top: top - 6.0,
                        right: right + 3.0,
                        bottom: dock_bottom + 2.0,
                    },
                ));

                // Soft shadow beneath magnified icon
                fill_rr(
                    &target,
                    &brush,
                    D2D_RECT_F {
                        left: ir.left + 3.0,
                        top: ir.bottom - 5.0,
                        right: ir.right - 3.0,
                        bottom: ir.bottom + 3.0,
                    },
                    6.0,
                    0x000000,
                    (0.25 + 0.18 * (sc - 1.0).min(1.0)) * rev,
                );

                let is_search = matches!(self.items[i].action, DockAction::SearchHub);
                if is_search {
                    fill_rr(&target, &brush, ir, sz * 0.34, 0x1E222B, 0.95 * rev);
                    stroke_rr(&target, &brush, ir, sz * 0.34, accent, 0.55 * rev, 1.2);
                    let cx = (ir.left + ir.right) * 0.5;
                    let cy = (ir.top + ir.bottom) * 0.5;
                    let r = sz * 0.18;
                    set_brush(&brush, 0xFFFFFF, rev);
                    unsafe {
                        target.DrawEllipse(
                            &D2D1_ELLIPSE {
                                point: Vector2 { X: cx - r * 0.25, Y: cy - r * 0.25 },
                                radiusX: r,
                                radiusY: r,
                            },
                            &brush,
                            1.8,
                            None,
                        );
                        target.DrawLine(
                            Vector2 { X: cx + r * 0.45, Y: cy + r * 0.45 },
                            Vector2 { X: cx + r * 1.15, Y: cy + r * 1.15 },
                            &brush,
                            2.0,
                            None,
                        );
                    }
                } else {
                    let icon_path = self.items[i].icon_path.clone();
                    if let Some(bmp) = self.icons.get(&target, gen, &icon_path, 96) {
                        unsafe {
                            target.DrawBitmap(
                                &bmp,
                                Some(&ir),
                                rev,
                                D2D1_BITMAP_INTERPOLATION_MODE_LINEAR,
                                None,
                            );
                        }
                    } else {
                        fill_rr(&target, &brush, ir, sz * 0.26, 0x262A34, 0.92 * rev);
                        stroke_rr(&target, &brush, ir, sz * 0.26, rim, 0.32 * rev, 1.0);
                        let code: String = self.items[i].name.chars().take(2).collect();
                        draw_text(&target, &dwrite, &brush, &code, ir, 13.0, 0xFFFFFF, rev);
                    }
                }

                // Active / running indicator dot beneath icon
                if self.items[i].running {
                    let cx = (left + right) * 0.5;
                    let dot_w = if self.items[i].focused { 12.0 } else { 4.5 };
                    let dot_r = D2D_RECT_F {
                        left: cx - dot_w * 0.5,
                        top: dock_bottom - 6.5,
                        right: cx + dot_w * 0.5,
                        bottom: dock_bottom - 3.0,
                    };
                    fill_rr(
                        &target,
                        &brush,
                        dot_r,
                        2.0,
                        if self.items[i].focused { accent } else { 0xD0D5DD },
                        (if self.items[i].focused { 0.95 } else { 0.65 }) * rev,
                    );
                }

                if self.hovered_idx == Some(i) {
                    hovered_label = Some((self.items[i].name.clone(), (left + right) * 0.5, top - 10.0));
                }

                x += sz + ICON_GAP;
            }

            // Floating frosted tooltip above hovered icon
            let la = self.label_alpha.value.clamp(0.0, 1.0) * rev;
            if let Some((text, cx, bottom_y)) = hovered_label {
                if la > 0.04 && !text.is_empty() {
                    let pill_w = (text.len() as f32 * 7.6 + 24.0).clamp(64.0, 190.0);
                    let pill_h = 25.0;
                    let lift = (1.0 - la) * 5.0;
                    let pr = D2D_RECT_F {
                        left: (cx - pill_w * 0.5).clamp(8.0, CANVAS_W - pill_w - 8.0),
                        top: (bottom_y - pill_h + lift).max(4.0),
                        right: (cx + pill_w * 0.5).clamp(pill_w + 8.0, CANVAS_W - 8.0),
                        bottom: (bottom_y + lift).max(29.0),
                    };
                    fill_rr(&target, &brush, pr, 12.5, glass_bg, 0.92 * la);
                    stroke_rr(&target, &brush, pr, 12.5, rim, 0.25 * la, 1.0);
                    draw_text(&target, &dwrite, &brush, &text, pr, 11.5, 0xF5F6F8, la);
                }
            }

            // Zoom adjustment toast pill
            if !self.toast_text.is_empty() {
                let tw = 168.0;
                let tr = D2D_RECT_F {
                    left: CANVAS_W * 0.5 - tw * 0.5,
                    top: 6.0,
                    right: CANVAS_W * 0.5 + tw * 0.5,
                    bottom: 32.0,
                };
                fill_rr(&target, &brush, tr, 13.0, glass_bg, 0.94);
                stroke_rr(&target, &brush, tr, 13.0, accent, 0.55, 1.1);
                draw_text(&target, &dwrite, &brush, &self.toast_text, tr, 11.5, 0xFFFFFF, 1.0);
            }
        }

        if unsafe { target.EndDraw(None, None) }.is_err() {
            d2d_shared::invalidate_target();
            return;
        }

        let pt_dst = POINT {
            x: self.win_x,
            y: self.win_y,
        };
        let sz = SIZE { cx: px_w, cy: px_h };
        let pt_src = POINT { x: 0, y: 0 };
        let blend = BLENDFUNCTION {
            BlendOp: 0,
            BlendFlags: 0,
            SourceConstantAlpha: 255,
            AlphaFormat: 1,
        };
        let _ = unsafe {
            UpdateLayeredWindow(
                self.hwnd,
                None,
                Some(&pt_dst),
                Some(&sz),
                Some(self.mem_dc),
                Some(&pt_src),
                COLORREF(0),
                Some(&blend),
                ULW_ALPHA,
            )
        };
    }

    fn hit_icon(&self, x: f32, y: f32) -> Option<usize> {
        for &(idx, r) in &self.item_rects {
            if x >= r.left && x <= r.right && y >= r.top && y <= r.bottom {
                return Some(idx);
            }
        }
        None
    }

    fn on_mouse_move(&mut self, x: f32, y: f32) {
        let mut track = TRACKMOUSEEVENT {
            cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32,
            dwFlags: TME_LEAVE,
            hwndTrack: self.hwnd,
            dwHoverTime: 0,
        };
        unsafe {
            let _ = TrackMouseEvent(&mut track);
        }
        self.hovering = true;
        self.mouse_x = x;
        self.mouse_y = y;
        self.hovered_idx = self.hit_icon(x, y);
        self.start_anim();
    }

    fn on_mouse_leave(&mut self) {
        self.hovering = false;
        self.hovered_idx = None;
        self.start_anim();
    }

    fn on_click(&mut self, x: f32, y: f32) {
        let Some(idx) = self.hit_icon(x, y) else { return };
        if let Some(it) = self.items.get_mut(idx) {
            it.bounce.vel = 260.0;
        }
        let action = self.items.get(idx).map(|i| i.action.clone());
        match action {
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
            Some(DockAction::Running { hwnd, .. }) => focus_or_toggle_window(hwnd),
            Some(DockAction::App { target, hwnd, .. }) => {
                if let Some(hw) = hwnd {
                    focus_or_toggle_window(hw);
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
        let step = if delta > 0 { 0.10 } else { -0.10 };
        self.cfg.zoom = (self.cfg.zoom + step).clamp(1.0, 2.0);
        save_dock_config(&self.cfg);
        self.show_toast(format!("Dock Zoom {:.1}\u{00D7}", self.cfg.zoom));
    }

    fn on_right_click(&mut self) {
        self.cfg.zoom = if self.cfg.zoom < 1.25 {
            1.35
        } else if self.cfg.zoom < 1.50 {
            1.60
        } else if self.cfg.zoom < 1.85 {
            1.95
        } else {
            1.00
        };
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

fn set_brush(brush: &ID2D1SolidColorBrush, rgb: u32, alpha: f32) {
    let color = D2D1_COLOR_F {
        r: ((rgb >> 16) & 0xFF) as f32 / 255.0,
        g: ((rgb >> 8) & 0xFF) as f32 / 255.0,
        b: (rgb & 0xFF) as f32 / 255.0,
        a: alpha.clamp(0.0, 1.0),
    };
    unsafe { brush.SetColor(&color) };
}

fn fill_rr(
    target: &ID2D1DCRenderTarget,
    brush: &ID2D1SolidColorBrush,
    rect: D2D_RECT_F,
    radius: f32,
    rgb: u32,
    alpha: f32,
) {
    set_brush(brush, rgb, alpha);
    let rr = D2D1_ROUNDED_RECT {
        rect,
        radiusX: radius,
        radiusY: radius,
    };
    unsafe { target.FillRoundedRectangle(&rr, brush) };
}

fn stroke_rr(
    target: &ID2D1DCRenderTarget,
    brush: &ID2D1SolidColorBrush,
    rect: D2D_RECT_F,
    radius: f32,
    rgb: u32,
    alpha: f32,
    width: f32,
) {
    set_brush(brush, rgb, alpha);
    let rr = D2D1_ROUNDED_RECT {
        rect,
        radiusX: radius,
        radiusY: radius,
    };
    unsafe { target.DrawRoundedRectangle(&rr, brush, width, None) };
}

fn draw_text(
    target: &ID2D1DCRenderTarget,
    dwrite: &IDWriteFactory,
    brush: &ID2D1SolidColorBrush,
    text: &str,
    rect: D2D_RECT_F,
    size: f32,
    rgb: u32,
    alpha: f32,
) {
    let font = to_wide("Segoe UI Variable Display");
    let locale = to_wide("en-us");
    let Ok(fmt): std::result::Result<IDWriteTextFormat, _> = (unsafe {
        dwrite.CreateTextFormat(
            PCWSTR(font.as_ptr()),
            None,
            DWRITE_FONT_WEIGHT_SEMI_BOLD,
            DWRITE_FONT_STYLE_NORMAL,
            DWRITE_FONT_STRETCH_NORMAL,
            size,
            PCWSTR(locale.as_ptr()),
        )
    }) else {
        return;
    };
    unsafe {
        let _ = fmt.SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
        let _ = fmt.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
        let _ = fmt.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
        let trim = DWRITE_TRIMMING {
            granularity: DWRITE_TRIMMING_GRANULARITY_CHARACTER,
            delimiter: 0,
            delimiterCount: 0,
        };
        let _ = fmt.SetTrimming(&trim, None);
    }
    set_brush(brush, rgb, alpha);
    let wide: Vec<u16> = text.encode_utf16().collect();
    unsafe {
        target.DrawText(
            &wide,
            &fmt,
            &rect,
            brush,
            D2D1_DRAW_TEXT_OPTIONS_CLIP,
            DWRITE_MEASURING_MODE_NATURAL,
        );
    }
}

unsafe extern "system" fn dock_wndproc(
    hwnd: HWND,
    msg: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    let ptr = GetWindowLongPtrW(hwnd, GWLP_USERDATA) as *mut DockInner;
    if ptr.is_null() {
        return DefWindowProcW(hwnd, msg, wparam, lparam);
    }
    let state = &mut *ptr;
    match msg {
        WM_ERASEBKGND => LRESULT(1),
        WM_DOCK_RELOAD => {
            state.reload_config();
            LRESULT(0)
        }
        WM_TIMER if wparam.0 == TIMER_ANIM => {
            state.tick_anim();
            LRESULT(0)
        }
        WM_TIMER if wparam.0 == TIMER_POLL => {
            state.poll_housekeeping();
            LRESULT(0)
        }
        WM_MOUSEMOVE => {
            let scale = state.dpi as f32 / 96.0;
            let x = (lparam.0 & 0xFFFF) as i16 as f32 / scale;
            let y = ((lparam.0 >> 16) & 0xFFFF) as i16 as f32 / scale;
            state.on_mouse_move(x, y);
            LRESULT(0)
        }
        WM_MOUSELEAVE_CODE => {
            state.on_mouse_leave();
            LRESULT(0)
        }
        WM_LBUTTONDOWN => LRESULT(0),
        WM_LBUTTONUP => {
            let scale = state.dpi as f32 / 96.0;
            let x = (lparam.0 & 0xFFFF) as i16 as f32 / scale;
            let y = ((lparam.0 >> 16) & 0xFFFF) as i16 as f32 / scale;
            state.on_click(x, y);
            LRESULT(0)
        }
        WM_RBUTTONUP => {
            state.on_right_click();
            LRESULT(0)
        }
        WM_MOUSEWHEEL => {
            let delta = ((wparam.0 >> 16) as u16) as i16;
            state.on_wheel(delta);
            LRESULT(0)
        }
        _ => DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

pub struct MacDockOverlay {
    inner: Box<DockInner>,
}

impl Default for MacDockOverlay {
    fn default() -> Self {
        Self::new()
    }
}

impl MacDockOverlay {
    pub fn new() -> Self {
        Self {
            inner: Box::new(DockInner::new()),
        }
    }

    pub fn start(&mut self) {
        if !self.inner.hwnd.0.is_null() {
            return;
        }
        let cls = to_wide("WallpaperEngine1MacDock");
        let title = to_wide("Wallpaper Engine 1.0 Liquid Dock");
        let hinst = unsafe {
            GetModuleHandleW(PCWSTR::null())
                .map(|m| HINSTANCE(m.0))
                .unwrap_or_default()
        };
        let wc = WNDCLASSEXW {
            cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
            lpfnWndProc: Some(dock_wndproc),
            hInstance: hinst,
            hCursor: unsafe { LoadCursorW(None, IDC_ARROW).unwrap_or_default() },
            lpszClassName: PCWSTR(cls.as_ptr()),
            ..Default::default()
        };
        unsafe {
            let _ = RegisterClassExW(&wc);
        }
        let Ok(hwnd) = (unsafe {
            CreateWindowExW(
                WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
                PCWSTR(cls.as_ptr()),
                PCWSTR(title.as_ptr()),
                WS_POPUP,
                0,
                0,
                1120,
                150,
                None,
                None,
                Some(hinst),
                None,
            )
        }) else {
            return;
        };
        let raw_ptr: *mut DockInner = &mut *self.inner;
        unsafe {
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, raw_ptr as isize);
            let _ = SetTimer(Some(hwnd), TIMER_POLL, 1500, None);
        }
        self.inner.hwnd = hwnd;
        self.inner.reload_config();
    }
}

impl Drop for MacDockOverlay {
    fn drop(&mut self) {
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

Write-Host "[4/7] Wiring app_icons & MacDockOverlay into litewall-win + runtime + Settings UI..." -ForegroundColor Cyan
PatchExact "crates\litewall-win\src\lib.rs" "pub mod coverage;" "pub mod app_icons;`r`npub mod coverage;"
PatchExact "crates\litewall-win\src\lib.rs" "pub mod mapping;" "pub mod mac_dock;`r`npub mod mapping;"

PatchExact "crates\litewall-runtime\src\controller.rs" "use litewall_win::search_hub::SearchHubOverlay;" "use litewall_win::mac_dock::MacDockOverlay;`r`nuse litewall_win::search_hub::SearchHubOverlay;"
PatchExact "crates\litewall-runtime\src\controller.rs" "    search_hub: SearchHubOverlay," "    search_hub: SearchHubOverlay,`r`n    mac_dock: MacDockOverlay,"
PatchExact "crates\litewall-runtime\src\controller.rs" "            search_hub: SearchHubOverlay::new()," "            search_hub: SearchHubOverlay::new(),`r`n            mac_dock: MacDockOverlay::new(),"
PatchExact "crates\litewall-runtime\src\controller.rs" '        let rad_path = self.directory.join("radial-wheel.json");' '        self.mac_dock.start();' + "`r`n" + '        let rad_path = self.directory.join("radial-wheel.json");'

# Add Dock On/Off + Dock Zoom controls into Preferences -> Appearance & Desktop
PatchExact "crates\litewall-ui\src\layout.rs" @"
        for idx in 0..3 {
            put(
                SOCIAL_BUTTON_BASE + idx,
                Pane::Right,
                rpad + idx as f32 * (theme_w + 8.0),
                286.0,
                theme_w,
                34.0,
            );
        }
        put(SOCIAL_BUTTON_BASE + 3, Pane::Right, rpad, 352.0, item_w, 36.0);
        put(SOCIAL_BUTTON_BASE + 4, Pane::Right, rpad + item_w + 10.0, 352.0, item_w, 36.0);
"@ @"
        for idx in 0..3 {
            put(
                SOCIAL_BUTTON_BASE + idx,
                Pane::Right,
                rpad + idx as f32 * (theme_w + 8.0),
                280.0,
                theme_w,
                30.0,
            );
        }
        put(SOCIAL_BUTTON_BASE + 5, Pane::Right, rpad, 332.0, item_w, 30.0);
        put(SOCIAL_BUTTON_BASE + 6, Pane::Right, rpad + item_w + 10.0, 332.0, item_w, 30.0);
        put(SOCIAL_BUTTON_BASE + 3, Pane::Right, rpad, 370.0, item_w, 30.0);
        put(SOCIAL_BUTTON_BASE + 4, Pane::Right, rpad + item_w + 10.0, 370.0, item_w, 30.0);
"@

PatchExact "crates\litewall-ui\src\render.rs" '        eyebrow(c, "CLEAN DESKTOP & SEARCH HUB", Rect::new(pad, 334.0, iw, 12.0));' '        eyebrow(c, "LIQUID DOCK & DESKTOP", Rect::new(pad, 316.0, iw, 12.0));'

PatchExact "crates\litewall-ui\src\app.rs" "    desktop_icons_hidden: bool," "    desktop_icons_hidden: bool,`r`n    dock_cfg: litewall_win::mac_dock::DockConfig,"
PatchExact "crates\litewall-ui\src\app.rs" "            desktop_icons_hidden: !litewall_win::desktop_icons::desktop_icons_visible()," "            desktop_icons_hidden: !litewall_win::desktop_icons::desktop_icons_visible(),`r`n            dock_cfg: litewall_win::mac_dock::load_dock_config(),"
PatchExact "crates\litewall-ui\src\app.rs" '        w_hub.name = "Open Glass Pill Search Hub (Ctrl+Shift+Space)".into();' @"
        w_hub.name = "Open Glass Pill Search Hub (Ctrl+Shift+Space)".into();
        let dock_lbl = if self.dock_cfg.enabled { "Liquid Dock: On" } else { "Liquid Dock: Off" };
        let w_dock = self.add(Kind::Button, dock_lbl, SOCIAL_BUTTON_BASE + 5);
        w_dock.name = "Toggle macOS Liquid Glass Dock".into();
        let zoom_lbl = format!("Dock Zoom: {:.1}x", self.dock_cfg.zoom);
        let w_zoom = self.add(Kind::Button, &zoom_lbl, SOCIAL_BUTTON_BASE + 6);
        w_zoom.name = "Adjust Dock Hover Magnification".into();
"@
PatchExact "crates\litewall-ui\src\app.rs" "|| (widget.id == SOCIAL_BUTTON_BASE + 3 && self.desktop_icons_hidden)" "|| (widget.id == SOCIAL_BUTTON_BASE + 3 && self.desktop_icons_hidden)`r`n                    || (widget.id == SOCIAL_BUTTON_BASE + 5 && self.dock_cfg.enabled)"
PatchExact "crates\litewall-ui\src\app.rs" "        if id == SOCIAL_BUTTON_BASE + 3 {" @"
        if id == SOCIAL_BUTTON_BASE + 5 {
            self.dock_cfg.enabled = !self.dock_cfg.enabled;
            litewall_win::mac_dock::save_dock_config(&self.dock_cfg);
            let lbl = if self.dock_cfg.enabled { "Liquid Dock: On" } else { "Liquid Dock: Off" };
            self.set(SOCIAL_BUTTON_BASE + 5, lbl);
            self.repaint();
            return true;
        }
        if id == SOCIAL_BUTTON_BASE + 6 {
            self.dock_cfg.zoom = if self.dock_cfg.zoom < 1.25 {
                1.35
            } else if self.dock_cfg.zoom < 1.50 {
                1.60
            } else if self.dock_cfg.zoom < 1.85 {
                1.95
            } else {
                1.00
            };
            litewall_win::mac_dock::save_dock_config(&self.dock_cfg);
            let lbl = format!("Dock Zoom: {:.1}x", self.dock_cfg.zoom);
            self.set(SOCIAL_BUTTON_BASE + 6, &lbl);
            self.repaint();
            return true;
        }
        if id == SOCIAL_BUTTON_BASE + 3 {
"@

Write-Host "[5/7] Compiling Wallpaper Engine 1.0 Build 3..." -ForegroundColor Cyan
cargo build --release --workspace
if ($LASTEXITCODE -ne 0) {
    Write-Host "`nCompile failed! Paste the red error lines above." -ForegroundColor Red
    return
}

Write-Host "[6/7] Deploying binaries & applying Start Menu / Taskbar / Live Stats fixes..." -ForegroundColor Cyan
Stop-Process -Name "WallpaperEngine1","WallpaperEngine1.Runtime" -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 600
Copy-Item "$repo\target\release\WallpaperEngine1.exe"        "$dist\WallpaperEngine1.exe" -Force
Copy-Item "$repo\target\release\WallpaperEngine1Runtime.exe" "$dist\WallpaperEngine1.Runtime.exe" -Force
Copy-Item "$repo\target\release\litewall_taskbar_tap.dll"    "$dist\WallpaperEngine1.TaskbarTap.dll" -Force

# Fix Start Menu mobile clipping & blank Category photos on Build 26300
$sm = '{"corner_radius":24,"enabled":false,"hide_all_apps":false,"hide_footer":false,"hide_recommended":false,"hide_search":false,"opacity":0,"schema":1,"size":"standard","style":"clear","win11_xaml_tap":false}'
[IO.File]::WriteAllText("$data\start-menu.json", $sm, $u)

# Clean subtle translucent taskbar (removes glowing Prism glitch)
$tb = '{"all_monitors":true,"corner_radius":0,"enabled":true,"floating":false,"hide_border":true,"margin_x":12,"margin_y":4,"maximized_style":"same","opacity":18,"schema":1,"start_menu_style":"same","style":"clear","tint_rgb":0,"use_accent_color":false,"win11_xaml_tap":true}'
[IO.File]::WriteAllText("$data\taskbar.json", $tb, $u)

# Compact CPU + RAM HUD so it NEVER overlaps the Start button & keeps RTX 5050 asleep
$hud = '{"avoid_widgets":true,"compact":true,"cpu_unit":"pct","enabled":true,"gpu_unit":"pct","net_unit":"bytes","ram_unit":"pct","refresh_ms":2000,"schema":1,"show_cpu":true,"show_gpu":false,"show_net":false,"show_ram":true,"show_ssd":false,"ssd_unit":"speed"}'
[IO.File]::WriteAllText("$data\taskbar-hud.json", $hud, $u)

if (-not (Test-Path "$data\dock.json")) {
    [IO.File]::WriteAllText("$data\dock.json", "enabled=1`nzoom=1.60`nauto_hide=1`n", $u)
}

Write-Host "[7/7] Launching Wallpaper Engine 1.0 Build 3..." -ForegroundColor Green
Start-Process "$dist\WallpaperEngine1.exe"
Write-Host "`nBUILD 3 LIVE!" -ForegroundColor Green
Write-Host " - Hover the bottom macOS Liquid Glass Dock (scroll wheel or right-click to adjust magnification!)" -ForegroundColor Cyan
Write-Host " - Press Ctrl+Shift+Space for your full-logo Glass Pill Search Hub" -ForegroundColor Cyan