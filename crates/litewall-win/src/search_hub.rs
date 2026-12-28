//! Full-Laptop Native Direct2D Search Hub (Alt+Space / Ctrl+Shift+Space / Dock Search Pill).
//! - Indexes EVERY real installed app on your laptop (Start Menu, Desktop, NVIDIA App, Steam,
//!   Windows 11 Store/UWP apps, and WindowsApps aliases) with zero junk clutter.
//! - Keeps Categories curated (NVIDIA + Steam verified Games only in Games), while typing searches everything.
//! - Instant math + Web search fallback + live uninstall auto-cleanup + cached DirectWrite formats (0% idle CPU).

#[link(name = "winmm")]
extern "system" {
    fn timeBeginPeriod(uPeriod: u32) -> u32;
    fn timeEndPeriod(uPeriod: u32) -> u32;
}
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
use windows::Win32::System::Threading::{AttachThreadInput, GetCurrentThreadId};
use windows::Win32::UI::HiDpi::GetDpiForWindow;
use windows::Win32::UI::Input::KeyboardAndMouse::{
    SetFocus, TME_LEAVE, TRACKMOUSEEVENT, TrackMouseEvent,
};
use windows::Win32::UI::WindowsAndMessaging::{
    BringWindowToTop, CreateWindowExW, DefWindowProcW, DestroyWindow, FindWindowW, GetCursorPos,
    GetForegroundWindow, GetWindowLongPtrW, GetWindowThreadProcessId, GWLP_USERDATA, HWND_TOPMOST,
    IDC_ARROW, KillTimer, LoadCursorW, PostMessageW, RegisterClassExW, SetForegroundWindow,
    SetTimer, SetWindowLongPtrW, SetWindowPos, ShowWindow, SWP_NOSIZE, SWP_SHOWWINDOW, SW_HIDE,
    SW_SHOW, ULW_ALPHA, UpdateLayeredWindow, WM_ACTIVATE, WM_CHAR, WM_ERASEBKGND, WM_KEYDOWN,
    WM_LBUTTONDOWN, WM_LBUTTONUP, WM_MOUSEMOVE, WM_TIMER, WNDCLASSEXW, WS_EX_LAYERED,
    WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_POPUP,
};
use windows_numerics::{Matrix3x2, Vector2};

const WM_MOUSELEAVE_CODE: u32 = 0x02A3;
const TIMER_SPRING: usize = 71;
const TIMER_AMBIENT: usize = 72;
const HUB_W: f32 = 716.0;
const BASE_H: f32 = 292.0;
const PAD: f32 = 16.0;
const R_OUTER: f32 = 12.0;
const R_INNER: f32 = 8.0;

pub const THEME_OBSIDIAN: u8 = 0;
pub const THEME_NITRO: u8 = 1;
pub const THEME_MICA: u8 = 2;
pub const THEME_PRISM: u8 = 3;

fn load_saved_hub_pos() -> Option<(i32, i32)> {
    let p = data_dir()?.join("search_hub_pos.txt");
    let txt = std::fs::read_to_string(p).ok()?;
    let (xs, ys) = txt.trim().split_once(',')?;
    Some((xs.trim().parse().ok()?, ys.trim().parse().ok()?))
}

fn save_hub_pos(x: i32, y: i32) {
    if let Some(dir) = data_dir() {
        let _ = std::fs::create_dir_all(&dir);
        let _ = std::fs::write(dir.join("search_hub_pos.txt"), format!("{x},{y}"));
    }
}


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
    for cls in ["WallpaperEngine1MacDock", "WallpaperEngine1SmartHud", "WallpaperEngine1SearchHub"] {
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

fn prism_rainbow_rgb(h: f32) -> u32 {
    let h = h.rem_euclid(1.0) * 6.0;
    let x = 1.0 - (h % 2.0 - 1.0).abs();
    let (r, g, b) = match h as i32 {
        0 => (1.0, x, 0.14),
        1 => (x, 1.0, 0.20),
        2 => (0.14, 1.0, x),
        3 => (0.14, x, 1.0),
        4 => (x, 0.22, 1.0),
        _ => (1.0, 0.18, x),
    };
    let lift = |v: f32| ((v * 0.84 + 0.16).clamp(0.0, 1.0) * 255.0) as u32;
    (lift(r) << 16) | (lift(g) << 8) | lift(b)
}

pub(crate) fn draw_optical_prism_animated(
    target: &ID2D1DCRenderTarget,
    brush: &ID2D1SolidColorBrush,
    rect: D2D_RECT_F,
    radius: f32,
    alpha: f32,
    cursor_norm: f32,
    phase: f32,
) {
    use windows::Win32::Graphics::Direct2D::Common::D2D1_GRADIENT_STOP;
    use windows::Win32::Graphics::Direct2D::{
        D2D1_ANTIALIAS_MODE_PER_PRIMITIVE, D2D1_ELLIPSE, D2D1_EXTEND_MODE_CLAMP, D2D1_GAMMA_2_2,
        D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES, D2D1_ROUNDED_RECT,
    };

    let w = (rect.right - rect.left).max(1.0);
    let h = (rect.bottom - rect.top).max(1.0);
    let rr = D2D1_ROUNDED_RECT { rect, radiusX: radius, radiusY: radius };
    let shift = (cursor_norm - 0.5) * w * 0.35 + (phase * 0.55).sin() * w * 0.12;
    let glare_x = rect.left + w * cursor_norm.clamp(0.12, 0.88);

    // 1. Soft watery outer glow (subtle, never harsh)
    let glow_r = D2D1_ROUNDED_RECT {
        rect: D2D_RECT_F {
            left: rect.left - 1.2,
            top: rect.top - 1.2,
            right: rect.right + 1.2,
            bottom: rect.bottom + 1.2,
        },
        radiusX: radius + 1.2,
        radiusY: radius + 1.2,
    };
    let glow_c = color_f(0x7DD3FC, 0.14 * alpha);
    unsafe {
        brush.SetColor(&glow_c);
        target.DrawRoundedRectangle(&glow_r, brush, 2.2, None);
    }

    unsafe { target.PushAxisAlignedClip(&rect, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE); }

    // 2. Smooth, toned-down rainbow watery wash covering
    let wash_stops = [
        D2D1_GRADIENT_STOP { position: 0.00, color: color_f(0x38BDF8, 0.11 * alpha) },
        D2D1_GRADIENT_STOP { position: 0.28, color: color_f(0x67E8F9, 0.08 * alpha) },
        D2D1_GRADIENT_STOP { position: 0.56, color: color_f(0xA78BFA, 0.09 * alpha) },
        D2D1_GRADIENT_STOP { position: 0.82, color: color_f(0xF472B6, 0.07 * alpha) },
        D2D1_GRADIENT_STOP { position: 1.00, color: color_f(0x7DD3FC, 0.10 * alpha) },
    ];
    if let Ok(coll) = unsafe { target.CreateGradientStopCollection(&wash_stops, D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP) } {
        let props = D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES {
            startPoint: Vector2 { X: rect.left + shift * 0.4, Y: rect.top },
            endPoint: Vector2 { X: rect.right + shift * 0.4, Y: rect.bottom },
        };
        if let Ok(grad) = unsafe { target.CreateLinearGradientBrush(&props, None, &coll) } {
            unsafe { target.FillRoundedRectangle(&rr, &grad); }
        }
    }

    // 3. Optical glass top reflection sheen
    let sheen_stops = [
        D2D1_GRADIENT_STOP { position: 0.0, color: color_f(0xFFFFFF, 0.15 * alpha) },
        D2D1_GRADIENT_STOP { position: 0.45, color: color_f(0xE0F2FE, 0.04 * alpha) },
        D2D1_GRADIENT_STOP { position: 1.0, color: color_f(0xFFFFFF, 0.0) },
    ];
    if let Ok(coll) = unsafe { target.CreateGradientStopCollection(&sheen_stops, D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP) } {
        let sheen_r = D2D_RECT_F { left: rect.left, top: rect.top, right: rect.right, bottom: rect.top + (h * 0.46).min(38.0) };
        let props = D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES {
            startPoint: Vector2 { X: rect.left, Y: sheen_r.top },
            endPoint: Vector2 { X: rect.left, Y: sheen_r.bottom },
        };
        if let Ok(grad) = unsafe { target.CreateLinearGradientBrush(&props, None, &coll) } {
            unsafe { target.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: sheen_r, radiusX: radius, radiusY: radius }, &grad); }
        }
    }

    // 4. Watery rising & popping bubbles
    let bubble_count: usize = if h > 90.0 { 9 } else { 6 };
    for i in 0..bubble_count {
        let fi = i as f32;
        let speed = 0.16 + (i % 3) as f32 * 0.055;
        let life = (phase * speed + fi * 0.371).fract();
        let x_frac = ((fi * 0.618_034 + 0.13).fract() * 0.84) + 0.08;
        let wobble = (phase * 1.4 + fi * 2.1).sin() * (4.0 + (i % 2) as f32 * 2.5);
        let bx = rect.left + w * x_frac + wobble;
        let base_r = 2.6 + (i % 4) as f32 * 1.35;

        if life < 0.80 {
            let rise = life / 0.80;
            let by = rect.bottom - 4.0 - rise * (h - 10.0);
            let fade = if rise < 0.15 { rise / 0.15 } else { 1.0 };
            let ba = fade * alpha;
            let fill_c = color_f(0xE0F7FF, 0.10 * ba);
            let rim_c = color_f(0xFFFFFF, 0.30 * ba);
            let dot_c = color_f(0xFFFFFF, 0.58 * ba);
            let el = D2D1_ELLIPSE { point: Vector2 { X: bx, Y: by }, radiusX: base_r, radiusY: base_r };
            let dot = D2D1_ELLIPSE {
                point: Vector2 { X: bx - base_r * 0.34, Y: by - base_r * 0.34 },
                radiusX: (base_r * 0.28).max(0.7),
                radiusY: (base_r * 0.28).max(0.7),
            };
            unsafe {
                brush.SetColor(&fill_c);
                target.FillEllipse(&el, brush);
                brush.SetColor(&rim_c);
                target.DrawEllipse(&el, brush, 0.85, None);
                brush.SetColor(&dot_c);
                target.FillEllipse(&dot, brush);
            }
        } else {
            // Popping ripple + 4 tiny water-droplet sparks
            let pop = (life - 0.80) / 0.20;
            let by = rect.top + 6.0;
            let ring_r = base_r * (1.0 + pop * 1.55);
            let pa = (1.0 - pop) * alpha;
            let ring_c = color_f(0xBAE6FD, 0.36 * pa);
            let el = D2D1_ELLIPSE { point: Vector2 { X: bx, Y: by }, radiusX: ring_r, radiusY: ring_r };
            unsafe {
                brush.SetColor(&ring_c);
                target.DrawEllipse(&el, brush, 0.9, None);
                let spark_c = color_f(0xFFFFFF, 0.50 * pa);
                brush.SetColor(&spark_c);
                for k in 0..4 {
                    let ang = fi + (k as f32) * 1.5708 + pop * 0.5;
                    let dist = base_r * (1.1 + pop * 2.1);
                    let sx = bx + ang.cos() * dist;
                    let sy = by + ang.sin() * dist;
                    let sp = D2D1_ELLIPSE { point: Vector2 { X: sx, Y: sy }, radiusX: 0.95, radiusY: 0.95 };
                    target.FillEllipse(&sp, brush);
                }
            }
        }
    }

    unsafe { target.PopAxisAlignedClip(); }

    // 5. Smooth rainbow glass rim (balanced, not over-bright)
    let rim_stops = [
        D2D1_GRADIENT_STOP { position: 0.00, color: color_f(0x7DD3FC, 0.44 * alpha) },
        D2D1_GRADIENT_STOP { position: 0.25, color: color_f(0x67E8F9, 0.36 * alpha) },
        D2D1_GRADIENT_STOP { position: 0.50, color: color_f(0xC4B5FD, 0.42 * alpha) },
        D2D1_GRADIENT_STOP { position: 0.75, color: color_f(0xF9A8D4, 0.34 * alpha) },
        D2D1_GRADIENT_STOP { position: 1.00, color: color_f(0x93C5FD, 0.44 * alpha) },
    ];
    if let Ok(coll) = unsafe { target.CreateGradientStopCollection(&rim_stops, D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP) } {
        let props = D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES {
            startPoint: Vector2 { X: rect.left + shift * 0.6, Y: rect.top },
            endPoint: Vector2 { X: rect.right + shift * 0.6, Y: rect.bottom },
        };
        if let Ok(grad) = unsafe { target.CreateLinearGradientBrush(&props, None, &coll) } {
            unsafe { target.DrawRoundedRectangle(&rr, &grad, 1.5, None); }
        }
    }

    // 6. Crisp cursor-reactive top specular reflection
    let spot = color_f(0xFFFFFF, 0.58 * alpha);
    unsafe {
        brush.SetColor(&spot);
        target.DrawLine(
            Vector2 { X: (glare_x - 46.0).max(rect.left + radius), Y: rect.top + 0.9 },
            Vector2 { X: (glare_x + 46.0).min(rect.right - radius), Y: rect.top + 0.9 },
            brush,
            1.3,
            None,
        );
    }
}
pub(crate) fn draw_nitro_demon_effects(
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
    let wave = (phase * 1.5).sin() * 0.08;
    let shift = ((cursor_norm.clamp(0.0, 1.0) - 0.5) + wave) * (w * 0.26);

    let inner = D2D_RECT_F {
        left: rect.left + 1.5,
        top: rect.top + 1.5,
        right: rect.right - 1.5,
        bottom: rect.bottom - 1.5,
    };
    unsafe { target.PushAxisAlignedClip(&inner, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE); }
    let streaks: [(f32, f32, u32, f32); 4] = [
        (0.16, 30.0, 0xFF1744, 0.11),
        (0.42, 38.0, 0xD50000, 0.12),
        (0.66, 26.0, 0xFF3D00, 0.095),
        (0.86, 32.0, 0xFF1744, 0.10),
    ];
    for (i, (frac, width, rgb, a)) in streaks.into_iter().enumerate() {
        let drift = (phase * 1.2 + i as f32 * 1.1).sin() * 12.0;
        let x_top = rect.left + w * frac + shift + drift;
        let c = color_f(rgb, a * alpha);
        unsafe {
            brush.SetColor(&c);
            target.DrawLine(
                Vector2 { X: x_top, Y: rect.top - 10.0 },
                Vector2 { X: x_top - h * 0.55, Y: rect.bottom + 10.0 },
                brush,
                width,
                None,
            );
        }
    }
    let glare_x = rect.left + w * (cursor_norm.clamp(0.12, 0.88) + wave * 0.4).clamp(0.08, 0.92);
    let glare_c = color_f(0xFF6E6E, 0.14 * alpha);
    unsafe {
        brush.SetColor(&glare_c);
        target.DrawLine(
            Vector2 { X: glare_x + 10.0, Y: rect.top - 6.0 },
            Vector2 { X: glare_x - h * 0.36, Y: rect.bottom + 6.0 },
            brush,
            8.0,
            None,
        );
        target.PopAxisAlignedClip();
    }

    let rot = (phase * 0.4).sin() * 0.12;
    let stops = [
        D2D1_GRADIENT_STOP { position: 0.00, color: color_f(0x990014, 0.82 * alpha) },
        D2D1_GRADIENT_STOP { position: (0.24 + rot).clamp(0.08, 0.40), color: color_f(0xFF1744, 0.94 * alpha) },
        D2D1_GRADIENT_STOP { position: (0.52 + rot).clamp(0.36, 0.68), color: color_f(0xFF521B, 0.92 * alpha) },
        D2D1_GRADIENT_STOP { position: (0.78 + rot).clamp(0.64, 0.90), color: color_f(0xE5002B, 0.90 * alpha) },
        D2D1_GRADIENT_STOP { position: 1.00, color: color_f(0x7F0010, 0.82 * alpha) },
    ];
    let rr = D2D1_ROUNDED_RECT { rect, radiusX: radius, radiusY: radius };
    let rim_c = color_f(0xFF1744, 0.88 * alpha);
    unsafe { brush.SetColor(&rim_c); target.DrawRoundedRectangle(&rr, brush, 2.2, None); }
    let spot = color_f(0xFFB3B8, 0.72 * alpha);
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

pub(crate) fn draw_optical_prism_effects(
    target: &ID2D1DCRenderTarget,
    brush: &ID2D1SolidColorBrush,
    rect: D2D_RECT_F,
    radius: f32,
    alpha: f32,
    cursor_norm: f32,
) {
    draw_optical_prism_animated(target, brush, rect, radius, alpha, cursor_norm, 0.0);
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
            shell_bg: 0x0A0305,
            card_bg: 0x16070B,
            card_hover: 0x2B0C13,
            accent: 0xFF1E32,
            rim: 0xF05450,
            text: 0xF7F3F3,
            text_dim: 0x9C8C8F,
            pill_active_bg: 0xFF1E32,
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
            shell_bg: 0x060607,
            card_bg: 0x111113,
            card_hover: 0x1E1E22,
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
            if let Ok(layout) = unsafe { dwrite.CreateTextLayout(&wide, &*fmt, w, h) } {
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
                &*fmt,
                &rect,
                brush,
                D2D1_DRAW_TEXT_OPTIONS_CLIP,
                DWRITE_MEASURING_MODE_NATURAL,
            );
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

// -------------------- Full-Laptop App Index + Curated Categories --------------------

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Category {
    Games = 0,
    Create = 1,
    Social = 2,
    Media = 3,
    Essentials = 4,
    Other = 5, // Searchable via typing, kept out of curated category drawers!
}

impl Category {
    const TABS: [Category; 5] = [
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
            Category::Other => "App",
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
    let blocked = [
        "uninstall", "updater", "update ", "error reporter", "crash", "reporter", "helper",
        "readme", "documentation", "release notes", "manual", "license", "website", "webpage",
        "visit ", "about ", "troubleshoot", "repair", "redistributable", "installer", "setup",
        "developer command", "developer powershell", "x64 native", "x86 native", "cross tools",
        "idle (", "pydoc", "module docs", "check for", "feedback", "get started", "narrator",
        "magnifier", "character map", "steps recorder", "windows fax", "quick assist",
        "iscsi", "odbc", "component services", "local security", "print management",
        "windows tools", "internet explorer", "adobe offers", "connect site",
        "printer connection", "legacy launcher", "voiceaccess", "voice access",
        "computer management", "speech recognition", "windows memory", "app cert kit",
        "software development kit", "app explorer", "live captions",
    ];
    blocked.iter().any(|b| l.contains(b)) || has_word(&l, "help")
}

/// Classifies ANY real installed app (never returns None â€” unknown apps become Category::Other
/// so they are ALWAYS searchable when typing while keeping the 5 category drawers spotless!).
fn classify_any_app(name: &str) -> (String, Category) {
    let clean = name.trim();
    let l = clean.to_ascii_lowercase();
    let display = if l == "roblox player" { "Roblox".into() } else { clean.to_string() };

    if ["steam", "epic", "fortnite", "roblox", "ea", "xbox", "valorant", "minecraft", "ubisoft", "genshin"]
        .iter()
        .any(|w| has_word(&l, w))
        || l.contains("need for speed")
        || l.contains("google play games")
        || l.contains("battle.net")
    {
        return (display, Category::Games);
    }
    if ["blender", "code", "capcut", "antigravity", "obs", "photoshop", "figma", "unity", "unreal", "cursor", "qbittorrent", "git", "python", "terminal", "notepad", "word", "excel", "powerpoint", "onenote", "7-zip", "winrar"]
        .iter()
        .any(|w| has_word(&l, w))
        || l.contains("visual studio")
        || l.contains("android studio")
    {
        return (display, Category::Create);
    }
    if ["chrome", "brave", "edge", "firefox", "opera", "discord", "whatsapp", "telegram", "dropbox", "slack", "zoom", "teams", "outlook", "anydesk", "urbanvpn", "gemini", "chatgpt", "phone link"]
        .iter()
        .any(|w| has_word(&l, w))
    {
        return (display, Category::Social);
    }
    if ["vlc", "spotify", "youtube", "audacity", "clipchamp", "snipping", "photos", "camera", "paint", "media player", "sound recorder", "music"]
        .iter()
        .any(|w| has_word(&l, w))
    {
        return (display, Category::Media);
    }
    if ["nitrosense", "nvidia", "settings", "task manager", "file explorer", "calculator", "store", "clock", "weather", "defender", "security", "control panel", "cmd", "powershell"]
        .iter()
        .any(|w| has_word(&l, w))
    {
        return (display, Category::Essentials);
    }
    (display, Category::Other)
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

fn load_nvidia_apps(out: &mut Vec<AppEntry>, seen: &mut HashSet<String>) {
    let Ok(local) = std::env::var("LOCALAPPDATA") else { return };
    let path = PathBuf::from(local)
        .join("NVIDIA Corporation")
        .join("NVIDIA app")
        .join("NvBackend")
        .join("ApplicationStorage.json");
    if !path.is_file() { return; }
    let Ok(doc) = fileio::read_json(&path, 8 * 1024 * 1024) else { return };
    let Some(list) = doc.array_field("Applications") else { return };
    for entry in list {
        let Some(app) = entry.get("Application") else { continue };
        let Some(name) = app.get("DisplayName").and_then(Json::as_str) else { continue };
        let clean = name.trim();
        if clean.is_empty() { continue; }
        let exe = app
            .array_field("ImageFiles")
            .and_then(|arr| arr.first())
            .and_then(Json::as_str)
            .or_else(|| {
                app.array_field("DetectedFiles")
                    .and_then(|arr| arr.iter().filter_map(Json::as_str).find(|p| p.to_ascii_lowercase().ends_with(".exe")))
            });
        let Some(exe_path) = exe else { continue };
        if !Path::new(exe_path).exists() { continue; }
        let lower = clean.to_ascii_lowercase();
        if !seen.insert(lower.clone()) { continue; }
        let is_creative = app.bool_field("IsCreativeApplication").unwrap_or(false);
        let category = if !is_creative {
            Category::Games
        } else if ["vlc", "spotify", "youtube", "music", "media", "photo", "obs"].iter().any(|w| has_word(&lower, w)) {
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

fn parse_vdf_kv(line: &str) -> Option<(&str, &str)> {
    let mut parts = line.split('"');
    let _ = parts.next()?;
    let k = parts.next()?;
    let _ = parts.next()?;
    let v = parts.next()?;
    Some((k, v))
}

fn load_steam_games(out: &mut Vec<AppEntry>, seen: &mut HashSet<String>) {
    let mut libs = vec![PathBuf::from(r"C:\Program Files (x86)\Steam\steamapps")];
    let vdf = PathBuf::from(r"C:\Program Files (x86)\Steam\steamapps\libraryfolders.vdf");
    if let Ok(text) = std::fs::read_to_string(&vdf) {
        for line in text.lines() {
            if let Some((k, v)) = parse_vdf_kv(line) {
                if k == "path" {
                    let p = PathBuf::from(v.replace("\\\\", "\\")).join("steamapps");
                    if p.is_dir() && !libs.contains(&p) { libs.push(p); }
                }
            }
        }
    }
    for lib in libs {
        let Ok(entries) = std::fs::read_dir(&lib) else { continue };
        for ent in entries.flatten() {
            let p = ent.path();
            let fname = p.file_name().and_then(|s| s.to_str()).unwrap_or("");
            if !fname.starts_with("appmanifest_") || !fname.ends_with(".acf") { continue; }
            let Ok(txt) = std::fs::read_to_string(&p) else { continue };
            let mut appid = String::new();
            let mut name = String::new();
            for line in txt.lines() {
                if let Some((k, v)) = parse_vdf_kv(line) {
                    if k == "appid" { appid = v.to_string(); }
                    else if k == "name" { name = v.to_string(); }
                }
            }
            if appid.is_empty() || name.is_empty() || name.contains("Steamworks") || name.contains("Proton") { continue; }
            let key = name.to_ascii_lowercase();
            if !seen.insert(key.clone()) { continue; }
            out.push(AppEntry {
                id: format!("steam:{appid}"),
                name,
                target: format!("steam://rungameid/{appid}"),
                category: Category::Games,
                badge_color: 0x3B82F6,
                badge_code: "ST",
            });
        }
    }
}

fn scan_all_shortcuts(dir: &Path, depth: u8, out: &mut Vec<AppEntry>, seen: &mut HashSet<String>) {
    if depth > 4 { return; }
    let Ok(entries) = std::fs::read_dir(dir) else { return };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            scan_all_shortcuts(&path, depth + 1, out, seen);
            continue;
        }
        let ext = path.extension().and_then(|s| s.to_str()).unwrap_or("");
        if !ext.eq_ignore_ascii_case("lnk") && !ext.eq_ignore_ascii_case("url") {
            continue;
        }
        let Some(stem) = path.file_stem().and_then(|s| s.to_str()) else { continue };
        let clean = stem.trim();
        let lower = clean.to_ascii_lowercase();
        if clean.is_empty() || is_junk_shortcut(clean) || lower.ends_with("- chrome") || lower == "google chrome" {
            continue;
        }
        let target_str = path.to_string_lossy().to_string();
        if ext.eq_ignore_ascii_case("lnk") && !target_exists(&target_str) {
            continue;
        }
        let (display, category) = classify_any_app(clean);
        let key = display.to_ascii_lowercase();
        if !seen.insert(key.clone()) { continue; }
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

fn load_builtin_uwp_and_system(out: &mut Vec<AppEntry>, seen: &mut HashSet<String>) {
    let items: [(&str, &str, Category); 21] = [
        ("NitroSense", r"shell:AppsFolder\ULICTekInc.NitroSenseforNotebook_nt9dgb7efx6bt!NitroSense", Category::Essentials),
        ("Settings", "ms-settings:", Category::Essentials),
        ("Microsoft Store", r"shell:AppsFolder\Microsoft.WindowsStore_8wekyb3d8bbwe!App", Category::Essentials),
        ("Photos", r"shell:AppsFolder\Microsoft.Windows.Photos_8wekyb3d8bbwe!App", Category::Media),
        ("Camera", r"shell:AppsFolder\Microsoft.WindowsCamera_8wekyb3d8bbwe!App", Category::Media),
        ("Snipping Tool", r"shell:AppsFolder\Microsoft.ScreenSketch_8wekyb3d8bbwe!App", Category::Media),
        ("Paint", r"shell:AppsFolder\Microsoft.Paint_8wekyb3d8bbwe!App", Category::Media),
        ("Media Player", r"shell:AppsFolder\Microsoft.ZuneMusic_8wekyb3d8bbwe!Microsoft.ZuneMusic", Category::Media),
        ("Clipchamp", r"shell:AppsFolder\Clipchamp.Clipchamp_yxz26nhyzhsrt!App", Category::Media),
        ("Clock", r"shell:AppsFolder\Microsoft.WindowsAlarms_8wekyb3d8bbwe!App", Category::Essentials),
        ("Calculator", r"shell:AppsFolder\Microsoft.WindowsCalculator_8wekyb3d8bbwe!App", Category::Essentials),
        ("Notepad", r"shell:AppsFolder\Microsoft.WindowsNotepad_8wekyb3d8bbwe!App", Category::Create),
        ("Terminal", r"shell:AppsFolder\Microsoft.WindowsTerminal_8wekyb3d8bbwe!App", Category::Create),
        ("Phone Link", r"shell:AppsFolder\Microsoft.YourPhone_8wekyb3d8bbwe!App", Category::Social),
        ("Xbox", r"shell:AppsFolder\Microsoft.GamingApp_8wekyb3d8bbwe!Microsoft.Xbox.App", Category::Games),
        ("Weather", r"shell:AppsFolder\Microsoft.BingWeather_8wekyb3d8bbwe!App", Category::Essentials),
        ("Windows Security", "windowsdefender:", Category::Essentials),
        ("Task Manager", "taskmgr.exe", Category::Essentials),
        ("File Explorer", "explorer.exe", Category::Essentials),
        ("Command Prompt", r"C:\Windows\System32\cmd.exe", Category::Other),
        ("PowerShell", r"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe", Category::Other),
    ];
    for (name, target, cat) in items {
        let key = name.to_ascii_lowercase();
        if !seen.contains(&key) && target_exists(target) {
            seen.insert(key.clone());
            out.push(AppEntry {
                id: format!("sys:{key}"),
                name: name.into(),
                target: target.into(),
                category: cat,
                badge_color: 0x64748B,
                badge_code: "SY",
            });
        }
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
    if s.len() < 3 || !s.chars().any(|c| matches!(c, '+' | '-' | '*' | '/')) { return None; }
    if !s.chars().all(|c| c.is_ascii_digit() || matches!(c, '.' | '+' | '-' | '*' | '/')) { return None; }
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
            if res.is_finite() { return Some(res); }
        }
    }
    None
}

fn url_encode_query(q: &str) -> String {
    let mut out = String::with_capacity(q.len() * 2);
    for b in q.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' => out.push(b as char),
            b' ' => out.push('+'),
            _ => out.push_str(&format!("%{:02X}", b)),
        }
    }
    out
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
    ambient_on: bool,
    hi_res_timer: bool,
    prerendered: bool,
    dragging: bool,
    drag_moved: bool,
    drag_start_pt: POINT,
    drag_start_win: (i32, i32),
    custom_pos: Option<(i32, i32)>,
    prism_phase: f32,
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
            ambient_on: false,
            hi_res_timer: false,
            prerendered: false,
            dragging: false,
            drag_moved: false,
            drag_start_pt: POINT::default(),
            drag_start_win: (0, 0),
            custom_pos: load_saved_hub_pos(),
            prism_phase: 0.0,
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
                if last.elapsed() < Duration::from_secs(20) { return; }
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

        // 1. NVIDIA App verified Games & Creative apps
        load_nvidia_apps(&mut self.apps, &mut seen);
        // 2. Installed Steam games
        load_steam_games(&mut self.apps, &mut seen);
        // 3. ALL real installed Start Menu & Desktop apps (no restrictive allowlist!)
        for key in ["ProgramData", "APPDATA"] {
            if let Ok(base) = std::env::var(key) {
                let dir = PathBuf::from(base).join("Microsoft").join("Windows").join("Start Menu").join("Programs");
                scan_all_shortcuts(&dir, 0, &mut self.apps, &mut seen);
            }
        }
        if let Ok(profile) = std::env::var("USERPROFILE") {
            scan_all_shortcuts(&PathBuf::from(profile).join("Desktop"), 0, &mut self.apps, &mut seen);
        }
        scan_all_shortcuts(Path::new(r"C:\Users\Public\Desktop"), 0, &mut self.apps, &mut seen);
        // 4. Built-in & Windows 11 Microsoft Store / UWP apps
        load_builtin_uwp_and_system(&mut self.apps, &mut seen);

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
                    720 - (nl.len() as i32).min(60)
                } else if nl.split(|c: char| !c.is_ascii_alphanumeric()).any(|w| w.starts_with(&ql)) {
                    520
                } else if nl.contains(&ql) {
                    340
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
            for (_, app) in scored.into_iter().take(6) {
                self.current_results.push(app);
            }
            // Always provide a 1-key Web Search fallback at the bottom
            self.current_results.push(AppEntry {
                id: "web".into(),
                name: format!("Search Web for \"{q}\""),
                target: format!("https://www.google.com/search?q={}", url_encode_query(q)),
                category: Category::Social,
                badge_color: 0x38BDF8,
                badge_code: "W",
            });
            if self.selected_search >= self.current_results.len() {
                self.selected_search = 0;
            }
        }

        self.current_drawer.clear();
        if let Some(cat_idx) = self.active_category {
            if let Some(&cat) = Category::TABS.get(cat_idx) {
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
            88.0 + self.current_results.len().max(1) as f32 * 48.0 + 16.0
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
            if !self.hbmp.0.is_null() { let _ = DeleteObject(HGDIOBJ(self.hbmp.0)); self.hbmp = HBITMAP::default(); }
            if !self.mem_dc.0.is_null() { let _ = DeleteDC(self.mem_dc); self.mem_dc = HDC::default(); }
        }
        self.dib_w = 0;
        self.dib_h = 0;
    }

    fn ensure_dib(&mut self, w: i32, h: i32) -> bool {
        let w = w.max(64);
        let h = h.max(64);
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

    fn start_timer(&mut self) {
        if !self.timer_on && !self.hwnd.0.is_null() {
            self.last_tick = Instant::now();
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

    fn sync_ambient(&mut self) {
        let want = self.visible && !self.closing;
        if want && !self.ambient_on && !self.hwnd.0.is_null() {
            unsafe { let _ = SetTimer(Some(self.hwnd), TIMER_AMBIENT, 16, None); }
            self.ambient_on = true;
            if !self.hi_res_timer {
                unsafe { let _ = timeBeginPeriod(1); }
                self.hi_res_timer = true;
            }
        } else if !want && self.ambient_on && !self.hwnd.0.is_null() {
            unsafe { let _ = KillTimer(Some(self.hwnd), TIMER_AMBIENT); }
            self.ambient_on = false;
            if self.hi_res_timer {
                unsafe { let _ = timeEndPeriod(1); }
                self.hi_res_timer = false;
            }
        }
    }

    fn force_foreground(&self) {
        unsafe {
            let fg = GetForegroundWindow();
            let fg_tid = if fg.0.is_null() { 0 } else { GetWindowThreadProcessId(fg, None) };
            let cur_tid = GetCurrentThreadId();
            let attached = fg_tid != 0 && fg_tid != cur_tid && AttachThreadInput(cur_tid, fg_tid, true).as_bool();
            let _ = ShowWindow(self.hwnd, SW_SHOW);
            let _ = SetWindowPos(self.hwnd, Some(HWND_TOPMOST), self.win_x, self.win_y, 0, 0, SWP_NOSIZE | SWP_SHOWWINDOW);
            let _ = BringWindowToTop(self.hwnd);
            let _ = SetForegroundWindow(self.hwnd);
            let _ = SetFocus(Some(self.hwnd));
            if attached {
                let _ = AttachThreadInput(cur_tid, fg_tid, false);
            }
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
        self.force_foreground();
        self.start_timer();
        self.sync_ambient();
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
        self.sync_ambient();
        unsafe { let _ = ShowWindow(self.hwnd, SW_HIDE); }
        self.free_dib();
    }

    fn launch_app(&mut self, app: &AppEntry) {
        if app.target.is_empty() { return; }
        let t = app.target.trim();
        let is_uri = t.starts_with("http://") || t.starts_with("https://") || t.starts_with("steam://") || t.starts_with("ms-settings:") || t.starts_with("windowsdefender:");
        if !is_uri && !target_exists(t) {
            self.refresh_catalog_if_stale(true);
            self.rebuild_lists();
            self.render();
            return;
        }
        if app.id != "web" && app.id != "math" {
            *self.usage.entry(app.id.clone()).or_insert(0) += 1;
            save_usage(&self.usage);
        }
        if t.starts_with("shell:") {
            let _ = shell_open(HWND::default(), "open", r"C:\Windows\explorer.exe", t);
        } else {
            let _ = shell_open(HWND::default(), "open", t, "");
        }
        self.begin_close();
    }

    fn tick_springs(&mut self) {
        let now = Instant::now();
        let raw_dt = now.duration_since(self.last_tick).as_secs_f32().clamp(0.001, 0.032);
        self.prism_phase += raw_dt * 1.15;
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

        // 4 substeps per frame: numerically rock-solid (zero overshoot/flicker) with instant response
        let sub_dt = raw_dt * 0.25;
        let mut moving = false;
        for _ in 0..4 {
            let mut m = false;
            m |= self.open_spring.step(sub_dt, 1800.0, 85.0);
            m |= self.height_spring.step(sub_dt, 1600.0, 80.0);
            m |= self.drawer_spring.step(sub_dt, 1600.0, 80.0);
            for s in &mut self.cat_springs { m |= s.step(sub_dt, 1700.0, 83.0); }
            for s in &mut self.pin_springs { m |= s.step(sub_dt, 1700.0, 83.0); }
            for s in &mut self.item_springs { m |= s.step(sub_dt, 1700.0, 83.0); }
            moving = m;
        }

        if self.closing && self.open_spring.value <= 0.04 {
            self.finish_hide();
            return;
        }
        self.render();
        if !moving { self.stop_timer(); }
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
        if !app.target.is_empty() && !app.target.starts_with("http") && !app.target.starts_with("steam://") {
            if let Some(bmp) = self.icons.get_themed(target, gen, &app.target, 64, self.theme) {
                unsafe { target.DrawBitmap(&bmp, Some(&rect), alpha, D2D1_BITMAP_INTERPOLATION_MODE_LINEAR, None); }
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
            draw_optical_prism_animated(&target, &brush, shell_r, R_OUTER, a, self.cursor_norm, self.prism_phase);
        } else if self.theme == THEME_NITRO {
            draw_nitro_demon_effects(&target, &brush, shell_r, R_OUTER, a, self.cursor_norm, self.prism_phase);
        } else {
            stroke_rr(&target, &brush, shell_r, R_OUTER, pal.rim, 0.22 * a, 1.0);
            let spec = color_f(pal.rim, 0.34 * a);
            unsafe {
                brush.SetColor(&spec);
                target.DrawLine(Vector2 { X: shell_r.left + 16.0, Y: shell_r.top + 1.0 }, Vector2 { X: shell_r.right - 16.0, Y: shell_r.top + 1.0 }, &brush, 1.0, None);
            }
        }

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
            self.text.draw(&target, &dwrite, &brush, "Search any app on your PC, calculate, or hover a category...", text_r, 13.8, false, false, DWRITE_TEXT_ALIGNMENT_LEADING, pal.text_dim, 0.90 * a);
        } else {
            let shown = format!("{}|", self.query);
            let mono = self.query.chars().any(|c| c.is_ascii_digit());
            self.text.draw(&target, &dwrite, &brush, &shown, text_r, 14.5, false, mono, DWRITE_TEXT_ALIGNMENT_LEADING, pal.text, a);
        }

        let body_y = bar_r.bottom + 16.0;
        if !self.query.trim().is_empty() {
            let results = self.current_results.clone();
            for (idx, app) in results.iter().enumerate() {
                let row_y = body_y + idx as f32 * 48.0;
                let row_r = D2D_RECT_F { left: PAD + 8.0, top: row_y, right: HUB_W - PAD - 8.0, bottom: row_y + 42.0 };
                self.rects.push((Hit::SearchItem(idx), row_r));
                let t = self.item_springs.get(idx).map(|s| s.value).unwrap_or(0.0);
                let focused = idx == self.selected_search;
                fill_rr(&target, &brush, row_r, R_INNER, if t > 0.1 || focused { pal.card_hover } else { pal.card_bg }, (0.52 + 0.44 * t) * a);
                if focused || t > 0.08 {
                    stroke_rr(&target, &brush, row_r, R_INNER, pal.accent, (if focused { 0.85 } else { 0.45 * t }) * a, if focused { 1.4 } else { 1.0 });
                }
                let icon_r = D2D_RECT_F { left: row_r.left + 8.0, top: row_r.top + 7.0, right: row_r.left + 36.0, bottom: row_r.bottom - 7.0 };
                self.draw_app_icon(&target, &dwrite, &brush, gen, app, icon_r, a);
                self.text.draw(&target, &dwrite, &brush, &app.name, D2D_RECT_F { left: icon_r.right + 12.0, top: row_r.top, right: row_r.right - 120.0, bottom: row_r.bottom }, 13.5, focused || t > 0.3, app.id == "math", DWRITE_TEXT_ALIGNMENT_LEADING, pal.text, a);
                let tag = if app.id == "math" { "Result" } else if app.id == "web" { "Web" } else { app.category.label() };
                self.text.draw(&target, &dwrite, &brush, tag, D2D_RECT_F { left: row_r.right - 116.0, top: row_r.top, right: row_r.right - 12.0, bottom: row_r.bottom }, 11.0, false, false, DWRITE_TEXT_ALIGNMENT_TRAILING, pal.text_dim, a);
            }
        } else {
            self.text.draw(&target, &dwrite, &brush, "PINNED", D2D_RECT_F { left: PAD + 8.0, top: body_y, right: 200.0, bottom: body_y + 14.0 }, 10.0, true, false, DWRITE_TEXT_ALIGNMENT_LEADING, pal.text_dim, 0.9 * a);
            let count_hint = format!("{} apps  \u{00B7}  Alt+Space", self.apps.len() + self.pinned.len());
            self.text.draw(&target, &dwrite, &brush, &count_hint, D2D_RECT_F { left: HUB_W - 220.0, top: body_y, right: HUB_W - PAD - 8.0, bottom: body_y + 14.0 }, 10.0, false, true, DWRITE_TEXT_ALIGNMENT_TRAILING, pal.text_dim, 0.78 * a);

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

            for (i, cat) in Category::TABS.iter().enumerate() {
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

    fn present_cached(&mut self) {
        if self.mem_dc.0.is_null() || self.dib_w <= 0 || self.dib_h <= 0 {
            self.render();
            return;
        }
        let scale = self.dpi as f32 / 96.0;
        let a = self.open_spring.value.clamp(0.0, 1.0);
        let slide = ((1.0 - a) * 10.0 * scale).round() as i32;
        let pt_dst = POINT { x: self.win_x, y: self.win_y + slide };
        let sz = SIZE { cx: self.dib_w, cy: self.dib_h };
        let pt_src = POINT { x: 0, y: 0 };
        let blend = BLENDFUNCTION {
            BlendOp: 0,
            BlendFlags: 0,
            SourceConstantAlpha: (a * 255.0).round().clamp(0.0, 255.0) as u8,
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
            if x >= r.left && x <= r.right && y >= r.top && y <= r.bottom { return hit; }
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
        let prism_moved = (self.theme == THEME_PRISM || self.theme == THEME_NITRO) && (new_norm - self.cursor_norm).abs() > 0.015;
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
                self.theme = if self.theme == THEME_PRISM { THEME_MICA } else { THEME_PRISM };
                save_theme(self.theme);
                self.mica_accent = windows_accent_rgb();
                self.sync_ambient();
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
        WM_ERASEBKGND => LRESULT(1), 0x8001 => { state.theme = load_theme(); state.mica_accent = windows_accent_rgb(); if state.visible { state.render(); } LRESULT(0) }
        WM_TIMER if wparam.0 == TIMER_SPRING => { state.tick_springs(); LRESULT(0) }
        WM_TIMER if wparam.0 == TIMER_AMBIENT => { if state.visible && !state.timer_on { state.prism_phase += 0.025; state.render(); } LRESULT(0) }
        WM_ACTIVATE => {
            use std::sync::atomic::{AtomicU64, Ordering};
            static LAST_ACT_MS: AtomicU64 = AtomicU64::new(0);
            let now_ms = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_millis() as u64)
                .unwrap_or(0);
            if (wparam.0 & 0xFFFF) != 0 {
                LAST_ACT_MS.store(now_ms, Ordering::Relaxed);
            } else if now_ms.saturating_sub(LAST_ACT_MS.load(Ordering::Relaxed)) < 350 {
                let _ = windows::Win32::UI::WindowsAndMessaging::SetForegroundWindow(hwnd);
                return LRESULT(0);
            }
            if (wparam.0 & 0xFFFF) == 0
                && state.visible
                && !state.closing
                && state.opened_at.elapsed() > Duration::from_millis(360)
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
            let _ = SetForegroundWindow(hwnd);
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
                100, 100, 716, 300, None, None, Some(hinst), None,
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
        self.inner.visible = false;
        self.inner.sync_ambient();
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