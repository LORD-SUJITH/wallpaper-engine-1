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

Write-Host "[1/6] Writing fast, NVIDIA-powered Search Hub + Optical Prism engine (search_hub.rs)..." -ForegroundColor Cyan
$searchHubRs = @'
//! Ultra-lightweight Native Direct2D Glass Pill Search Hub (Ctrl+Shift+Space).
//! - Pulls verified Games & Creative apps straight from NVIDIA App ApplicationStorage.json.
//! - Cached DirectWrite TextFormats (zero per-frame COM allocations) + 60 FPS auto-sleep.
//! - Live auto-cleanup: uninstalled apps vanish from Pinned, Games, Categories & Most Used.
//! - 4 live themes: Obsidian, Nitro, Mica (single-hue), and Optical Prism (light rays + rainbow caustic rim).

use crate::app_icons::{target_exists, IconAtlas};
use crate::d2d_shared;
use crate::desktop_icons;
use crate::fileio;
use crate::shell_icons::shell_open;
use crate::strings::to_wide;
use litewall_core::Json;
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
    D2D1_EXTEND_MODE_CLAMP, D2D1_GAMMA_2_2, D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES,
    D2D1_ROUNDED_RECT, D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE,
};
use windows::Win32::Graphics::DirectWrite::{
    IDWriteFactory, IDWriteTextFormat, IDWriteTypography, DWRITE_FONT_FEATURE,
    DWRITE_FONT_FEATURE_TAG_SLASHED_ZERO, DWRITE_FONT_STRETCH_NORMAL, DWRITE_FONT_STYLE_NORMAL,
    DWRITE_FONT_WEIGHT_NORMAL, DWRITE_FONT_WEIGHT_SEMI_BOLD, DWRITE_MEASURING_MODE_NATURAL,
    DWRITE_PARAGRAPH_ALIGNMENT_CENTER, DWRITE_TEXT_ALIGNMENT, DWRITE_TEXT_ALIGNMENT_CENTER,
    DWRITE_TEXT_ALIGNMENT_LEADING, DWRITE_TEXT_ALIGNMENT_TRAILING, DWRITE_TEXT_RANGE,
    DWRITE_TRIMMING, DWRITE_TRIMMING_GRANULARITY_CHARACTER, DWRITE_WORD_WRAPPING_NO_WRAP,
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
    BringWindowToTop, CreateWindowExW, DefWindowProcW, DestroyWindow, FindWindowW, GetCursorPos,
    GetWindowLongPtrW, GWLP_USERDATA, HWND_TOPMOST, IDC_ARROW, KillTimer, LoadCursorW,
    PostMessageW, RegisterClassExW, SetForegroundWindow, SetTimer, SetWindowLongPtrW,
    SetWindowPos, ShowWindow, SWP_NOMOVE, SWP_NOSIZE, SWP_SHOWWINDOW, SW_HIDE, ULW_ALPHA,
    UpdateLayeredWindow, WM_ACTIVATE, WM_CHAR, WM_ERASEBKGND, WM_KEYDOWN, WM_LBUTTONDOWN,
    WM_LBUTTONUP, WM_MOUSEMOVE, WM_TIMER, WNDCLASSEXW, WS_EX_LAYERED, WS_EX_TOOLWINDOW,
    WS_EX_TOPMOST, WS_POPUP,
};
use windows_numerics::{Matrix3x2, Vector2};

const WM_MOUSELEAVE_CODE: u32 = 0x02A3;
const TIMER_SPRING: usize = 71;
const HUB_W: f32 = 712.0;
const BASE_H: f32 = 290.0;
const PAD: f32 = 16.0;
const R_OUTER: f32 = 12.0;
const R_INNER: f32 = 8.0;

pub const THEME_OBSIDIAN: u8 = 0;
pub const THEME_NITRO: u8 = 1;
pub const THEME_MICA: u8 = 2;
pub const THEME_PRISM: u8 = 3;

pub(crate) fn data_dir() -> Option<PathBuf> {
    std::env::var("LOCALAPPDATA")
        .ok()
        .map(|base| PathBuf::from(base).join("WallpaperEngine1"))
}

pub fn load_theme() -> u8 {
    let Some(dir) = data_dir() else { return THEME_OBSIDIAN };
    let Ok(text) = std::fs::read_to_string(dir.join("theme.json")) else { return THEME_OBSIDIAN };
    let lower = text.to_ascii_lowercase();
    if lower.contains("prism") {
        THEME_PRISM
    } else if lower.contains("nitro") {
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
        THEME_PRISM => "prism",
        _ => "obsidian",
    };
    let _ = std::fs::write(dir.join("theme.json"), format!("{{\"theme\":\"{name}\"}}"));
    for cls in ["WallpaperEngine1MacDock", "WallpaperEngine1SmartHud"] {
        let w = to_wide(cls);
        unsafe {
            if let Ok(h) = FindWindowW(PCWSTR(w.as_ptr()), PCWSTR::null()) {
                if !h.0.is_null() {
                    let _ = PostMessageW(Some(h), 0x8001, WPARAM(0), LPARAM(0));
                }
            }
        }
    }
}

pub fn theme_name(theme: u8) -> &'static str {
    match theme {
        THEME_NITRO => "Nitro",
        THEME_MICA => "Mica",
        THEME_PRISM => "Prism",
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

// -------------------- Shared Optical Prism Renderer --------------------

pub(crate) fn color_f(rgb: u32, alpha: f32) -> D2D1_COLOR_F {
    D2D1_COLOR_F {
        r: ((rgb >> 16) & 0xFF) as f32 / 255.0,
        g: ((rgb >> 8) & 0xFF) as f32 / 255.0,
        b: (rgb & 0xFF) as f32 / 255.0,
        a: alpha.clamp(0.0, 1.0),
    }
}

/// Draws subtle angled prismatic light rays + 7-stop spectral rainbow caustic rim.
/// Zero allocations beyond lightweight gradient stops; strictly clipped to the glass body.
pub(crate) fn draw_optical_prism_effects(
    target: &ID2D1DCRenderTarget,
    brush: &ID2D1SolidColorBrush,
    rect: D2D_RECT_F,
    radius: f32,
    alpha: f32,
    cursor_norm: f32,
) {
    let w = (rect.right - rect.left).max(1.0);
    let h = (rect.bottom - rect.top).max(1.0);
    let shift = (cursor_norm.clamp(0.0, 1.0) - 0.5) * (w * 0.24);

    // 1. Diagonal prismatic light rays clipped cleanly inside the glass surface
    let inner = D2D_RECT_F {
        left: rect.left + 2.0,
        top: rect.top + 2.0,
        right: rect.right - 2.0,
        bottom: rect.bottom - 2.0,
    };
    unsafe {
        target.PushAxisAlignedClip(&inner, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
    }
    let rays: [(f32, f32, u32, f32); 4] = [
        (0.18, 28.0, 0xFF6B6B, 0.055),
        (0.36, 36.0, 0x38BDF8, 0.075),
        (0.58, 24.0, 0x34D399, 0.055),
        (0.76, 32.0, 0xA78BFA, 0.065),
    ];
    for (frac, width, rgb, a) in rays {
        let x_top = rect.left + w * frac + shift;
        let c = color_f(rgb, a * alpha);
        unsafe {
            brush.SetColor(&c);
            target.DrawLine(
                Vector2 { X: x_top, Y: rect.top - 10.0 },
                Vector2 { X: x_top - h * 0.48, Y: rect.bottom + 10.0 },
                brush,
                width,
                None,
            );
        }
    }
    // Crisp narrow white crystal refraction shaft tracking cursor
    let glare_x = rect.left + w * cursor_norm.clamp(0.12, 0.88);
    let glare_c = color_f(0xFFFFFF, 0.09 * alpha);
    unsafe {
        brush.SetColor(&glare_c);
        target.DrawLine(
            Vector2 { X: glare_x + 12.0, Y: rect.top - 6.0 },
            Vector2 { X: glare_x - h * 0.35, Y: rect.bottom + 6.0 },
            brush,
            8.0,
            None,
        );
        target.PopAxisAlignedClip();
    }

    // 2. 7-stop spectral rainbow caustic rim (red -> amber -> emerald -> cyan -> azure -> violet -> rose)
    let stops = [
        D2D1_GRADIENT_STOP { position: 0.00, color: color_f(0xFF5E7E, 0.72 * alpha) },
        D2D1_GRADIENT_STOP { position: 0.18, color: color_f(0xFBBF24, 0.74 * alpha) },
        D2D1_GRADIENT_STOP { position: 0.36, color: color_f(0x34D399, 0.72 * alpha) },
        D2D1_GRADIENT_STOP { position: 0.54, color: color_f(0x38BDF8, 0.82 * alpha) },
        D2D1_GRADIENT_STOP { position: 0.74, color: color_f(0x818CF8, 0.76 * alpha) },
        D2D1_GRADIENT_STOP { position: 0.90, color: color_f(0xE879F9, 0.72 * alpha) },
        D2D1_GRADIENT_STOP { position: 1.00, color: color_f(0xFF5E7E, 0.68 * alpha) },
    ];
    let rr = D2D1_ROUNDED_RECT { rect, radiusX: radius, radiusY: radius };
    if let Ok(coll) = unsafe { target.CreateGradientStopCollection(&stops, D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP) } {
        let props = D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES {
            startPoint: Vector2 { X: rect.left + shift * 0.5, Y: rect.top },
            endPoint: Vector2 { X: rect.right + shift * 0.5, Y: rect.bottom },
        };
        if let Ok(grad) = unsafe { target.CreateLinearGradientBrush(&props, None, &coll) } {
            // Soft outer halo + crisp 1.35px optical edge
            unsafe {
                target.DrawRoundedRectangle(&rr, &grad, 3.0, None);
            }
        }
    }
    // Crisp specular white refraction spot on top bevel
    let spot = color_f(0xFFFFFF, 0.65 * alpha);
    unsafe {
        brush.SetColor(&spot);
        target.DrawLine(
            Vector2 { X: (glare_x - 42.0).max(rect.left + radius), Y: rect.top + 0.8 },
            Vector2 { X: (glare_x + 42.0).min(rect.right - radius), Y: rect.top + 0.8 },
            brush,
            1.4,
            None,
        );
    }
}

#[derive(Clone, Copy)]
struct Palette {
    shell_bg: u32,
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
            shell_bg: 0x0D090A,
            card_bg: 0x181113,
            card_hover: 0x261B1E,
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
                shell_bg: rgb(14.0, 0.13),
                card_bg: rgb(25.0, 0.16),
                card_hover: rgb(37.0, 0.22),
                accent: mica_accent,
                rim: mica_accent,
                text: 0xF4F7FA,
                text_dim: 0x9AA6B5,
                pill_active_bg: mica_accent,
                pill_active_fg: 0x0A0D10,
            }
        }
        THEME_PRISM => Palette {
            shell_bg: 0x090B10,
            card_bg: 0x131722,
            card_hover: 0x1D2434,
            accent: 0x38BDF8,
            rim: 0x93C5FD,
            text: 0xF8FAFC,
            text_dim: 0x94A3B8,
            pill_active_bg: 0xF8FAFC,
            pill_active_fg: 0x090B10,
        },
        _ => Palette {
            shell_bg: 0x0B0C0E,
            card_bg: 0x16181C,
            card_hover: 0x22252B,
            accent: 0xF4F5F7,
            rim: 0xD8DCE3,
            text: 0xF5F6F8,
            text_dim: 0x8C929D,
            pill_active_bg: 0xF5F6F8,
            pill_active_fg: 0x0A0B0D,
        },
    }
}

// -------------------- Cached DirectWrite Typography --------------------

#[derive(Default)]
struct TextCache {
    formats: HashMap<(u16, bool, bool, i32), IDWriteTextFormat>,
    slashed_typo: Option<IDWriteTypography>,
}

impl TextCache {
    #[allow(clippy::too_many_arguments)]
    fn draw(
        &mut self,
        target: &ID2D1DCRenderTarget,
        dwrite: &IDWriteFactory,
        brush: &ID2D1SolidColorBrush,
        text: &str,
        rect: D2D_RECT_F,
        size: f32,
        bold: bool,
        mono_slashed: bool,
        align: DWRITE_TEXT_ALIGNMENT,
        rgb: u32,
        alpha: f32,
    ) {
        let key = ((size * 10.0).round() as u16, bold, mono_slashed, align.0);
        let fmt = self.formats.entry(key).or_insert_with(|| {
            let font_name = if mono_slashed {
                "Cascadia Mono"
            } else if size <= 11.5 {
                "Segoe UI"
            } else {
                "Segoe UI Variable Display"
            };
            let font = to_wide(font_name);
            let locale = to_wide("en-us");
            let f = unsafe {
                dwrite.CreateTextFormat(
                    PCWSTR(font.as_ptr()),
                    None,
                    if bold { DWRITE_FONT_WEIGHT_SEMI_BOLD } else { DWRITE_FONT_WEIGHT_NORMAL },
                    DWRITE_FONT_STYLE_NORMAL,
                    DWRITE_FONT_STRETCH_NORMAL,
                    size,
                    PCWSTR(locale.as_ptr()),
                )
            }
            .unwrap();
            unsafe {
                let _ = f.SetTextAlignment(align);
                let _ = f.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
                let _ = f.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
                let trim = DWRITE_TRIMMING {
                    granularity: DWRITE_TRIMMING_GRANULARITY_CHARACTER,
                    delimiter: 0,
                    delimiterCount: 0,
                };
                let _ = f.SetTrimming(&trim, None);
            }
            f
        });

        let c = color_f(rgb, alpha);
        unsafe { brush.SetColor(&c); }
        let wide: Vec<u16> = text.encode_utf16().collect();
        if mono_slashed {
            if self.slashed_typo.is_none() {
                if let Ok(t) = unsafe { dwrite.CreateTypography() } {
                    let _ = unsafe {
                        t.AddFontFeature(DWRITE_FONT_FEATURE {
                            nameTag: DWRITE_FONT_FEATURE_TAG_SLASHED_ZERO,
                            parameter: 1,
                        })
                    };
                    self.slashed_typo = Some(t);
                }
            }
            let w = (rect.right - rect.left).max(1.0);
            let h = (rect.bottom - rect.top).max(1.0);
            if let Ok(layout) = unsafe { dwrite.CreateTextLayout(&wide, fmt, w, h) } {
                if let Some(typo) = &self.slashed_typo {
                    let _ = unsafe {
                        layout.SetTypography(
                            typo,
                            DWRITE_TEXT_RANGE { startPosition: 0, length: wide.len() as u32 },
                        )
                    };
                }
                unsafe {
                    target.DrawTextLayout(
                        Vector2 { X: rect.left, Y: rect.top },
                        &layout,
                        brush,
                        D2D1_DRAW_TEXT_OPTIONS_CLIP,
                    );
                }
                return;
            }
        }
        unsafe {
            target.DrawText(
                &wide,
                fmt,
                &rect,
                brush,
                D2D1_DRAW_TEXT_OPTIONS_CLIP,
                DWRITE_MEASURING_MODE_NATURAL,
            );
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
        Self { value: v, vel: 0.0, target: v }
    }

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

// -------------------- NVIDIA-Driven Lean App Catalog --------------------

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Category {
    Games = 0,
    Create = 1,
    Social = 2,
    Media = 3,
    Essentials = 4,
}

impl Category {
    const ALL: [Category; 5] = [
        Category::Games,
        Category::Create,
        Category::Social,
        Category::Media,
        Category::Essentials,
    ];

    fn label(self) -> &'static str {
        match self {
            Category::Games => "Games",
            Category::Create => "Create & Dev",
            Category::Social => "Web & Social",
            Category::Media => "Media",
            Category::Essentials => "Essentials",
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
            badge_color: 0x5865F2,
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

/// Reads verified Games & Creative apps directly from NVIDIA App's ApplicationStorage.json.
fn load_nvidia_apps(out: &mut Vec<AppEntry>, seen: &mut HashSet<String>) {
    let Ok(local) = std::env::var("LOCALAPPDATA") else { return };
    let path = PathBuf::from(local)
        .join("NVIDIA Corporation")
        .join("NVIDIA app")
        .join("NvBackend")
        .join("ApplicationStorage.json");
    if !path.is_file() {
        return;
    }
    let Ok(doc) = fileio::read_json(&path, 8 * 1024 * 1024) else { return };
    let Some(list) = doc.array_field("Applications") else { return };
    for entry in list {
        let Some(app) = entry.get("Application") else { continue };
        let Some(name) = app.get("DisplayName").and_then(Json::as_str) else { continue };
        let clean = name.trim();
        if clean.is_empty() {
            continue;
        }
        let exe = app
            .array_field("ImageFiles")
            .and_then(|arr| arr.first())
            .and_then(Json::as_str)
            .or_else(|| {
                app.array_field("DetectedFiles")
                    .and_then(|arr| arr.iter().filter_map(Json::as_str).find(|p| p.to_ascii_lowercase().ends_with(".exe")))
            });
        let Some(exe_path) = exe else { continue };
        if !Path::new(exe_path).exists() {
            continue;
        }
        let lower = clean.to_ascii_lowercase();
        if !seen.insert(lower.clone()) {
            continue;
        }
        let is_creative = app.bool_field("IsCreativeApplication").unwrap_or(false);
        let category = if !is_creative {
            Category::Games
        } else if ["vlc", "spotify", "youtube", "music", "media", "photo", "obs"]
            .iter()
            .any(|w| has_word(&lower, w))
        {
            Category::Media
        } else {
            Category::Create
        };
        out.push(AppEntry {
            id: format!("nv:{lower}"),
            name: clean.to_string(),
            target: exe_path.to_string(),
            category,
            badge_color: 0x38BDF8,
            badge_code: "AP",
        });
    }
}

/// Strictly allows only recognized modern user apps (zero Windows bloat or crash reporters).
fn classify_curated_shortcut(name: &str) -> Option<(String, Category)> {
    let clean = name.trim();
    let l = clean.to_ascii_lowercase();
    let reject = [
        "updater", "update", "error", "crash", "reporter", "helper", "uninstall", "readme",
        "support", "setup", "installer", "documentation", "manual", "website", "offers",
        "legacy", "epson", "printer", "voiceaccess", "voice access", "computer management",
        "developer ", "x64", "x86", "powershell ise", "blender 5.2", "app explorer",
    ];
    if reject.iter().any(|r| l.contains(r)) || l.ends_with("- chrome") || l == "google chrome" {
        return None;
    }

    // Known launchers / games (only added if their target .exe actually exists)
    if ["steam", "epic", "fortnite", "roblox", "ea", "xbox", "valorant", "minecraft", "ubisoft"]
        .iter()
        .any(|w| has_word(&l, w))
        || l.contains("need for speed")
        || l.contains("google play games")
    {
        let display = if l == "roblox player" { "Roblox".into() } else { clean.into() };
        return Some((display, Category::Games));
    }
    if ["blender", "code", "capcut", "antigravity", "obs", "photoshop", "figma", "unity", "unreal", "cursor", "qbittorrent"]
        .iter()
        .any(|w| has_word(&l, w))
        || l.contains("visual studio")
        || l.contains("android studio")
    {
        return Some((clean.into(), Category::Create));
    }
    if ["brave", "edge", "firefox", "opera", "discord", "whatsapp", "telegram", "dropbox", "slack", "zoom", "teams", "outlook", "anydesk", "urbanvpn"]
        .iter()
        .any(|w| has_word(&l, w))
    {
        return Some((clean.into(), Category::Social));
    }
    if ["vlc", "spotify", "youtube", "audacity", "clipchamp", "snipping"]
        .iter()
        .any(|w| has_word(&l, w))
    {
        return Some((clean.into(), Category::Media));
    }
    None
}

fn scan_curated_shortcuts(dir: &Path, depth: u8, out: &mut Vec<AppEntry>, seen: &mut HashSet<String>) {
    if depth > 3 { return; }
    let Ok(entries) = std::fs::read_dir(dir) else { return };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            scan_curated_shortcuts(&path, depth + 1, out, seen);
            continue;
        }
        if !path.extension().and_then(|s| s.to_str()).is_some_and(|e| e.eq_ignore_ascii_case("lnk")) {
            continue;
        }
        let Some(stem) = path.file_stem().and_then(|s| s.to_str()) else { continue };
        let Some((display, category)) = classify_curated_shortcut(stem) else { continue };
        let target_str = path.to_string_lossy().to_string();
        if !target_exists(&target_str) {
            continue;
        }
        let key = display.to_ascii_lowercase();
        if !seen.insert(key.clone()) {
            continue;
        }
        out.push(AppEntry {
            id: format!("app:{key}"),
            name: display,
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

// -------------------- Hit Zones & State --------------------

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
    last_scan: Option<Instant>,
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
    cursor_norm: f32,
    selected_search: usize,
    icons: IconAtlas,
    text: TextCache,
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
            last_scan: None,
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
            cursor_norm: 0.5,
            selected_search: 0,
            icons: IconAtlas::new(),
            text: TextCache::default(),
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

    fn refresh_catalog_if_stale(&mut self, force: bool) {
        if !force {
            if let Some(last) = self.last_scan {
                if last.elapsed() < Duration::from_secs(15) {
                    return;
                }
            }
        }
        self.last_scan = Some(Instant::now());
        self.pinned = pinned_defaults();
        self.apps.clear();
        let mut seen = HashSet::new();
        for p in &self.pinned {
            seen.insert(p.name.to_ascii_lowercase());
            if let Some(first) = p.name.split_whitespace().next() {
                seen.insert(first.to_ascii_lowercase());
            }
        }

        // 1. NVIDIA App verified Games & Creative apps (primary source!)
        load_nvidia_apps(&mut self.apps, &mut seen);

        // 2. Lean curated daily apps from Start Menu / Desktop
        for key in ["ProgramData", "APPDATA"] {
            if let Ok(base) = std::env::var(key) {
                let dir = PathBuf::from(base).join("Microsoft").join("Windows").join("Start Menu").join("Programs");
                scan_curated_shortcuts(&dir, 0, &mut self.apps, &mut seen);
            }
        }
        if let Ok(profile) = std::env::var("USERPROFILE") {
            scan_curated_shortcuts(&PathBuf::from(profile).join("Desktop"), 0, &mut self.apps, &mut seen);
        }
        scan_curated_shortcuts(Path::new(r"C:\Users\Public\Desktop"), 0, &mut self.apps, &mut seen);

        // 3. Clean Essentials (only truly useful system apps)
        let essentials: [(&str, &str, Category); 7] = [
            ("NitroSense", r"shell:AppsFolder\ULICTekInc.NitroSenseforNotebook_nt9dgb7efx6bt!NitroSense", Category::Essentials),
            ("Settings", "ms-settings:", Category::Essentials),
            ("Task Manager", "taskmgr.exe", Category::Essentials),
            ("File Explorer", "explorer.exe", Category::Essentials),
            ("Terminal", "wt.exe", Category::Create),
            ("Calculator", "calc.exe", Category::Essentials),
            ("Notepad", "notepad.exe", Category::Create),
        ];
        for (name, target, cat) in essentials {
            if target_exists(target) && seen.insert(name.to_ascii_lowercase()) {
                self.apps.push(AppEntry {
                    id: format!("sys:{}", name.to_ascii_lowercase()),
                    name: name.into(),
                    target: target.into(),
                    category: cat,
                    badge_color: 0x64748B,
                    badge_code: "ES",
                });
            }
        }

        self.apps.sort_by(|a, b| a.name.to_ascii_lowercase().cmp(&b.name.to_ascii_lowercase()));

        // Auto-purge deleted/uninstalled apps from Most Used history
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
                    category: Category::Essentials,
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
                    score += (self.usage.get(&app.id).copied().unwrap_or(0) as i32 * 18).min(180);
                    if app.id.starts_with("pin:") { score += 35; }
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
            if self.current_results.is_empty() { 184.0 } else { 88.0 + self.current_results.len() as f32 * 48.0 + 16.0 }
        } else {
            let most_used_h = if self.current_most_used.is_empty() { 0.0 } else { 48.0 };
            let drawer_h = if self.active_category.is_some() {
                if self.current_drawer.is_empty() { 80.0 } else { 24.0 + ((self.current_drawer.len() + 2) / 3) as f32 * 48.0 + 16.0 }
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
            // 16ms = silky 60 FPS, low CPU on any laptop
            unsafe { let _ = SetTimer(Some(self.hwnd), TIMER_SPRING, 16, None); }
            self.timer_on = true;
        }
    }

    fn stop_timer(&mut self) {
        if self.timer_on && !self.hwnd.0.is_null() {
            unsafe { let _ = KillTimer(Some(self.hwnd), TIMER_SPRING); }
            self.timer_on = false;
        }
    }

    fn open(&mut self) {
        self.refresh_catalog_if_stale(false);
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

        self.open_spring = Spring::at(0.25);
        self.open_spring.target = 1.0;
        let th = self.target_height();
        self.height_spring = Spring::at(th - 12.0);
        self.height_spring.target = th;
        self.drawer_spring = Spring::at(0.0);
        for s in &mut self.cat_springs { *s = Spring::at(0.0); }
        for s in &mut self.pin_springs { *s = Spring::at(0.0); }
        for s in &mut self.item_springs { *s = Spring::at(0.0); }

        self.render();
        unsafe {
            let _ = SetWindowPos(self.hwnd, Some(HWND_TOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
            let _ = BringWindowToTop(self.hwnd);
            let _ = SetForegroundWindow(self.hwnd);
            let _ = SetFocus(Some(self.hwnd));
        }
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
            self.refresh_catalog_if_stale(true);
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

        if self.closing && self.open_spring.value <= 0.04 {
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
    ) {
        if !app.target.is_empty() {
            if let Some(bmp) = self.icons.get(target, gen, &app.target, 64) {
                unsafe {
                    target.DrawBitmap(&bmp, Some(&rect), alpha, D2D1_BITMAP_INTERPOLATION_MODE_LINEAR, None);
                }
                return;
            }
        }
        fill_rr(target, brush, rect, R_INNER, app.badge_color, 0.24 * alpha);
        stroke_rr(target, brush, rect, R_INNER, app.badge_color, 0.70 * alpha, 1.0);
        self.text.draw(target, dwrite, brush, app.badge_code, rect, 11.0, true, false, DWRITE_TEXT_ALIGNMENT_CENTER, 0xFFFFFF, alpha);
    }

    fn render(&mut self) {
        let Some((_, dwrite, target, brush, gen)) = d2d_shared::acquire() else { return };
        let scale = self.dpi as f32 / 96.0;
        let logical_h = self.height_spring.value.clamp(120.0, 580.0);
        let px_w = (HUB_W * scale).round() as i32;
        let px_h = ((logical_h + 20.0) * scale).round() as i32;
        if !self.ensure_dib(px_w, px_h) { return; }

        let bind_rect = RECT { left: 0, top: 0, right: px_w, bottom: px_h };
        if unsafe { target.BindDC(self.mem_dc, &bind_rect) }.is_err() {
            d2d_shared::invalidate_target();
            return;
        }

        let pal = palette_for(self.theme, self.mica_accent);
        let a = self.open_spring.value.clamp(0.0, 1.0);
        let y_off = (1.0 - a) * 10.0;
        self.rects.clear();

        unsafe {
            target.BeginDraw();
            target.SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
            target.SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE);
            target.SetTransform(&Matrix3x2 { M11: scale, M12: 0.0, M21: 0.0, M22: scale, M31: 0.0, M32: y_off * scale });
            target.Clear(Some(&D2D1_COLOR_F { r: 0.0, g: 0.0, b: 0.0, a: 0.0 }));
        }

        let shell_r = D2D_RECT_F { left: 8.0, top: 8.0, right: HUB_W - 8.0, bottom: logical_h - 4.0 };
        fill_rr(&target, &brush, offset_r(shell_r, 0.0, 4.0), R_OUTER, 0x000000, 0.40 * a);
        fill_rr(&target, &brush, shell_r, R_OUTER, pal.shell_bg, 0.94 * a);
        if self.theme == THEME_PRISM {
            draw_optical_prism_effects(&target, &brush, shell_r, R_OUTER, a, self.cursor_norm);
        } else {
            stroke_rr(&target, &brush, shell_r, R_OUTER, pal.rim, 0.22 * a, 1.0);
            let spec = color_f(pal.rim, 0.34 * a);
            unsafe {
                brush.SetColor(&spec);
                target.DrawLine(Vector2 { X: shell_r.left + 16.0, Y: shell_r.top + 1.0 }, Vector2 { X: shell_r.right - 16.0, Y: shell_r.top + 1.0 }, &brush, 1.0, None);
            }
        }

        // Search bar
        let bar_r = D2D_RECT_F { left: PAD + 8.0, top: PAD + 8.0, right: HUB_W - PAD - 8.0, bottom: PAD + 56.0 };
        fill_rr(&target, &brush, bar_r, R_INNER, pal.card_bg, 0.96 * a);
        stroke_rr(&target, &brush, bar_r, R_INNER, pal.accent, 0.55 * a, 1.35);

        let gx = bar_r.left + 20.0;
        let gy = (bar_r.top + bar_r.bottom) * 0.5;
        let gc = color_f(pal.text_dim, 0.92 * a);
        unsafe {
            brush.SetColor(&gc);
            target.DrawEllipse(&D2D1_ELLIPSE { point: Vector2 { X: gx - 1.5, Y: gy - 1.5 }, radiusX: 5.8, radiusY: 5.8 }, &brush, 1.6, None);
            target.DrawLine(Vector2 { X: gx + 2.8, Y: gy + 2.8 }, Vector2 { X: gx + 7.2, Y: gy + 7.2 }, &brush, 1.7, None);
        }

        let theme_r = D2D_RECT_F { left: bar_r.right - 88.0, top: bar_r.top + 8.0, right: bar_r.right - 8.0, bottom: bar_r.bottom - 8.0 };
        let icons_r = D2D_RECT_F { left: theme_r.left - 96.0, top: bar_r.top + 8.0, right: theme_r.left - 8.0, bottom: bar_r.bottom - 8.0 };
        self.rects.push((Hit::ThemeBtn, theme_r));
        self.rects.push((Hit::IconsBtn, icons_r));

        let icons_hov = self.hovered == Hit::IconsBtn;
        fill_rr(&target, &brush, icons_r, R_INNER, if !self.icons_visible { pal.pill_active_bg } else if icons_hov { pal.card_hover } else { pal.shell_bg }, 0.92 * a);
        stroke_rr(&target, &brush, icons_r, R_INNER, pal.rim, 0.18 * a, 1.0);
        self.text.draw(&target, &dwrite, &brush, if self.icons_visible { "Icons: On" } else { "Icons: Off" }, icons_r, 11.0, true, false, DWRITE_TEXT_ALIGNMENT_CENTER, if !self.icons_visible { pal.pill_active_fg } else { pal.text_dim }, a);

        let theme_hov = self.hovered == Hit::ThemeBtn;
        fill_rr(&target, &brush, theme_r, R_INNER, if theme_hov { pal.card_hover } else { pal.shell_bg }, 0.92 * a);
        stroke_rr(&target, &brush, theme_r, R_INNER, pal.accent, (if theme_hov { 0.70 } else { 0.30 }) * a, 1.0);
        self.text.draw(&target, &dwrite, &brush, theme_name(self.theme), theme_r, 11.0, true, false, DWRITE_TEXT_ALIGNMENT_CENTER, pal.text, a);

        let text_r = D2D_RECT_F { left: bar_r.left + 40.0, top: bar_r.top, right: icons_r.left - 12.0, bottom: bar_r.bottom };
        if self.query.is_empty() {
            self.text.draw(&target, &dwrite, &brush, "Quick launch, calculate, or hover a category...", text_r, 14.0, false, false, DWRITE_TEXT_ALIGNMENT_LEADING, pal.text_dim, 0.90 * a);
        } else {
            let shown = format!("{}|", self.query);
            let mono = self.query.chars().any(|c| c.is_ascii_digit());
            self.text.draw(&target, &dwrite, &brush, &shown, text_r, 14.5, false, mono, DWRITE_TEXT_ALIGNMENT_LEADING, pal.text, a);
        }

        let body_y = bar_r.bottom + 16.0;
        if !self.query.trim().is_empty() {
            let results = self.current_results.clone();
            if results.is_empty() {
                let er = D2D_RECT_F { left: PAD + 8.0, top: body_y, right: HUB_W - PAD - 8.0, bottom: body_y + 80.0 };
                fill_rr(&target, &brush, er, R_INNER, pal.card_bg, 0.60 * a);
                stroke_rr(&target, &brush, er, R_INNER, pal.rim, 0.14 * a, 1.0);
                self.text.draw(&target, &dwrite, &brush, "No installed app matches that query", D2D_RECT_F { left: er.left, top: er.top + 16.0, right: er.right, bottom: er.top + 40.0 }, 13.5, true, false, DWRITE_TEXT_ALIGNMENT_CENTER, pal.text, a);
                self.text.draw(&target, &dwrite, &brush, "Try another name, type math (e.g. 1920/1080), or press Esc", D2D_RECT_F { left: er.left, top: er.top + 42.0, right: er.right, bottom: er.top + 64.0 }, 11.2, false, false, DWRITE_TEXT_ALIGNMENT_CENTER, pal.text_dim, a);
            } else {
                for (idx, app) in results.iter().enumerate() {
                    let row_y = body_y + idx as f32 * 48.0;
                    let row_r = D2D_RECT_F { left: PAD + 8.0, top: row_y, right: HUB_W - PAD - 8.0, bottom: row_y + 42.0 };
                    self.rects.push((Hit::SearchItem(idx), row_r));
                    let t = self.item_springs.get(idx).map(|s| s.value).unwrap_or(0.0);
                    let focused = idx == self.selected_search;
                    fill_rr(&target, &brush, row_r, R_INNER, if t > 0.1 || focused { pal.card_hover } else { pal.card_bg }, (0.50 + 0.46 * t) * a);
                    if focused || t > 0.08 {
                        stroke_rr(&target, &brush, row_r, R_INNER, pal.accent, (if focused { 0.85 } else { 0.45 * t }) * a, if focused { 1.4 } else { 1.0 });
                    }
                    let icon_r = D2D_RECT_F { left: row_r.left + 8.0, top: row_r.top + 7.0, right: row_r.left + 36.0, bottom: row_r.bottom - 7.0 };
                    self.draw_app_icon(&target, &dwrite, &brush, gen, app, icon_r, a);
                    self.text.draw(&target, &dwrite, &brush, &app.name, D2D_RECT_F { left: icon_r.right + 12.0, top: row_r.top, right: row_r.right - 120.0, bottom: row_r.bottom }, 13.5, focused || t > 0.3, app.id == "math", DWRITE_TEXT_ALIGNMENT_LEADING, pal.text, a);
                    self.text.draw(&target, &dwrite, &brush, if app.id == "math" { "Result" } else { app.category.label() }, D2D_RECT_F { left: row_r.right - 116.0, top: row_r.top, right: row_r.right - 12.0, bottom: row_r.bottom }, 11.0, false, false, DWRITE_TEXT_ALIGNMENT_TRAILING, pal.text_dim, a);
                }
            }
        } else {
            self.text.draw(&target, &dwrite, &brush, "PINNED", D2D_RECT_F { left: PAD + 8.0, top: body_y, right: 200.0, bottom: body_y + 14.0 }, 10.0, true, false, DWRITE_TEXT_ALIGNMENT_LEADING, pal.text_dim, 0.9 * a);
            self.text.draw(&target, &dwrite, &brush, "Ctrl+Shift+Space", D2D_RECT_F { left: HUB_W - 180.0, top: body_y, right: HUB_W - PAD - 8.0, bottom: body_y + 14.0 }, 10.0, false, true, DWRITE_TEXT_ALIGNMENT_TRAILING, pal.text_dim, 0.72 * a);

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
                fill_rr(&target, &brush, tr, R_INNER, if t > 0.15 { pal.card_hover } else { pal.card_bg }, (0.86 + 0.12 * t) * a);
                stroke_rr(&target, &brush, tr, R_INNER, if t > 0.15 { pal.accent } else { pal.rim }, (0.10 + 0.42 * t) * a, if t > 0.2 { 1.25 } else { 1.0 });
                let cx = (tr.left + tr.right) * 0.5;
                let half = 17.0 + t * 2.5;
                let icon_r = D2D_RECT_F { left: cx - half, top: tr.top + 30.0 - half, right: cx + half, bottom: tr.top + 30.0 + half };
                self.draw_app_icon(&target, &dwrite, &brush, gen, app, icon_r, a);
                self.text.draw(&target, &dwrite, &brush, &app.name, D2D_RECT_F { left: tr.left + 4.0, top: tr.top + 56.0, right: tr.right - 4.0, bottom: tr.bottom - 6.0 }, 11.2, t > 0.3, false, DWRITE_TEXT_ALIGNMENT_CENTER, pal.text, a);
            }

            let mut next_y = pin_y + tile_h + 16.0;
            if !self.current_most_used.is_empty() {
                let most_copy = self.current_most_used.clone();
                self.text.draw(&target, &dwrite, &brush, "MOST USED", D2D_RECT_F { left: PAD + 8.0, top: next_y + 6.0, right: PAD + 88.0, bottom: next_y + 28.0 }, 9.8, true, false, DWRITE_TEXT_ALIGNMENT_LEADING, pal.text_dim, 0.9 * a);
                let mut mx = PAD + 92.0;
                for (i, app) in most_copy.iter().enumerate() {
                    let mw = 138.0;
                    let mr = D2D_RECT_F { left: mx, top: next_y + 2.0, right: (mx + mw).min(HUB_W - PAD - 8.0), bottom: next_y + 34.0 };
                    self.rects.push((Hit::MostUsed(i), mr));
                    let hov = self.hovered == Hit::MostUsed(i);
                    fill_rr(&target, &brush, mr, R_INNER, if hov { pal.card_hover } else { pal.card_bg }, 0.88 * a);
                    stroke_rr(&target, &brush, mr, R_INNER, if hov { pal.accent } else { pal.rim }, (if hov { 0.45 } else { 0.12 }) * a, 1.0);
                    let mini_r = D2D_RECT_F { left: mr.left + 6.0, top: mr.top + 6.0, right: mr.left + 26.0, bottom: mr.bottom - 6.0 };
                    self.draw_app_icon(&target, &dwrite, &brush, gen, app, mini_r, a);
                    self.text.draw(&target, &dwrite, &brush, &app.name, D2D_RECT_F { left: mini_r.right + 8.0, top: mr.top, right: mr.right - 8.0, bottom: mr.bottom }, 11.2, hov, false, DWRITE_TEXT_ALIGNMENT_LEADING, pal.text, a);
                    mx += mw + 8.0;
                }
                next_y += 48.0;
            }

            self.text.draw(&target, &dwrite, &brush, "CATEGORIES  \u{00B7}  HOVER TO EXPAND", D2D_RECT_F { left: PAD + 8.0, top: next_y, right: 380.0, bottom: next_y + 14.0 }, 10.0, true, false, DWRITE_TEXT_ALIGNMENT_LEADING, pal.text_dim, 0.9 * a);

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
                fill_rr(&target, &brush, cr, R_INNER, if is_active { pal.pill_active_bg } else if t > 0.1 { pal.card_hover } else { pal.card_bg }, (0.88 + 0.12 * t) * a);
                stroke_rr(&target, &brush, cr, R_INNER, if is_active { pal.accent } else { pal.rim }, (0.14 + 0.45 * t) * a, if is_active { 1.3 } else { 1.0 });
                self.text.draw(&target, &dwrite, &brush, cat.label(), cr, 12.0, is_active || t > 0.3, false, DWRITE_TEXT_ALIGNMENT_CENTER, if is_active { pal.pill_active_fg } else { pal.text }, a);
            }

            let d_alpha = self.drawer_spring.value.clamp(0.0, 1.0) * a;
            if d_alpha > 0.04 {
                let drawer_top = cat_y + cat_h + 12.0;
                if self.current_drawer.is_empty() {
                    let er = D2D_RECT_F { left: PAD + 8.0, top: drawer_top, right: HUB_W - PAD - 8.0, bottom: drawer_top + 48.0 };
                    fill_rr(&target, &brush, er, R_INNER, pal.card_bg, 0.60 * d_alpha);
                    self.text.draw(&target, &dwrite, &brush, "No installed apps detected in this category", er, 11.8, false, false, DWRITE_TEXT_ALIGNMENT_CENTER, pal.text_dim, d_alpha);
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
                        let iy = drawer_top + row as f32 * (row_h + 8.0) + (1.0 - self.drawer_spring.value.clamp(0.0, 1.0)) * 8.0;
                        if iy + row_h > logical_h - 6.0 { continue; }
                        let ir = D2D_RECT_F { left: ix, top: iy, right: ix + col_w, bottom: iy + row_h };
                        self.rects.push((Hit::DrawerItem(idx), ir));
                        let ht = self.item_springs[idx].value;
                        fill_rr(&target, &brush, ir, R_INNER, if ht > 0.15 { pal.card_hover } else { pal.card_bg }, (0.76 + 0.22 * ht) * d_alpha);
                        stroke_rr(&target, &brush, ir, R_INNER, if ht > 0.15 { pal.accent } else { pal.rim }, (0.12 + 0.42 * ht) * d_alpha, 1.0);
                        let icon_r = D2D_RECT_F { left: ir.left + 8.0, top: ir.top + 7.0, right: ir.left + 34.0, bottom: ir.bottom - 7.0 };
                        self.draw_app_icon(&target, &dwrite, &brush, gen, app, icon_r, d_alpha);
                        self.text.draw(&target, &dwrite, &brush, &app.name, D2D_RECT_F { left: icon_r.right + 10.0, top: ir.top, right: ir.right - 8.0, bottom: ir.bottom }, 12.0, ht > 0.3, false, DWRITE_TEXT_ALIGNMENT_LEADING, pal.text, d_alpha);
                    }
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
        let new_norm = (x / HUB_W).clamp(0.0, 1.0);
        let prism_moved = self.theme == THEME_PRISM && (new_norm - self.cursor_norm).abs() > 0.015;
        self.cursor_norm = new_norm;

        let hit = self.hit_test(x, y);
        let mut changed = hit != self.hovered || prism_moved;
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
                self.theme = (self.theme + 1) % 4;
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

fn offset_r(r: D2D_RECT_F, dx: f32, dy: f32) -> D2D_RECT_F {
    D2D_RECT_F { left: r.left + dx, top: r.top + dy, right: r.right + dx, bottom: r.bottom + dy }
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
                && state.opened_at.elapsed() > Duration::from_millis(280)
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
        WM_LBUTTONDOWN => {
            let _ = SetFocus(Some(hwnd));
            LRESULT(0)
        }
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
                100, 100, 712, 300, None, None, Some(hinst), None,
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

Write-Host "[2/6] Optimizing compact in-taskbar Apple Dock with Optical Prism & 0% idle CPU (mac_dock.rs)..." -ForegroundColor Cyan
$macDockRs = @'
//! Compact macOS-style Liquid Glass / Optical Prism Dock seated directly inside the taskbar.
//! - 30px resting icons in a 42px capsule anchored to screen bottom; magnifies upward on hover.
//! - Zero-redraw idle signature check + cached DirectWrite formats + 60 FPS auto-sleep timer.
//! - Auto-scrubs uninstalled apps; scroll wheel or right-click adjusts magnification live.

use crate::app_icons::{target_exists, IconAtlas};
use crate::d2d_shared;
use crate::search_hub::{
    color_f, data_dir, draw_optical_prism_effects, load_theme, windows_accent_rgb, THEME_MICA,
    THEME_NITRO, THEME_PRISM,
};
use crate::shell_icons::shell_open;
use crate::strings::to_wide;
use std::collections::HashSet;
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

// Compact in-taskbar dimensions (~65% fewer software pixels than Build 3!)
const CANVAS_W: f32 = 760.0;
const CANVAS_H: f32 = 104.0;
const BASE_ICON: f32 = 30.0;
const ICON_GAP: f32 = 8.0;
const DOCK_PAD_X: f32 = 12.0;
const DOCK_H: f32 = 42.0;
const DOCK_RADIUS: f32 = 12.0;

#[derive(Clone, Copy)]
pub struct DockConfig {
    pub enabled: bool,
    pub zoom: f32,
    pub auto_hide: bool,
}

impl Default for DockConfig {
    fn default() -> Self {
        Self { enabled: true, zoom: 1.60, auto_hide: true }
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
    App { target: String, match_exe: String, hwnd: Option<HWND> },
    Running { hwnd: HWND },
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
            action: DockAction::App { target: target.into(), match_exe: match_exe.to_ascii_lowercase(), hwnd: None },
            running: false,
            focused: false,
            scale: Spring::at(1.0),
            bounce: Spring::at(0.0),
        }
    }

    fn is_divider(&self) -> bool { matches!(self.action, DockAction::Divider) }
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
    let ok = unsafe { QueryFullProcessImageNameW(h, PROCESS_NAME_WIN32, PWSTR(buf.as_mut_ptr()), &mut len) }.is_ok();
    unsafe { let _ = CloseHandle(h); }
    if !ok || len == 0 { return None; }
    Some(String::from_utf16_lossy(&buf[..len as usize]))
}

struct EnumCtx {
    own_pid: u32,
    fg: HWND,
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
    let mut cls_buf = [0u16; 64];
    let clen = GetClassNameW(hwnd, &mut cls_buf) as usize;
    let cls = String::from_utf16_lossy(&cls_buf[..clen]);
    if matches!(cls.as_str(), "Progman" | "WorkerW" | "Shell_TrayWnd" | "Windows.UI.Core.CoreWindow") {
        return BOOL(1);
    }
    let mut tbuf = vec![0u16; (tlen + 1) as usize];
    let got = GetWindowTextW(hwnd, &mut tbuf) as usize;
    let title = String::from_utf16_lossy(&tbuf[..got]).trim().to_string();
    if title.is_empty() || title == "Program Manager" { return BOOL(1); }
    let Some(exe_path) = process_exe_path(pid) else { return BOOL(1); };
    let exe_name = Path::new(&exe_path).file_name().and_then(|s| s.to_str()).unwrap_or("").to_ascii_lowercase();
    if matches!(
        exe_name.as_str(),
        "textinputhost.exe" | "searchhost.exe" | "startmenuexperiencehost.exe"
            | "shellexperiencehost.exe" | "lockapp.exe" | "wallpaperengine1.runtime.exe"
            | "applicationframehost.exe"
    ) {
        return BOOL(1);
    }
    ctx.out.push(RunningWin { hwnd, title, exe_path, exe_name, focused: hwnd == ctx.fg });
    BOOL(1)
}

fn foreground_is_maximized(own_hwnd: HWND) -> bool {
    unsafe {
        let fg = GetForegroundWindow();
        if fg.0.is_null() || fg == own_hwnd { return false; }
        let mut cls_buf = [0u16; 64];
        let clen = GetClassNameW(fg, &mut cls_buf) as usize;
        let cls = String::from_utf16_lossy(&cls_buf[..clen]);
        if matches!(cls.as_str(), "Progman" | "WorkerW" | "Shell_TrayWnd" | "WallpaperEngine1SearchHub" | "WallpaperEngine1SmartHud") {
            return false;
        }
        IsZoomed(fg).as_bool()
    }
}

struct DockInner {
    hwnd: HWND,
    cfg: DockConfig,
    theme: u8,
    mica_accent: u32,
    dpi: u32,
    items: Vec<DockItem>,
    icons: IconAtlas,
    label_fmt: Option<IDWriteTextFormat>,
    hovering: bool,
    mouse_x: f32,
    hovered_idx: Option<usize>,
    reveal: Spring,
    label_alpha: Spring,
    toast_text: String,
    toast_until: Option<Instant>,
    last_sig: u64,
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
            label_fmt: None,
            hovering: false,
            mouse_x: CANVAS_W * 0.5,
            hovered_idx: None,
            reveal: Spring::at(1.0),
            label_alpha: Spring::at(0.0),
            toast_text: String::new(),
            toast_until: None,
            last_sig: 0,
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
        candidates
            .into_iter()
            .filter(|(_, target, _)| target_exists(target))
            .map(|(n, t, exe)| DockItem::pinned(n, t, exe))
            .collect()
    }

    fn rebuild_items(&mut self) -> u64 {
        let mut ctx = EnumCtx { own_pid: std::process::id(), fg: unsafe { GetForegroundWindow() }, out: Vec::new() };
        unsafe { let _ = EnumWindows(Some(enum_windows_cb), LPARAM((&mut ctx as *mut EnumCtx) as isize)); }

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
        let mut sig: u64 = (self.theme as u64) << 56 | ((self.cfg.zoom * 100.0) as u64) << 40;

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
                    sig = sig.wrapping_mul(31).wrapping_add(rw.hwnd.0 as usize as u64 ^ if rw.focused { 1 } else { 0 });
                }
            }
        }

        let mut extras: Vec<DockItem> = Vec::new();
        let mut seen_extra = HashSet::new();
        for rw in ctx.out {
            if matched_exes.contains(&rw.exe_name) || !seen_extra.insert(rw.exe_name.clone()) { continue; }
            if extras.len() >= 5 { break; }
            let display = Path::new(&rw.exe_path).file_stem().and_then(|s| s.to_str()).unwrap_or(&rw.title).to_string();
            let clean_name = if display.eq_ignore_ascii_case("code") {
                "VS Code".into()
            } else if display.eq_ignore_ascii_case("windowsterminal") {
                "Terminal".into()
            } else if display.eq_ignore_ascii_case("wallpaperengine1") {
                "Wallpaper Engine".into()
            } else {
                display
            };
            sig = sig.wrapping_mul(31).wrapping_add(rw.hwnd.0 as usize as u64 ^ if rw.focused { 3 } else { 0 });
            let (sc, bn) = find_springs(&rw.exe_path);
            extras.push(DockItem {
                name: clean_name,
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
        let (sc, bn) = find_springs("Search Hub");
        list.push(DockItem { name: "Search Hub".into(), icon_path: String::new(), action: DockAction::SearchHub, running: false, focused: false, scale: sc, bounce: bn });

        self.items = list;
        sig
    }

    fn position_window(&mut self) {
        self.dpi = unsafe { GetDpiForWindow(self.hwnd) }.max(96);
        let scale = self.dpi as f32 / 96.0;
        let mut cur = POINT::default();
        let _ = unsafe { GetCursorPos(&mut cur) };
        let hmon = unsafe { MonitorFromPoint(cur, MONITOR_DEFAULTTONEAREST) };
        let mut mi = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
        let _ = unsafe { GetMonitorInfoW(hmon, &mut mi) };
        let mon_w = mi.rcMonitor.right - mi.rcMonitor.left;
        let px_w = (CANVAS_W * scale).round() as i32;
        let px_h = (CANVAS_H * scale).round() as i32;
        // Anchored directly to the bottom edge INSIDE the Windows taskbar slot!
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
            unsafe { let _ = ShowWindow(self.hwnd, SW_HIDE); }
            self.free_dib();
        } else {
            self.position_window();
            self.last_sig = self.rebuild_items();
            unsafe { let _ = ShowWindow(self.hwnd, SW_SHOWNOACTIVATE); }
            self.start_anim();
        }
    }

    fn show_toast(&mut self, msg: String) {
        self.toast_text = msg;
        self.toast_until = Some(Instant::now() + std::time::Duration::from_millis(1200));
        self.start_anim();
    }

    /// Strict zero-redraw idle check: skips rendering completely when nothing changed.
    fn poll_housekeeping(&mut self) {
        if !self.cfg.enabled || self.hovering { return; }
        let new_theme = load_theme();
        let new_cfg = load_dock_config();
        if new_theme != self.theme || (new_cfg.zoom - self.cfg.zoom).abs() > 0.01 || new_cfg.enabled != self.cfg.enabled {
            self.reload_config();
            return;
        }
        let max_fg = self.cfg.auto_hide && foreground_is_maximized(self.hwnd);
        let want_rev = if max_fg { 0.0 } else { 1.0 };
        let sig = self.rebuild_items() ^ if max_fg { 0xA5A5 } else { 0 };
        if sig != self.last_sig || (self.reveal.target - want_rev).abs() > 0.01 {
            self.last_sig = sig;
            self.reveal.target = want_rev;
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
            base_w += if it.is_divider() { 5.0 } else { BASE_ICON };
        }
        let start_x = (CANVAS_W - base_w) * 0.5 + DOCK_PAD_X;
        let mut cursor_x = start_x;
        let radius = 98.0_f32;
        let max_zoom = self.cfg.zoom.clamp(1.0, 2.0);

        for it in &mut self.items {
            let w = if it.is_divider() { 5.0 } else { BASE_ICON };
            let center = cursor_x + w * 0.5;
            if self.hovering && !it.is_divider() && self.reveal.value > 0.5 {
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
            target.DrawText(&wide, fmt, &rect, brush, D2D1_DRAW_TEXT_OPTIONS_CLIP, DWRITE_MEASURING_MODE_NATURAL);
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

        let (glass_bg, accent, rim) = match self.theme {
            THEME_NITRO => (0x0E0A0C_u32, 0xE53935_u32, 0xFF6B66_u32),
            THEME_MICA => (0x12161E_u32, self.mica_accent, self.mica_accent),
            THEME_PRISM => (0x090B10_u32, 0x38BDF8_u32, 0x93C5FD_u32),
            _ => (0x0B0C0F_u32, 0xFFFFFF_u32, 0xFFFFFF_u32),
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
            // Whisper-thin edge sensor inside bottom edge when auto-hidden
            fill_rr(&target, &brush, D2D_RECT_F { left: CANVAS_W * 0.5 - 120.0, top: CANVAS_H - 12.0, right: CANVAS_W * 0.5 + 120.0, bottom: CANVAS_H }, 6.0, glass_bg, 0.02);
            fill_rr(&target, &brush, D2D_RECT_F { left: CANVAS_W * 0.5 - 52.0, top: CANVAS_H - 5.0, right: CANVAS_W * 0.5 + 52.0, bottom: CANVAS_H - 1.5 }, 2.0, rim, 0.45);
        } else {
            let mut total_w = DOCK_PAD_X * 2.0;
            for (idx, it) in self.items.iter().enumerate() {
                if idx > 0 { total_w += ICON_GAP; }
                total_w += if it.is_divider() { 5.0 } else { BASE_ICON * it.scale.value };
            }
            let total_w = total_w.min(CANVAS_W - 16.0);
            let slide_y = (1.0 - rev) * 52.0;
            let dock_bottom = CANVAS_H - 3.0 + slide_y;
            let dock_top = dock_bottom - DOCK_H;
            let dock_left = (CANVAS_W - total_w) * 0.5;
            let dock_right = dock_left + total_w;
            let dock_r = D2D_RECT_F { left: dock_left, top: dock_top, right: dock_right, bottom: dock_bottom };

            // Solid optical glass capsule cleanly seated inside the taskbar slot
            fill_rr(&target, &brush, dock_r, DOCK_RADIUS, glass_bg, 0.90 * rev);
            if self.theme == THEME_PRISM {
                let norm = ((self.mouse_x - dock_left) / total_w.max(1.0)).clamp(0.0, 1.0);
                draw_optical_prism_effects(&target, &brush, dock_r, DOCK_RADIUS, rev, if self.hovering { norm } else { 0.5 });
            } else {
                stroke_rr(&target, &brush, dock_r, DOCK_RADIUS, rim, 0.24 * rev, 1.0);
                let cx = if self.hovering { self.mouse_x.clamp(dock_r.left + 24.0, dock_r.right - 24.0) } else { CANVAS_W * 0.5 };
                let c = color_f(accent, (if self.hovering { 0.55 } else { 0.28 }) * rev);
                unsafe {
                    brush.SetColor(&c);
                    target.DrawLine(
                        Vector2 { X: (cx - 48.0).max(dock_r.left + 14.0), Y: dock_r.top + 1.0 },
                        Vector2 { X: (cx + 48.0).min(dock_r.right - 14.0), Y: dock_r.top + 1.0 },
                        &brush, 1.2, None,
                    );
                }
            }

            let mut x = dock_left + DOCK_PAD_X;
            let icon_baseline = dock_bottom - 7.0;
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
                let sc = self.items[i].scale.value;
                let bounce_y = self.items[i].bounce.value.max(0.0);
                let sz = BASE_ICON * sc;
                let left = x;
                let right = x + sz;
                let bottom = icon_baseline - (sc - 1.0) * 10.0 - bounce_y;
                let top = bottom - sz;
                let ir = D2D_RECT_F { left, top, right, bottom };
                self.item_rects.push((i, D2D_RECT_F { left: left - 3.0, top: top - 4.0, right: right + 3.0, bottom: dock_bottom + 2.0 }));

                if matches!(self.items[i].action, DockAction::SearchHub) {
                    fill_rr(&target, &brush, ir, 8.0, 0x1B202A, 0.96 * rev);
                    stroke_rr(&target, &brush, ir, 8.0, accent, 0.55 * rev, 1.1);
                    let cx = (ir.left + ir.right) * 0.5;
                    let cy = (ir.top + ir.bottom) * 0.5;
                    let r = sz * 0.20;
                    let wc = color_f(0xFFFFFF, rev);
                    unsafe {
                        brush.SetColor(&wc);
                        target.DrawEllipse(&D2D1_ELLIPSE { point: Vector2 { X: cx - r * 0.2, Y: cy - r * 0.2 }, radiusX: r, radiusY: r }, &brush, 1.6, None);
                        target.DrawLine(Vector2 { X: cx + r * 0.45, Y: cy + r * 0.45 }, Vector2 { X: cx + r * 1.15, Y: cy + r * 1.15 }, &brush, 1.8, None);
                    }
                } else {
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

                if self.items[i].running {
                    let cx = (left + right) * 0.5;
                    let dw = if self.items[i].focused { 10.0 } else { 4.0 };
                    fill_rr(&target, &brush, D2D_RECT_F { left: cx - dw * 0.5, top: dock_bottom - 4.5, right: cx + dw * 0.5, bottom: dock_bottom - 2.0 }, 1.5, if self.items[i].focused { accent } else { 0xD0D5DD }, (if self.items[i].focused { 0.95 } else { 0.65 }) * rev);
                }
                if self.hovered_idx == Some(i) {
                    hovered_label = Some((self.items[i].name.clone(), (left + right) * 0.5, top - 6.0));
                }
                x += sz + ICON_GAP;
            }

            let la = self.label_alpha.value.clamp(0.0, 1.0) * rev;
            if let Some((text, cx, bottom_y)) = hovered_label {
                if la > 0.05 && !text.is_empty() {
                    let pw = (text.len() as f32 * 7.2 + 20.0).clamp(58.0, 176.0);
                    let ph = 22.0;
                    let pr = D2D_RECT_F {
                        left: (cx - pw * 0.5).clamp(6.0, CANVAS_W - pw - 6.0),
                        top: (bottom_y - ph).max(2.0),
                        right: (cx + pw * 0.5).clamp(pw + 6.0, CANVAS_W - 6.0),
                        bottom: bottom_y.max(24.0),
                    };
                    fill_rr(&target, &brush, pr, 8.0, glass_bg, 0.94 * la);
                    stroke_rr(&target, &brush, pr, 8.0, rim, 0.25 * la, 1.0);
                    self.draw_label(&target, &dwrite, &brush, &text, pr, 0xF5F6F8, la);
                }
            }

            if !self.toast_text.is_empty() {
                let tw = 152.0;
                let tr = D2D_RECT_F { left: CANVAS_W * 0.5 - tw * 0.5, top: 2.0, right: CANVAS_W * 0.5 + tw * 0.5, bottom: 25.0 };
                fill_rr(&target, &brush, tr, 8.0, glass_bg, 0.95);
                stroke_rr(&target, &brush, tr, 8.0, accent, 0.55, 1.0);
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
        self.hovered_idx = self.hit_icon(x, CANVAS_H - 18.0);
        self.start_anim();
    }

    fn on_click(&mut self, x: f32, y: f32) {
        let Some(idx) = self.hit_icon(x, y) else { return };
        if let Some(it) = self.items.get_mut(idx) { it.bounce.vel = 220.0; }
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
            Some(DockAction::Running { hwnd }) => focus_or_toggle_window(hwnd),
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
        self.cfg.zoom = (self.cfg.zoom + if delta > 0 { 0.10 } else { -0.10 }).clamp(1.0, 2.0);
        save_dock_config(&self.cfg);
        self.show_toast(format!("Dock Zoom {:.1}\u{00D7}", self.cfg.zoom));
    }

    fn on_right_click(&mut self) {
        self.cfg.zoom = if self.cfg.zoom < 1.25 { 1.35 } else if self.cfg.zoom < 1.50 { 1.60 } else if self.cfg.zoom < 1.85 { 1.95 } else { 1.00 };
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
                0, 0, 760, 104, None, None, Some(hinst), None,
            )
        }) else { return; };
        let raw_ptr: *mut DockInner = &mut *self.inner;
        unsafe {
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, raw_ptr as isize);
            let _ = SetTimer(Some(hwnd), TIMER_POLL, 2000, None);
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

Write-Host "[3/6] Creating 2->6 Hover-Expand Live Stats Pill with Slashed Zeros (smart_hud.rs)..." -ForegroundColor Cyan
$smartHudRs = @'
//! Hover-Expand Taskbar Telemetry Pill (Zero Start-Button Overlap, 0% Idle GPU).
//! - Default compact state: 2 metrics (CPU & RAM) in ~132px right next to Weather.
//! - Hover state: Smooth spring expansion to all 6 live metrics (CPU, RAM, NET down, NET up, SSD, BAT).
//! - Uses Cascadia Mono with OpenType slashed zeros (0) and follows Obsidian / Nitro / Mica / Prism themes.

use crate::d2d_shared;
use crate::search_hub::{
    color_f, draw_optical_prism_effects, load_theme, windows_accent_rgb, THEME_MICA, THEME_NITRO,
    THEME_PRISM,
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
    DWRITE_FONT_WEIGHT_SEMI_BOLD, DWRITE_PARAGRAPH_ALIGNMENT_CENTER, DWRITE_TEXT_ALIGNMENT_CENTER,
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
    CreateWindowExW, DefWindowProcW, DestroyWindow, GetWindowLongPtrW, GWLP_USERDATA, IDC_ARROW,
    KillTimer, LoadCursorW, RegisterClassExW, SetTimer, SetWindowLongPtrW, ShowWindow,
    SW_SHOWNOACTIVATE, ULW_ALPHA, UpdateLayeredWindow, WM_ERASEBKGND, WM_MOUSEMOVE, WM_TIMER,
    WNDCLASSEXW, WS_EX_LAYERED, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_POPUP,
};
use windows_numerics::{Matrix3x2, Vector2};

const WM_MOUSELEAVE_CODE: u32 = 0x02A3;
const WM_HUD_RELOAD: u32 = 0x8001;
const TIMER_ANIM: usize = 91;
const TIMER_SAMPLE: usize = 92;

const COLLAPSED_W: f32 = 132.0;
const EXPANDED_W: f32 = 432.0;
const PILL_H: f32 = 34.0;
const HUD_LEFT_DIP: f32 = 158.0;

fn ft_u64(ft: FILETIME) -> u64 {
    ((ft.dwHighDateTime as u64) << 32) | (ft.dwLowDateTime as u64)
}

fn net_totals() -> (u64, u64) {
    let mut ptr: *mut MIB_IF_TABLE2 = std::ptr::null_mut();
    let err = unsafe { GetIfTable2(&mut ptr) };
    if err.0 != 0 || ptr.is_null() {
        return (0, 0);
    }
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
        format!("{:.1}M", bps as f64 / 1_048_576.0)
    } else {
        format!("{}K", bps / 1024)
    }
}

struct HudInner {
    hwnd: HWND,
    dpi: u32,
    theme: u8,
    mica_accent: u32,
    hovering: bool,
    expand: f32,
    expand_vel: f32,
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
    net_down: String,
    net_up: String,
    ssd_free_gb: u32,
    bat_pct: u32,
    on_ac: bool,
    // Cached DirectWrite
    lbl_fmt: Option<IDWriteTextFormat>,
    val_fmt: Option<IDWriteTextFormat>,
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
            theme: load_theme(),
            mica_accent: windows_accent_rgb(),
            hovering: false,
            expand: 0.0,
            expand_vel: 0.0,
            last_tick: Instant::now(),
            anim_on: false,
            prev_idle: 0,
            prev_total: 0,
            prev_rx: rx,
            prev_tx: tx,
            prev_sample: Instant::now(),
            cpu_pct: 0,
            ram_pct: 0,
            net_down: "0K".into(),
            net_up: "0K".into(),
            ssd_free_gb: 0,
            bat_pct: 100,
            on_ac: true,
            lbl_fmt: None,
            val_fmt: None,
            slashed: None,
            mem_dc: HDC::default(),
            hbmp: HBITMAP::default(),
            dib_w: 0,
            dib_h: 0,
            win_x: 158,
            win_y: 0,
        };
        s.sample_metrics(true);
        s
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
        }

        // Only query extra 4 metrics on hover (or initial seed) -> zero idle waste!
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
                if sps.BatteryLifePercent <= 100 {
                    self.bat_pct = sps.BatteryLifePercent as u32;
                }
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
        let bar_h = (mi.rcMonitor.bottom - mi.rcWork.bottom).max((48.0 * scale) as i32);
        let px_h = (PILL_H * scale).round() as i32;
        self.win_x = mi.rcMonitor.left + (HUD_LEFT_DIP * scale).round() as i32;
        self.win_y = mi.rcMonitor.bottom - bar_h + (bar_h - px_h) / 2;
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

    fn tick_anim(&mut self) {
        let now = Instant::now();
        let dt = now.duration_since(self.last_tick).as_secs_f32().clamp(0.001, 0.033);
        self.last_tick = now;

        let target = if self.hovering { 1.0 } else { 0.0 };
        let force = 380.0 * (target - self.expand) - 29.0 * self.expand_vel;
        self.expand_vel += force * dt;
        self.expand += self.expand_vel * dt;
        let settled = (target - self.expand).abs() < 0.004 && self.expand_vel.abs() < 0.025;
        if settled {
            self.expand = target;
            self.expand_vel = 0.0;
        }
        self.render();
        if settled {
            self.stop_anim();
        }
    }

    fn ensure_formats(&mut self, dwrite: &IDWriteFactory) {
        if self.lbl_fmt.is_none() {
            let font = to_wide("Segoe UI");
            let locale = to_wide("en-us");
            if let Ok(f) = unsafe {
                dwrite.CreateTextFormat(PCWSTR(font.as_ptr()), None, DWRITE_FONT_WEIGHT_SEMI_BOLD, DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, 8.6, PCWSTR(locale.as_ptr()))
            } {
                unsafe {
                    let _ = f.SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
                    let _ = f.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
                    let _ = f.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
                }
                self.lbl_fmt = Some(f);
            }
        }
        if self.val_fmt.is_none() {
            let font = to_wide("Cascadia Mono");
            let locale = to_wide("en-us");
            if let Ok(f) = unsafe {
                dwrite.CreateTextFormat(PCWSTR(font.as_ptr()), None, DWRITE_FONT_WEIGHT_SEMI_BOLD, DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, 11.2, PCWSTR(locale.as_ptr()))
            } {
                unsafe {
                    let _ = f.SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
                    let _ = f.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
                    let _ = f.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
                }
                self.val_fmt = Some(f);
            }
        }
        if self.slashed.is_none() {
            if let Ok(t) = unsafe { dwrite.CreateTypography() } {
                let _ = unsafe {
                    t.AddFontFeature(DWRITE_FONT_FEATURE { nameTag: DWRITE_FONT_FEATURE_TAG_SLASHED_ZERO, parameter: 1 })
                };
                self.slashed = Some(t);
            }
        }
    }

    fn draw_cell(
        &self,
        target: &ID2D1DCRenderTarget,
        dwrite: &IDWriteFactory,
        brush: &ID2D1SolidColorBrush,
        x: f32,
        w: f32,
        label: &str,
        value: &str,
        dim_rgb: u32,
        val_rgb: u32,
        alpha: f32,
    ) {
        if alpha <= 0.03 { return; }
        if let Some(lf) = &self.lbl_fmt {
            let c = color_f(dim_rgb, 0.88 * alpha);
            let wide: Vec<u16> = label.encode_utf16().collect();
            let r = D2D_RECT_F { left: x, top: 3.0, right: x + w, bottom: 14.0 };
            unsafe {
                brush.SetColor(&c);
                target.DrawText(&wide, lf, &r, brush, D2D1_DRAW_TEXT_OPTIONS_CLIP, windows::Win32::Graphics::DirectWrite::DWRITE_MEASURING_MODE_NATURAL);
            }
        }
        if let Some(vf) = &self.val_fmt {
            let c = color_f(val_rgb, alpha);
            let wide: Vec<u16> = value.encode_utf16().collect();
            if let Ok(layout) = unsafe { dwrite.CreateTextLayout(&wide, vf, w.max(1.0), 17.0) } {
                if let Some(typo) = &self.slashed {
                    let _ = unsafe { layout.SetTypography(typo, DWRITE_TEXT_RANGE { startPosition: 0, length: wide.len() as u32 }) };
                }
                unsafe {
                    brush.SetColor(&c);
                    target.DrawTextLayout(Vector2 { X: x, Y: 14.0 }, &layout, brush, D2D1_DRAW_TEXT_OPTIONS_CLIP);
                }
            }
        }
    }

    fn render(&mut self) {
        let Some((_, dwrite, target, brush, _)) = d2d_shared::acquire() else { return };
        self.ensure_formats(&dwrite);
        let scale = self.dpi as f32 / 96.0;
        let t = self.expand.clamp(0.0, 1.0);
        let cur_w = COLLAPSED_W + (EXPANDED_W - COLLAPSED_W) * t;
        let px_w = (cur_w * scale).round() as i32;
        let px_h = (PILL_H * scale).round() as i32;
        if !self.ensure_dib(px_w, px_h) { return; }

        let bind_rect = RECT { left: 0, top: 0, right: px_w, bottom: px_h };
        if unsafe { target.BindDC(self.mem_dc, &bind_rect) }.is_err() {
            d2d_shared::invalidate_target();
            return;
        }

        let (bg, rim, dim, fg) = match self.theme {
            THEME_NITRO => (0x0E0A0C_u32, 0xE53935_u32, 0x9E8E91_u32, 0xF7F3F3_u32),
            THEME_MICA => (0x12161E_u32, self.mica_accent, 0x9AA6B5_u32, 0xF4F7FA_u32),
            THEME_PRISM => (0x090B10_u32, 0x38BDF8_u32, 0x94A3B8_u32, 0xF8FAFC_u32),
            _ => (0x0B0C0F_u32, 0xD8DCE3_u32, 0x8C929D_u32, 0xF5F6F8_u32),
        };

        let pill_r = D2D_RECT_F { left: 1.0, top: 1.0, right: cur_w - 1.0, bottom: PILL_H - 1.0 };

        unsafe {
            target.BeginDraw();
            target.SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
            target.SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_CLEARTYPE);
            target.SetTransform(&Matrix3x2 { M11: scale, M12: 0.0, M21: 0.0, M22: scale, M31: 0.0, M32: 0.0 });
            target.Clear(Some(&D2D1_COLOR_F { r: 0.0, g: 0.0, b: 0.0, a: 0.0 }));
            let bgc = color_f(bg, 0.88);
            brush.SetColor(&bgc);
            target.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: pill_r, radiusX: 10.0, radiusY: 10.0 }, &brush);
        }

        if self.theme == THEME_PRISM {
            draw_optical_prism_effects(&target, &brush, pill_r, 10.0, 1.0, 0.25 + 0.5 * t);
        } else {
            let rc = color_f(rim, if self.hovering { 0.42 } else { 0.20 });
            unsafe {
                brush.SetColor(&rc);
                target.DrawRoundedRectangle(&D2D1_ROUNDED_RECT { rect: pill_r, radiusX: 10.0, radiusY: 10.0 }, &brush, 1.0, None);
            }
        }

        // Always visible 2 default metrics (CPU & RAM)
        let cpu_s = format!("{}%", self.cpu_pct);
        let ram_s = format!("{}%", self.ram_pct);
        self.draw_cell(&target, &dwrite, &brush, 6.0, 58.0, "CPU", &cpu_s, dim, fg, 1.0);
        self.draw_cell(&target, &dwrite, &brush, 66.0, 58.0, "RAM", &ram_s, dim, fg, 1.0);

        // Hover-expanded 4 extra metrics (NET down, NET up, SSD, BAT) -> total 6 metrics!
        let extra_a = ((t - 0.18) / 0.82).clamp(0.0, 1.0);
        if extra_a > 0.02 {
            let ssd_s = format!("{}G", self.ssd_free_gb);
            let bat_s = format!("{}{}%", if self.on_ac { "+" } else { "" }, self.bat_pct);
            self.draw_cell(&target, &dwrite, &brush, 130.0, 74.0, "NET DN", &self.net_down, dim, fg, extra_a);
            self.draw_cell(&target, &dwrite, &brush, 206.0, 70.0, "NET UP", &self.net_up, dim, fg, extra_a);
            self.draw_cell(&target, &dwrite, &brush, 278.0, 70.0, "SSD", &ssd_s, dim, fg, extra_a);
            self.draw_cell(&target, &dwrite, &brush, 350.0, 72.0, "BAT", &bat_s, dim, fg, extra_a);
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
        WM_HUD_RELOAD => {
            state.theme = load_theme();
            state.mica_accent = windows_accent_rgb();
            state.render();
            LRESULT(0)
        }
        WM_TIMER if wparam.0 == TIMER_ANIM => { state.tick_anim(); LRESULT(0) }
        WM_TIMER if wparam.0 == TIMER_SAMPLE => {
            state.sample_metrics(state.hovering);
            state.render();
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
                158, 0, 140, 34, None, None, Some(hinst), None,
            )
        }) else { return; };
        let raw_ptr: *mut HudInner = &mut *self.inner;
        unsafe {
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, raw_ptr as isize);
            let _ = SetTimer(Some(hwnd), TIMER_SAMPLE, 2000, None);
        }
        self.inner.hwnd = hwnd;
        self.inner.position_window();
        self.inner.render();
        unsafe { let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE); }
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

Write-Host "[4/6] Wiring SmartHudOverlay & 4th Optical Prism theme into Runtime + Settings UI..." -ForegroundColor Cyan
PatchExact "crates\litewall-win\src\lib.rs" "pub mod shell_icons;" "pub mod shell_icons;`r`npub mod smart_hud;"

PatchExact "crates\litewall-runtime\src\controller.rs" "use litewall_win::search_hub::SearchHubOverlay;" "use litewall_win::search_hub::SearchHubOverlay;`r`nuse litewall_win::smart_hud::SmartHudOverlay;"
PatchExact "crates\litewall-runtime\src\controller.rs" "    mac_dock: MacDockOverlay," "    mac_dock: MacDockOverlay,`r`n    smart_hud: SmartHudOverlay,"
PatchExact "crates\litewall-runtime\src\controller.rs" "            mac_dock: MacDockOverlay::new()," "            mac_dock: MacDockOverlay::new(),`r`n            smart_hud: SmartHudOverlay::new(),"
PatchExact "crates\litewall-runtime\src\controller.rs" "        self.mac_dock.start();" "        self.mac_dock.start();`r`n        self.smart_hud.start();"

# Add 4th Theme button (Prism) in Preferences -> Appearance & Desktop
PatchExact "crates\litewall-ui\src\layout.rs" @"
        let theme_w = (riw - 16.0) / 3.0;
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
"@ @"
        let theme_w = (riw - 24.0) / 4.0;
        for (col, bid) in [0, 1, 2, 7].into_iter().enumerate() {
            put(
                SOCIAL_BUTTON_BASE + bid,
                Pane::Right,
                rpad + col as f32 * (theme_w + 8.0),
                280.0,
                theme_w,
                30.0,
            );
        }
"@

PatchExact "crates\litewall-ui\src\app.rs" @"
        for (idx, label) in ["Obsidian", "Nitro Carbon", "Adaptive Mica"].into_iter().enumerate() {
            let widget = self.add(Kind::Button, label, SOCIAL_BUTTON_BASE + idx as i32);
            widget.name = label.into();
        }
"@ @"
        for (bid, label) in [(0, "Obsidian"), (1, "Nitro"), (2, "Mica"), (7, "Prism")] {
            let widget = self.add(Kind::Button, label, SOCIAL_BUTTON_BASE + bid);
            widget.name = label.into();
        }
"@

PatchExact "crates\litewall-ui\src\app.rs" "|| (widget.id == SOCIAL_BUTTON_BASE + 2 && self.ui_theme == 2)" "|| (widget.id == SOCIAL_BUTTON_BASE + 2 && self.ui_theme == 2)`r`n                    || (widget.id == SOCIAL_BUTTON_BASE + 7 && self.ui_theme == 3)"

PatchExact "crates\litewall-ui\src\app.rs" @"
        if (SOCIAL_BUTTON_BASE..=SOCIAL_BUTTON_BASE + 2).contains(&id) {
            self.ui_theme = (id - SOCIAL_BUTTON_BASE) as u8;
            self.mica_accent = litewall_win::search_hub::windows_accent_rgb();
            litewall_win::search_hub::save_theme(self.ui_theme);
            self.repaint();
            return true;
        }
"@ @"
        if (SOCIAL_BUTTON_BASE..=SOCIAL_BUTTON_BASE + 2).contains(&id) || id == SOCIAL_BUTTON_BASE + 7 {
            self.ui_theme = if id == SOCIAL_BUTTON_BASE + 7 { 3 } else { (id - SOCIAL_BUTTON_BASE) as u8 };
            self.mica_accent = litewall_win::search_hub::windows_accent_rgb();
            litewall_win::search_hub::save_theme(self.ui_theme);
            self.repaint();
            return true;
        }
"@

PatchExact "crates\litewall-ui\src\render.rs" @"
fn active_accent() -> u32 {
    match UI_THEME.with(|c| c.get()) {
        1 => 0xE53935,
        2 => UI_ACCENT.with(|c| c.get()),
        _ => WHITE,
    }
}
"@ @"
fn active_accent() -> u32 {
    match UI_THEME.with(|c| c.get()) {
        1 => 0xE53935,
        2 => UI_ACCENT.with(|c| c.get()),
        3 => 0x38BDF8,
        _ => WHITE,
    }
}
"@

Write-Host "[5/6] Compiling Wallpaper Engine 1.0 Build 5..." -ForegroundColor Cyan
cargo build --release --workspace
if ($LASTEXITCODE -ne 0) {
    Write-Host "`nCompile failed! Paste the red error lines above." -ForegroundColor Red
    return
}

Write-Host "[6/6] Deploying Build 5 & turning off old overlapping static HUD..." -ForegroundColor Green
Stop-Process -Name "WallpaperEngine1","WallpaperEngine1.Runtime" -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 600
Copy-Item "$repo\target\release\WallpaperEngine1.exe"        "$dist\WallpaperEngine1.exe" -Force
Copy-Item "$repo\target\release\WallpaperEngine1Runtime.exe" "$dist\WallpaperEngine1.Runtime.exe" -Force
Copy-Item "$repo\target\release\litewall_taskbar_tap.dll"    "$dist\WallpaperEngine1.TaskbarTap.dll" -Force

# Turn off old static overlapping HUD (replaced by 2->6 Hover-Expand SmartHudOverlay)
$oldHud = '{"avoid_widgets":true,"compact":true,"cpu_unit":"pct","enabled":false,"gpu_unit":"pct","net_unit":"bytes","ram_unit":"pct","refresh_ms":2000,"schema":1,"show_cpu":true,"show_gpu":false,"show_net":false,"show_ram":true,"show_ssd":false,"ssd_unit":"speed"}'
[IO.File]::WriteAllText("$data\taskbar-hud.json", $oldHud, $u)

# Default to Optical Prism so you can see the redesigned light-rays + rainbow caustic reflections immediately!
[IO.File]::WriteAllText("$data\theme.json", '{"theme":"prism"}', $u)

Start-Process "$dist\WallpaperEngine1.exe"
Write-Host "`nBUILD 5 LIVE!" -ForegroundColor Green
Write-Host " - Bottom-left Telemetry Pill: shows CPU & RAM at rest, hover to expand all 6 stats!" -ForegroundColor Cyan
Write-Host " - Bottom-center Compact Apple Dock: seated right inside your taskbar with Optical Prism!" -ForegroundColor Cyan
Write-Host " - Press Ctrl+Shift+Space (or click the Dock Search icon) for NVIDIA Games + instant Search Hub!" -ForegroundColor Cyan