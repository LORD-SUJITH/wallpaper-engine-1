$repo = "C:\dev\wallpaper-engine-1"
$dist = "C:\Apps\WallpaperEngine1"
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

Write-Host "[1/7] Creating native Desktop Icons controller (desktop_icons.rs)..." -ForegroundColor Cyan
$desktopIconsRs = @'
//! Native Windows desktop icon visibility controller via SHELLDLL_DefView.

use crate::strings::to_wide;
use windows::core::PCWSTR;
use windows::Win32::Foundation::{HWND, LPARAM, WPARAM};
use windows::Win32::UI::WindowsAndMessaging::{
    FindWindowExW, FindWindowW, IsWindowVisible, SendMessageW, WM_COMMAND,
};

const TOGGLE_DESKTOP_ICONS_CMD: usize = 0x7402;

fn find_defview() -> Option<HWND> {
    let progman_cls = to_wide("Progman");
    let defview_cls = to_wide("SHELLDLL_DefView");
    let worker_cls = to_wide("WorkerW");

    unsafe {
        if let Ok(progman) = FindWindowW(PCWSTR(progman_cls.as_ptr()), PCWSTR::null()) {
            if !progman.0.is_null() {
                if let Ok(dv) = FindWindowExW(
                    Some(progman),
                    None,
                    PCWSTR(defview_cls.as_ptr()),
                    PCWSTR::null(),
                ) {
                    if !dv.0.is_null() {
                        return Some(dv);
                    }
                }
            }
        }
        let mut worker = HWND::default();
        for _ in 0..64 {
            let after = if worker.0.is_null() { None } else { Some(worker) };
            let Ok(next) = FindWindowExW(None, after, PCWSTR(worker_cls.as_ptr()), PCWSTR::null())
            else {
                break;
            };
            if next.0.is_null() {
                break;
            }
            worker = next;
            if let Ok(dv) = FindWindowExW(
                Some(worker),
                None,
                PCWSTR(defview_cls.as_ptr()),
                PCWSTR::null(),
            ) {
                if !dv.0.is_null() {
                    return Some(dv);
                }
            }
        }
    }
    None
}

pub fn desktop_icons_visible() -> bool {
    let Some(dv) = find_defview() else {
        return true;
    };
    let lv_cls = to_wide("SysListView32");
    unsafe {
        if let Ok(lv) = FindWindowExW(Some(dv), None, PCWSTR(lv_cls.as_ptr()), PCWSTR::null()) {
            if !lv.0.is_null() {
                return IsWindowVisible(lv).as_bool();
            }
        }
    }
    true
}

pub fn toggle_desktop_icons() -> bool {
    if let Some(dv) = find_defview() {
        unsafe {
            let _ = SendMessageW(dv, WM_COMMAND, WPARAM(TOGGLE_DESKTOP_ICONS_CMD), LPARAM(0));
        }
    }
    desktop_icons_visible()
}
'@
WriteUtf8 "crates\litewall-win\src\desktop_icons.rs" $desktopIconsRs

Write-Host "[2/7] Creating Glass Pill Search & Hover-Expand Category Hub (search_hub.rs)..." -ForegroundColor Cyan
$searchHubRs = @'
//! Native Direct2D + DirectWrite Glass Pill Search Bar & Hover-Expand Category Hub.
//! Triggered globally via Ctrl+Shift+Space. Uses 0% CPU and 0 KB DIB when hidden.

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
    D2D1_DRAW_TEXT_OPTIONS_CLIP, D2D1_ELLIPSE, D2D1_ROUNDED_RECT,
    D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE,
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
    CreateWindowExW, DefWindowProcW, DestroyWindow, GetCursorPos, GetWindowLongPtrW,
    GWLP_USERDATA, IDC_ARROW, KillTimer, LoadCursorW, RegisterClassExW, SetForegroundWindow,
    SetTimer, SetWindowLongPtrW, ShowWindow, SW_HIDE, SW_SHOW, ULW_ALPHA, UpdateLayeredWindow,
    WM_ACTIVATE, WM_CHAR, WM_ERASEBKGND, WM_KEYDOWN, WM_LBUTTONDOWN, WM_LBUTTONUP, WM_MOUSEMOVE,
    WM_TIMER, WNDCLASSEXW, WS_EX_LAYERED, WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_POPUP,
};
use windows_numerics::{Matrix3x2, Vector2};

const WM_MOUSELEAVE_CODE: u32 = 0x02A3;
const TIMER_SPRING: usize = 71;
const HUB_W: f32 = 720.0;
const BASE_H: f32 = 286.0;
const PAD: f32 = 16.0;

// -------------------- Theme Persistence --------------------

pub const THEME_OBSIDIAN: u8 = 0;
pub const THEME_NITRO: u8 = 1;
pub const THEME_MICA: u8 = 2;

fn data_dir() -> Option<PathBuf> {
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

// -------------------- App Catalog & Usage --------------------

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

fn classify_app(name: &str) -> Category {
    let l = name.to_ascii_lowercase();
    if [
        "steam", "epic", "fortnite", "roblox", "need for speed", "ea ", "ea app", "xbox",
        "valorant", "riot", "minecraft", "game", "ubisoft", "battle.net", "origin", "genshin",
    ]
    .iter()
    .any(|k| l.contains(k))
    {
        Category::Games
    } else if [
        "blender", "visual studio", "code", "capcut", "antigravity", "git", "python", "node",
        "powershell", "terminal", "cmd", "command prompt", "obs", "photoshop", "figma", "unity",
        "unreal", "android studio", "rust", "cursor", "notepad++",
    ]
    .iter()
    .any(|k| l.contains(k))
    {
        Category::Create
    } else if [
        "chrome", "brave", "edge", "firefox", "opera", "discord", "whatsapp", "telegram",
        "gemini", "dropbox", "slack", "zoom", "teams", "mail", "outlook", "chatgpt",
    ]
    .iter()
    .any(|k| l.contains(k))
    {
        Category::Social
    } else if [
        "vlc", "youtube", "spotify", "music", "media", "photo", "camera", "audacity", "video",
        "paint", "clipchamp", "sound", "movies",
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
        if ext != "lnk" && ext != "url" {
            continue;
        }
        let Some(stem) = path.file_stem().and_then(|s| s.to_str()) else {
            continue;
        };
        let clean = stem.trim();
        let lower = clean.to_ascii_lowercase();
        if clean.is_empty()
            || lower.contains("uninstall")
            || lower.contains("readme")
            || lower.contains("help")
            || lower.contains("documentation")
            || lower.contains("support center")
            || lower.contains("release notes")
        {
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
            if let Ok(n) = v.trim().parse::<u32>() {
                map.insert(k.trim().to_string(), n);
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
        let mut seen = HashSet::new();
        for p in &self.pinned {
            seen.insert(p.name.to_ascii_lowercase());
            if let Some(first) = p.name.split_whitespace().next() {
                seen.insert(first.to_ascii_lowercase());
            }
        }
        // Essential built-in & Nitro V 16S apps
        let builtins: [(&str, &str, Category, u32, &str); 9] = [
            (
                "NitroSense",
                r"shell:AppsFolder\ULICTekInc.NitroSenseforNotebook_nt9dgb7efx6bt!NitroSense",
                Category::System,
                0xE53935,
                "NS",
            ),
            ("Windows Settings", "ms-settings:", Category::System, 0x3B82F6, "ST"),
            ("Task Manager", "taskmgr.exe", Category::System, 0x10B981, "TM"),
            ("File Explorer", "explorer.exe", Category::System, 0xF59E0B, "FE"),
            ("Windows Terminal", "wt.exe", Category::Create, 0x6366F1, "WT"),
            ("Calculator", "calc.exe", Category::System, 0x64748B, "CA"),
            ("Notepad", "notepad.exe", Category::Create, 0x64748B, "NP"),
            ("Control Panel", "control.exe", Category::System, 0x64748B, "CP"),
            ("Windows Security", "windowsdefender:", Category::System, 0x3B82F6, "WS"),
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
        self.apps.sort_by(|a, b| a.name.to_ascii_lowercase().cmp(&b.name.to_ascii_lowercase()));
    }

    fn rebuild_lists(&mut self) {
        // 1. Most Used (top 4 launched)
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

        // 2. Search results (fuzzy + prefix + usage boost)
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
                    // Fuzzy subsequence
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

        // 3. Active hover-expanded category drawer items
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
            86.0 + rows * 48.0 + 18.0
        } else {
            let most_used_h = if self.current_most_used.is_empty() { 0.0 } else { 46.0 };
            let drawer_h = if self.active_category.is_some() {
                let rows = ((self.current_drawer.len().max(1) + 2) / 3) as f32;
                26.0 + rows * 46.0 + 14.0
            } else {
                0.0
            };
            BASE_H + most_used_h + drawer_h
        }
    }

    fn free_dib(&mut self) {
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
        let Ok(hbmp) = (unsafe { CreateDIBSection(Some(dc), &bmi, DIB_RGB_COLORS, &mut bits, None, 0) })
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
        self.win_y = mi.rcWork.top + ((mon_h as f32) * 0.14).round() as i32;

        self.open_spring = Spring::at(0.0);
        self.open_spring.target = 1.0;
        let th = self.target_height();
        self.height_spring = Spring::at(th - 22.0);
        self.height_spring.target = th;
        self.drawer_spring = Spring::at(0.0);
        self.drawer_spring.target = 0.0;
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

    fn render(&mut self) {
        let Some((_, dwrite, target, brush, _)) = d2d_shared::acquire() else {
            return;
        };
        let scale = self.dpi as f32 / 96.0;
        let logical_h = self.height_spring.value.clamp(120.0, 560.0);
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

        // Main outer glass shell
        let shell_r = D2D_RECT_F {
            left: 6.0,
            top: 6.0,
            right: HUB_W - 6.0,
            bottom: logical_h - 4.0,
        };
        fill_rr(&target, &brush, offset_r(shell_r, 0.0, 4.0), 22.0, 0x000000, 0.42 * alpha);
        fill_rr(&target, &brush, shell_r, 22.0, pal.shell_bg, pal.shell_alpha * alpha);
        stroke_rr(&target, &brush, shell_r, 22.0, pal.rim, 0.22 * alpha, 1.0);
        // Subtle top specular hairline
        set_brush(&brush, pal.rim, 0.34 * alpha);
        unsafe {
            target.DrawLine(
                Vector2 { X: shell_r.left + 28.0, Y: shell_r.top + 1.0 },
                Vector2 { X: shell_r.right - 28.0, Y: shell_r.top + 1.0 },
                &brush,
                1.0,
                None,
            );
        }

        // --- Section A: Glass Pill Search Bar ---
        let bar_r = D2D_RECT_F {
            left: PAD + 6.0,
            top: PAD + 6.0,
            right: HUB_W - PAD - 6.0,
            bottom: PAD + 56.0,
        };
        fill_rr(&target, &brush, bar_r, 24.0, pal.card_bg, 0.96 * alpha);
        stroke_rr(&target, &brush, bar_r, 24.0, pal.accent, 0.36 * alpha, 1.15);

        // Minimalist vector search glyph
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

        // Right-side Theme & Desktop Icons quick pills inside search bar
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

        // Search input text or placeholder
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

        // --- Body: Search Mode vs Hub Mode ---
        let body_y = bar_r.bottom + 14.0;
        if !self.query.trim().is_empty() {
            if self.current_results.is_empty() {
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
                for (idx, app) in self.current_results.iter().enumerate() {
                    let row_y = body_y + idx as f32 * 48.0;
                    let row_r = D2D_RECT_F {
                        left: PAD + 6.0,
                        top: row_y,
                        right: HUB_W - PAD - 6.0,
                        bottom: row_y + 42.0,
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
                    let badge_r = D2D_RECT_F {
                        left: row_r.left + 10.0,
                        top: row_r.top + 7.0,
                        right: row_r.left + 38.0,
                        bottom: row_r.bottom - 7.0,
                    };
                    fill_rr(&target, &brush, badge_r, 8.0, app.badge_color, 0.24 * alpha);
                    stroke_rr(&target, &brush, badge_r, 8.0, app.badge_color, 0.65 * alpha, 1.0);
                    draw_text(
                        &target,
                        &dwrite,
                        &brush,
                        app.badge_code,
                        badge_r,
                        10.5,
                        true,
                        DWRITE_TEXT_ALIGNMENT_CENTER,
                        pal.text,
                        alpha,
                    );
                    draw_text(
                        &target,
                        &dwrite,
                        &brush,
                        &app.name,
                        D2D_RECT_F {
                            left: badge_r.right + 12.0,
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
            // --- Section B: Pinned 6-Tile Dock ---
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
            let tile_h = 84.0;

            for (i, app) in self.pinned.iter().take(6).enumerate() {
                let lift = self.pin_springs[i].value * 3.5;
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
                let t = self.pin_springs[i].value;
                fill_rr(
                    &target,
                    &brush,
                    tr,
                    14.0,
                    if t > 0.15 { pal.card_hover } else { pal.card_bg },
                    (0.84 + 0.14 * t) * alpha,
                );
                stroke_rr(
                    &target,
                    &brush,
                    tr,
                    14.0,
                    if t > 0.15 { pal.accent } else { pal.rim },
                    (0.11 + 0.36 * t) * alpha,
                    if t > 0.2 { 1.2 } else { 1.0 },
                );
                // Crisp app monogram emblem
                let cx = (tr.left + tr.right) * 0.5;
                let icon_r = D2D_RECT_F {
                    left: cx - 18.0,
                    top: tr.top + 14.0,
                    right: cx + 18.0,
                    bottom: tr.top + 50.0,
                };
                fill_rr(&target, &brush, icon_r, 11.0, app.badge_color, (0.22 + 0.16 * t) * alpha);
                stroke_rr(&target, &brush, icon_r, 11.0, app.badge_color, 0.72 * alpha, 1.15);
                draw_text(
                    &target,
                    &dwrite,
                    &brush,
                    app.badge_code,
                    icon_r,
                    13.0,
                    true,
                    DWRITE_TEXT_ALIGNMENT_CENTER,
                    pal.text,
                    alpha,
                );
                draw_text(
                    &target,
                    &dwrite,
                    &brush,
                    &app.name,
                    D2D_RECT_F {
                        left: tr.left + 4.0,
                        top: tr.top + 56.0,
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

            // Optional Most Used Strip
            let mut next_y = pin_y + tile_h + 14.0;
            if !self.current_most_used.is_empty() {
                draw_text(
                    &target,
                    &dwrite,
                    &brush,
                    "MOST USED",
                    D2D_RECT_F {
                        left: PAD + 10.0,
                        top: next_y + 6.0,
                        right: PAD + 92.0,
                        bottom: next_y + 28.0,
                    },
                    9.8,
                    true,
                    DWRITE_TEXT_ALIGNMENT_LEADING,
                    pal.text_dim,
                    0.9 * alpha,
                );
                let mut mx = PAD + 96.0;
                for (i, app) in self.current_most_used.iter().enumerate() {
                    let mw = 136.0;
                    let mr = D2D_RECT_F {
                        left: mx,
                        top: next_y + 2.0,
                        right: (mx + mw).min(HUB_W - PAD - 6.0),
                        bottom: next_y + 32.0,
                    };
                    self.rects.push((Hit::MostUsed(i), mr));
                    let hov = self.hovered == Hit::MostUsed(i);
                    fill_rr(
                        &target,
                        &brush,
                        mr,
                        15.0,
                        if hov { pal.card_hover } else { pal.card_bg },
                        0.85 * alpha,
                    );
                    stroke_rr(&target, &brush, mr, 15.0, pal.rim, if hov { 0.35 } else { 0.12 } * alpha, 1.0);
                    draw_text(
                        &target,
                        &dwrite,
                        &brush,
                        &app.name,
                        D2D_RECT_F {
                            left: mr.left + 10.0,
                            top: mr.top,
                            right: mr.right - 10.0,
                            bottom: mr.bottom,
                        },
                        11.2,
                        hov,
                        DWRITE_TEXT_ALIGNMENT_CENTER,
                        pal.text,
                        alpha,
                    );
                    mx += mw + 8.0;
                }
                next_y += 46.0;
            }

            // --- Section C: Hover-Expand Category Pills ---
            draw_text(
                &target,
                &dwrite,
                &brush,
                "CATEGORIES  ·  HOVER TO EXPAND",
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

            // Maximized Category Drawer (smoothly animates height & alpha on hover)
            let d_alpha = self.drawer_spring.value.clamp(0.0, 1.0);
            if d_alpha > 0.03 && !self.current_drawer.is_empty() {
                let drawer_top = cat_y + cat_h + 14.0;
                let cols = 3usize;
                let col_gap = 8.0;
                let col_w = (inner_w - col_gap * 2.0) / 3.0;
                let row_h = 40.0;

                for (idx, app) in self.current_drawer.iter().take(12).enumerate() {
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
                        11.0,
                        if ht > 0.15 { pal.card_hover } else { pal.card_bg },
                        (0.65 + 0.30 * ht) * d_alpha * alpha,
                    );
                    stroke_rr(
                        &target,
                        &brush,
                        ir,
                        11.0,
                        if ht > 0.15 { pal.accent } else { pal.rim },
                        (0.10 + 0.34 * ht) * d_alpha * alpha,
                        1.0,
                    );
                    let dot_r = D2D_RECT_F {
                        left: ir.left + 8.0,
                        top: ir.top + 8.0,
                        right: ir.left + 32.0,
                        bottom: ir.bottom - 8.0,
                    };
                    fill_rr(&target, &brush, dot_r, 7.0, app.badge_color, 0.25 * d_alpha * alpha);
                    draw_text(
                        &target,
                        &dwrite,
                        &brush,
                        app.badge_code,
                        dot_r,
                        9.5,
                        true,
                        DWRITE_TEXT_ALIGNMENT_CENTER,
                        pal.text,
                        d_alpha * alpha,
                    );
                    draw_text(
                        &target,
                        &dwrite,
                        &brush,
                        &app.name,
                        D2D_RECT_F {
                            left: dot_r.right + 8.0,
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

// -------------------- Direct2D Helpers --------------------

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

// -------------------- Win32 Window Procedure --------------------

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
                0x1B => state.begin_close(), // Esc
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
                    } else if let Some(cat) = state.active_category {
                        let _ = cat;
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

// -------------------- Public Overlay Handle --------------------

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
                720,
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

Write-Host "[3/7] Registering new modules & global Ctrl+Shift+Space hotkey..." -ForegroundColor Cyan
PatchExact "crates\litewall-win\src\lib.rs" "pub mod desktop;" "pub mod desktop;`r`npub mod desktop_icons;"
PatchExact "crates\litewall-win\src\lib.rs" "pub mod radial;" "pub mod radial;`r`npub mod search_hub;"

PatchExact "crates\litewall-win\src\hotkeys.rs" "    RadialMenu = 5," "    RadialMenu = 5,`r`n    SearchHub = 6,"
PatchExact "crates\litewall-win\src\hotkeys.rs" "            5 => Some(Self::RadialMenu)," "            5 => Some(Self::RadialMenu),`r`n            6 => Some(Self::SearchHub),"
PatchExact "crates\litewall-win\src\hotkeys.rs" '            "radial" | "wheel" | "radial-menu" | "launcher" => Some(Self::RadialMenu),' '            "radial" | "wheel" | "radial-menu" | "launcher" => Some(Self::RadialMenu),`r`n            "search" | "search-hub" | "spotlight" => Some(Self::SearchHub),'
PatchExact "crates\litewall-win\src\hotkeys.rs" '            Self::RadialMenu => "Ctrl+Alt+Space",' '            Self::RadialMenu => "Ctrl+Alt+Space",`r`n            Self::SearchHub => "Ctrl+Shift+Space",'
PatchExact "crates\litewall-win\src\hotkeys.rs" "    registered: [bool; 5]," "    registered: [bool; 5],`r`n    search_registered: bool,"
PatchExact "crates\litewall-win\src\hotkeys.rs" "            registered: [false; 5]," "            registered: [false; 5],`r`n            search_registered: false,"
PatchExact "crates\litewall-win\src\hotkeys.rs" "            && self.registered == wants" "            && self.registered == wants`r`n            && self.search_registered"
PatchExact "crates\litewall-win\src\hotkeys.rs" "        self.applied_specs = effective;" "        self.search_registered = unsafe { RegisterHotKey(Some(hwnd), HotkeyAction::SearchHub as i32, HOT_KEY_MODIFIERS(MOD_CONTROL.0 | MOD_SHIFT.0 | MOD_NOREPEAT.0), 0x20) }.is_ok();`r`n        self.applied_specs = effective;"
PatchExact "crates\litewall-win\src\hotkeys.rs" "        self.hwnd = HWND::default();" "        if self.search_registered { unsafe { let _ = UnregisterHotKey(Some(self.hwnd), HotkeyAction::SearchHub as i32); } self.search_registered = false; }`r`n        self.hwnd = HWND::default();"

Write-Host "[4/7] Wiring SearchHubOverlay into runtime controller..." -ForegroundColor Cyan
PatchExact "crates\litewall-runtime\src\controller.rs" "use litewall_win::radial::RadialOverlay;" "use litewall_win::radial::RadialOverlay;`r`nuse litewall_win::search_hub::SearchHubOverlay;"
PatchExact "crates\litewall-runtime\src\controller.rs" "    radial: RadialOverlay," "    radial: RadialOverlay,`r`n    search_hub: SearchHubOverlay,"
PatchExact "crates\litewall-runtime\src\controller.rs" "            radial: RadialOverlay::new()," "            radial: RadialOverlay::new(),`r`n            search_hub: SearchHubOverlay::new(),"
PatchExact "crates\litewall-runtime\src\controller.rs" @"
            HotkeyAction::RadialMenu => {
                let own_pid = unsafe { GetCurrentProcessId() };
                self.radial
                    .toggle_at_cursor_checked(own_pid, exclusive_d3d_fullscreen_active());
            }
"@ @"
            HotkeyAction::RadialMenu => {
                let own_pid = unsafe { GetCurrentProcessId() };
                self.radial
                    .toggle_at_cursor_checked(own_pid, exclusive_d3d_fullscreen_active());
            }
            HotkeyAction::SearchHub => {
                self.search_hub.toggle();
            }
"@

Write-Host "[5/7] Upgrading Settings UI: 3 Switchable Themes, Spring Motion & Clean Desktop Toggle..." -ForegroundColor Cyan
# 5A. layout.rs: Replace empty Creator Links grid with 3 Theme buttons + Clean Desktop + Open Search Hub
PatchExact "crates\litewall-ui\src\layout.rs" @"
        let item_w = (riw - 10.0) / 2.0;
        for (index, _) in SocialLinks::all.iter().enumerate() {
            let col = (index % 2) as f32;
            let row = (index / 2) as f32;
            put(
                SOCIAL_BUTTON_BASE + index as i32,
                Pane::Right,
                rpad + col * (item_w + 10.0),
                274.0 + row * 44.0,
                item_w,
                38.0,
            );
        }
"@ @"
        let item_w = (riw - 10.0) / 2.0;
        let theme_w = (riw - 16.0) / 3.0;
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
"@

# 5B. render.rs: Thread-local theme & spring motion state + themed shell & spring button rendering
PatchExact "crates\litewall-ui\src\render.rs" "use std::sync::Arc;" @"
use std::cell::Cell;
use std::sync::Arc;

thread_local! {
    static UI_THEME: Cell<u8> = const { Cell::new(0) };
    static UI_ACCENT: Cell<u32> = const { Cell::new(0x60A5FA) };
    static MOTION_HOVER: Cell<f32> = const { Cell::new(0.0) };
    static MOTION_PRESS: Cell<f32> = const { Cell::new(0.0) };
}

pub fn set_ui_theme(theme: u8, accent: u32) {
    UI_THEME.with(|c| c.set(theme));
    UI_ACCENT.with(|c| c.set(accent));
}

pub fn set_motion_state(hover_t: f32, press_t: f32) {
    MOTION_HOVER.with(|c| c.set(hover_t.clamp(0.0, 1.0)));
    MOTION_PRESS.with(|c| c.set(press_t.clamp(0.0, 1.0)));
}

fn active_accent() -> u32 {
    match UI_THEME.with(|c| c.get()) {
        1 => 0xE53935,
        2 => UI_ACCENT.with(|c| c.get()),
        _ => WHITE,
    }
}
"@

PatchExact "crates\litewall-ui\src\render.rs" '        sunlit_card(c, Rect::new(0.0, 230.0, card_w, 182.0), "Creator Links");' @'
        sunlit_card(c, Rect::new(0.0, 230.0, card_w, 182.0), "Appearance & Desktop");
        eyebrow(c, "VISUAL THEME (LIVE SYNC)", Rect::new(pad, 268.0, iw, 12.0));
        eyebrow(c, "CLEAN DESKTOP & SEARCH HUB", Rect::new(pad, 334.0, iw, 12.0));
'@

PatchExact "crates\litewall-ui\src\render.rs" @"
    c.fill_radial_light(
        Rect::new(0.0, 0.0, s.width, s.footer_y),
        140.0,
        24.0,
        s.width * 0.72,
        s.footer_y * 0.85,
        (WHITE, 0.065),
        (WHITE, 0.018),
        (WHITE, 0.0),
    );
"@ @"
    let theme_wash = active_accent();
    let wash_a = if UI_THEME.with(|c| c.get()) == 0 { 0.065 } else { 0.11 };
    c.fill_radial_light(
        Rect::new(0.0, 0.0, s.width, s.footer_y),
        140.0,
        24.0,
        s.width * 0.72,
        s.footer_y * 0.85,
        (theme_wash, wash_a),
        (theme_wash, wash_a * 0.30),
        (theme_wash, 0.0),
    );
"@

PatchExact "crates\litewall-ui\src\render.rs" @"
        if v.selected {
            c.fill_linear(r, 7.0, (SURFACE_ACTIVE, 1.0), (SURFACE, 1.0));
            c.border_sunlit(
                r,
                7.0,
                1.0,
                (WHITE, 0.28),
                (WHITE, 0.10),
                (WHITE, 0.03),
            );
            c.fill(Rect::new(r.x + 1.0, r.y + 7.0, 2.5, r.h - 14.0), WHITE, 1.2);
        } else if v.hover {
            c.fill(r, SURFACE_HI, 7.0);
        }
"@ @"
        let ht = MOTION_HOVER.with(|m| m.get());
        let pt = MOTION_PRESS.with(|m| m.get());
        let r = Rect::new(r.x, r.y + pt * 1.0, r.w, r.h);
        let acc = active_accent();
        if v.selected {
            c.fill_linear(r, 7.0, (SURFACE_ACTIVE, 1.0), (SURFACE, 1.0));
            c.border_sunlit(
                r,
                7.0,
                1.0,
                (acc, 0.36),
                (acc, 0.14),
                (WHITE, 0.03),
            );
            c.fill(Rect::new(r.x + 1.0, r.y + 7.0, 2.5, r.h - 14.0), acc, 1.2);
        } else if ht > 0.01 || v.hover {
            let a = if ht > 0.01 { ht } else { 1.0 };
            c.fill_rgba(r, SURFACE_HI, 0.85 * a, 7.0);
            c.border_sunlit(r, 7.0, 1.0, (acc, 0.22 * a), (WHITE, 0.06 * a), (WHITE, 0.01));
        }
"@

PatchExact "crates\litewall-ui\src\render.rs" "fn social_icon(c: &mut Canvas," "#[allow(dead_code)]`r`nfn social_icon(c: &mut Canvas,"
PatchExact "crates\litewall-ui\src\render.rs" "pub fn social_row(c: &mut Canvas," "#[allow(dead_code)]`r`npub fn social_row(c: &mut Canvas,"

# 5C. app.rs: Wire theme buttons, clean desktop toggle, search hub trigger, and spring motion loop
PatchExact "crates\litewall-ui\src\app.rs" "    hovered_item: i32," @"
    hovered_item: i32,
    spring_hover: std::collections::HashMap<i32, (f32, f32)>,
    spring_press: std::collections::HashMap<i32, (f32, f32)>,
    spring_timer_on: bool,
    last_spring_tick: Instant,
    last_spring_hovered: i32,
    last_spring_pressed: i32,
    ui_theme: u8,
    mica_accent: u32,
    desktop_icons_hidden: bool,
"@

PatchExact "crates\litewall-ui\src\app.rs" "            hovered_item: -1," @"
            hovered_item: -1,
            spring_hover: std::collections::HashMap::new(),
            spring_press: std::collections::HashMap::new(),
            spring_timer_on: false,
            last_spring_tick: Instant::now(),
            last_spring_hovered: 0,
            last_spring_pressed: 0,
            ui_theme: litewall_win::search_hub::load_theme(),
            mica_accent: litewall_win::search_hub::windows_accent_rgb(),
            desktop_icons_hidden: !litewall_win::desktop_icons::desktop_icons_visible(),
"@

PatchExact "crates\litewall-ui\src\app.rs" @"
        for (index, link) in SocialLinks::all.iter().enumerate() {
            let widget = self.add(Kind::Button, link.name, SOCIAL_BUTTON_BASE + index as i32);
            widget.name = link.name.into();
            widget.hint = link.subtitle.into();
        }
"@ @"
        for (idx, label) in ["Obsidian", "Nitro Carbon", "Adaptive Mica"].into_iter().enumerate() {
            let widget = self.add(Kind::Button, label, SOCIAL_BUTTON_BASE + idx as i32);
            widget.name = label.into();
        }
        let icon_lbl = if self.desktop_icons_hidden { "Show Desktop Icons" } else { "Hide Desktop Icons" };
        let w_icons = self.add(Kind::Button, icon_lbl, SOCIAL_BUTTON_BASE + 3);
        w_icons.name = "Toggle Windows Desktop Icons".into();
        let w_hub = self.add(Kind::Button, "Open Search Hub", SOCIAL_BUTTON_BASE + 4);
        w_hub.name = "Open Glass Pill Search Hub (Ctrl+Shift+Space)".into();
"@

PatchExact "crates\litewall-ui\src\app.rs" "        if let Some(info) = &self.available_update {" @"
        render::set_ui_theme(self.ui_theme, self.mica_accent);
        if self.hovered != self.last_spring_hovered || self.pressed != self.last_spring_pressed {
            if self.hovered > 0 {
                self.spring_hover.entry(self.hovered).or_insert((0.0, 0.0));
            }
            if self.pressed > 0 {
                self.spring_press.entry(self.pressed).or_insert((0.0, 0.0));
            }
            self.last_spring_hovered = self.hovered;
            self.last_spring_pressed = self.pressed;
            if !self.spring_timer_on && !self.window.0.is_null() {
                self.last_spring_tick = Instant::now();
                unsafe { let _ = SetTimer(Some(self.window), 9, 10, None); }
                self.spring_timer_on = true;
            }
        }
        if let Some(info) = &self.available_update {
"@

PatchExact "crates\litewall-ui\src\app.rs" "        let rect = widget.rect;" @"
        let ht = self.spring_hover.get(&widget.id).map(|v| v.0).unwrap_or(if component.hover { 1.0 } else { 0.0 });
        let pt = self.spring_press.get(&widget.id).map(|v| v.0).unwrap_or(if component.pressed { 1.0 } else { 0.0 });
        render::set_motion_state(ht, pt);
        let rect = widget.rect;
"@

PatchExact "crates\litewall-ui\src\app.rs" "|| (widget.id == BTN_DESKTOP_TAB_SM && self.desktop_tab == DESKTOP_TAB_START_MENU)" @"
|| (widget.id == BTN_DESKTOP_TAB_SM && self.desktop_tab == DESKTOP_TAB_START_MENU)
                    || (widget.id == SOCIAL_BUTTON_BASE && self.ui_theme == 0)
                    || (widget.id == SOCIAL_BUTTON_BASE + 1 && self.ui_theme == 1)
                    || (widget.id == SOCIAL_BUTTON_BASE + 2 && self.ui_theme == 2)
                    || (widget.id == SOCIAL_BUTTON_BASE + 3 && self.desktop_icons_hidden)
"@

PatchExact "crates\litewall-ui\src\app.rs" "            WM_TIMER => {" @"
            WM_TIMER => {
                if w.0 == 9 {
                    let now = Instant::now();
                    let dt = now.duration_since(self.last_spring_tick).as_secs_f32().clamp(0.001, 0.033);
                    self.last_spring_tick = now;
                    let mut moving = false;
                    let hov = self.hovered;
                    self.spring_hover.retain(|&id, (val, vel)| {
                        let target = if id == hov { 1.0 } else { 0.0 };
                        let force = 480.0 * (target - *val) - 29.0 * *vel;
                        *vel += force * dt;
                        *val += *vel * dt;
                        let settled = (target - *val).abs() < 0.004 && vel.abs() < 0.02;
                        if settled { *val = target; *vel = 0.0; } else { moving = true; }
                        !(settled && target == 0.0)
                    });
                    let prs = self.pressed;
                    self.spring_press.retain(|&id, (val, vel)| {
                        let target = if id == prs { 1.0 } else { 0.0 };
                        let force = 540.0 * (target - *val) - 32.0 * *vel;
                        *vel += force * dt;
                        *val += *vel * dt;
                        let settled = (target - *val).abs() < 0.004 && vel.abs() < 0.02;
                        if settled { *val = target; *vel = 0.0; } else { moving = true; }
                        !(settled && target == 0.0)
                    });
                    self.repaint();
                    if !moving {
                        unsafe { let _ = KillTimer(Some(hwnd), 9); }
                        self.spring_timer_on = false;
                    }
                    return LRESULT(0);
                }
"@

PatchExact "crates\litewall-ui\src\app.rs" "        let social_end = SOCIAL_BUTTON_BASE + SocialLinks::all.len() as i32;" @"
        if (SOCIAL_BUTTON_BASE..=SOCIAL_BUTTON_BASE + 2).contains(&id) {
            self.ui_theme = (id - SOCIAL_BUTTON_BASE) as u8;
            self.mica_accent = litewall_win::search_hub::windows_accent_rgb();
            litewall_win::search_hub::save_theme(self.ui_theme);
            self.repaint();
            return true;
        }
        if id == SOCIAL_BUTTON_BASE + 3 {
            let visible = litewall_win::desktop_icons::toggle_desktop_icons();
            self.desktop_icons_hidden = !visible;
            let lbl = if self.desktop_icons_hidden { "Show Desktop Icons" } else { "Hide Desktop Icons" };
            self.set(SOCIAL_BUTTON_BASE + 3, lbl);
            self.repaint();
            return true;
        }
        if id == SOCIAL_BUTTON_BASE + 4 {
            let title = to_wide("Wallpaper Engine 1.0 controller");
            unsafe {
                if let Ok(rt) = windows::Win32::UI::WindowsAndMessaging::FindWindowW(
                    windows::core::PCWSTR::null(),
                    windows::core::PCWSTR(title.as_ptr()),
                ) {
                    if !rt.0.is_null() {
                        let _ = windows::Win32::UI::WindowsAndMessaging::PostMessageW(
                            Some(rt),
                            0x0312,
                            WPARAM(6),
                            LPARAM(0),
                        );
                    }
                }
            }
            return true;
        }
        let social_end = SOCIAL_BUTTON_BASE + SocialLinks::all.len() as i32;
"@

Write-Host "[6/7] Compiling Wallpaper Engine 1.0 Build 2..." -ForegroundColor Cyan
cargo build --release --workspace
if ($LASTEXITCODE -ne 0) {
    Write-Host "`nCompile failed! Copy and paste the red error lines above back to Gemini." -ForegroundColor Red
    return
}

Write-Host "[7/7] Deploying Build 2 & relaunching Wallpaper Engine 1.0..." -ForegroundColor Green
Stop-Process -Name "WallpaperEngine1","WallpaperEngine1.Runtime" -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 600
Copy-Item "$repo\target\release\WallpaperEngine1.exe"        "$dist\WallpaperEngine1.exe" -Force
Copy-Item "$repo\target\release\WallpaperEngine1Runtime.exe" "$dist\WallpaperEngine1.Runtime.exe" -Force
Copy-Item "$repo\target\release\litewall_taskbar_tap.dll"    "$dist\WallpaperEngine1.TaskbarTap.dll" -Force

Start-Process "$dist\WallpaperEngine1.exe"
Write-Host "`nBUILD 2 COMPLETE! Press Ctrl+Shift+Space anywhere to open your Glass Pill Search Hub." -ForegroundColor Green