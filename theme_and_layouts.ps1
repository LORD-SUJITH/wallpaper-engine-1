$repo = "C:\dev\wallpaper-engine-1"
$dist = "C:\Apps\WallpaperEngine1"
Set-Location $repo
$u = [System.Text.UTF8Encoding]::new($false)

function WriteUtf8($relPath, $content) {
    [System.IO.File]::WriteAllText((Join-Path $repo $relPath), $content, $u)
}

Write-Host "[1/6] Adding Obsidian B&W & Nitro Demon-Red icon theming to app_icons.rs (cached, 0% runtime overhead)..." -ForegroundColor Cyan
$appIconsRs = @'
//! High-DPI app logo extractor, live target validator & cached system-UI icon theming.
//! - Obsidian (0): crisp high-contrast monochrome Black & White icons in Dock & Search Hub.
//! - Nitro    (1): demonic crimson-ember stylized icons in Dock & Search Hub.
//! - Mica/Prism (2/3): original full-color app logos.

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
                        if ch == 0 { break; }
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

pub fn target_exists(target: &str) -> bool {
    let t = target.trim();
    if t.is_empty() { return false; }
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
    if !p.exists() { return false; }
    if tl.ends_with(".lnk") {
        if let Some(resolved) = resolve_lnk_target(p) {
            let rl = resolved.to_ascii_lowercase();
            if resolved.contains(":\\") && rl.ends_with(".exe") && !Path::new(&resolved).exists() {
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
                if Path::new(&p).exists() { return p; }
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
    if got == 0 || bm.bmWidth <= 0 || bm.bmHeight == 0 { return None; }
    let w = bm.bmWidth as u32;
    let h = bm.bmHeight.unsigned_abs();
    if w > 512 || h > 512 { return None; }
    let dc = unsafe { CreateCompatibleDC(None) };
    if dc.0.is_null() { return None; }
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
    unsafe { let _ = DeleteDC(dc); }
    if lines == 0 { return None; }

    let has_alpha = buf.chunks_exact(4).any(|px| px[3] != 0);
    if !has_alpha {
        for px in buf.chunks_exact_mut(4) {
            if (px[0] | px[1] | px[2]) != 0 { px[3] = 255; }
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
    }.ok()?;
    let sz = SIZE { cx: size_px, cy: size_px };
    let hbmp = unsafe {
        factory
            .GetImage(sz, SIIGBF_ICONONLY | SIIGBF_BIGGERSIZEOK)
            .or_else(|_| factory.GetImage(sz, SIIGBF_RESIZETOFIT | SIIGBF_BIGGERSIZEOK))
            .or_else(|_| factory.GetImage(sz, SIIGBF_RESIZETOFIT))
    }.ok()?;
    let raw = hbitmap_to_raw(hbmp);
    unsafe { let _ = DeleteObject(HGDIOBJ(hbmp.0)); }
    raw
}

pub fn extract_app_logo(target: &str, size_px: i32) -> Option<RawIcon> {
    let resolved = resolve_parse_path(target);
    if resolved.is_empty() { return None; }
    if resolved.to_ascii_lowercase().ends_with(".lnk") {
        if let Some(exe) = resolve_lnk_target(Path::new(&resolved)) {
            if Path::new(&exe).exists() {
                if let Some(raw) = fetch_shell_bitmap(&exe, size_px) { return Some(raw); }
            }
        }
    }
    fetch_shell_bitmap(&resolved, size_px)
}

fn stylize_bgra(src: &[u8], theme: u8) -> Vec<u8> {
    let mut out = src.to_vec();
    for px in out.chunks_exact_mut(4) {
        let a = px[3];
        if a == 0 { continue; }
        let af = a as f32 / 255.0;
        let b = (px[0] as f32 / af).min(255.0);
        let g = (px[1] as f32 / af).min(255.0);
        let r = (px[2] as f32 / af).min(255.0);
        let luma = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255.0;

        let (nr, ng, nb) = if theme == 0 {
            // Obsidian: razor-crisp monochrome Black & White with high contrast
            let m = ((luma - 0.5) * 1.32 + 0.54).clamp(0.05, 0.99) * 255.0;
            (m, m, m)
        } else {
            // Nitro: fierce demon crimson-ember duotone (blood shadow -> vivid scarlet -> white-hot highlight)
            let (dr, dg, db) = if luma < 0.55 {
                let k = luma / 0.55;
                (28.0 + k * 218.0, 4.0 + k * 20.0, 8.0 + k * 34.0)
            } else {
                let k = (luma - 0.55) / 0.45;
                (246.0 + k * 9.0, 24.0 + k * 206.0, 42.0 + k * 184.0)
            };
            // 78% demon crimson + 22% original luminance structure for instant icon recognition
            (dr * 0.78 + r * 0.22, dg * 0.78 + g * 0.22, db * 0.78 + b * 0.22)
        };

        px[0] = (nb * af).round().clamp(0.0, 255.0) as u8;
        px[1] = (ng * af).round().clamp(0.0, 255.0) as u8;
        px[2] = (nr * af).round().clamp(0.0, 255.0) as u8;
    }
    out
}

#[derive(Default)]
pub struct IconAtlas {
    raw: HashMap<String, Option<RawIcon>>,
    bitmaps: HashMap<String, ID2D1Bitmap>,
    themed: HashMap<(String, u8), ID2D1Bitmap>,
    target_gen: u64,
}

impl IconAtlas {
    pub fn new() -> Self { Self::default() }

    pub fn release_bitmaps(&mut self) {
        self.bitmaps.clear();
        self.themed.clear();
        self.target_gen = 0;
    }

    fn ensure_raw(&mut self, app_target: &str, size_px: i32) {
        if self.raw.len() > 120 {
            self.raw.clear();
            self.bitmaps.clear();
            self.themed.clear();
        }
        if !self.raw.contains_key(app_target) {
            let loaded = extract_app_logo(app_target, size_px);
            self.raw.insert(app_target.to_string(), loaded);
        }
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
            self.themed.clear();
            self.target_gen = gen;
        }
        if let Some(bmp) = self.bitmaps.get(app_target) {
            return Some(bmp.clone());
        }
        self.ensure_raw(app_target, size_px);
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
        }.ok()?;
        self.bitmaps.insert(app_target.to_string(), bmp.clone());
        Some(bmp)
    }

    pub fn get_themed(
        &mut self,
        target: &ID2D1DCRenderTarget,
        gen: u64,
        app_target: &str,
        size_px: i32,
        theme: u8,
    ) -> Option<ID2D1Bitmap> {
        if theme >= 2 {
            return self.get(target, gen, app_target, size_px);
        }
        if self.target_gen != gen {
            self.bitmaps.clear();
            self.themed.clear();
            self.target_gen = gen;
        }
        let key = (app_target.to_string(), theme);
        if let Some(bmp) = self.themed.get(&key) {
            return Some(bmp.clone());
        }
        self.ensure_raw(app_target, size_px);
        let raw = self.raw.get(app_target)?.as_ref()?;
        let styled = stylize_bgra(&raw.bgra, theme);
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
                Some(styled.as_ptr().cast()),
                raw.w * 4,
                &props,
            )
        }.ok()?;
        self.themed.insert(key, bmp.clone());
        Some(bmp)
    }
}
'@
WriteUtf8 "crates\litewall-win\src\app_icons.rs" $appIconsRs

Write-Host "[2/6] Upgrading search_hub.rs (pure theme switch without killing dock + Obsidian B&W icons + Nitro Demon Red effects)..." -ForegroundColor Cyan
$shPath = "$repo\crates\litewall-win\src\search_hub.rs"
$sh = [IO.File]::ReadAllText($shPath)

# 1) Fix save_theme so it ONLY switches theme.json (NEVER destroys your selected taskbar layout!)
$sh = [regex]::Replace(
    $sh,
    'pub fn save_theme\(theme: u8\)\s*\{[\s\S]*?^\}',
    @'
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
'@,
    [System.Text.RegularExpressions.RegexOptions]::Multiline
)

# 2) Add shared Nitro Demon-Red optical energy renderer
if (-not $sh.Contains("pub(crate) fn draw_nitro_demon_effects")) {
    $nitroFn = @'
/// Draws fierce Nitro Demon crimson-ember angled energy streaks + molten scarlet caustic rim.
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
    if let Ok(coll) = unsafe { target.CreateGradientStopCollection(&stops, D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP) } {
        let props = D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES {
            startPoint: Vector2 { X: rect.left + shift * 0.5, Y: rect.top },
            endPoint: Vector2 { X: rect.right + shift * 0.5, Y: rect.bottom },
        };
        if let Ok(grad) = unsafe { target.CreateLinearGradientBrush(&props, None, &coll) } {
            unsafe { target.DrawRoundedRectangle(&rr, &grad, 2.6, None); }
        }
    }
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
'@
    $sh = $sh.Replace("pub(crate) fn draw_optical_prism_effects(", $nitroFn)
}

# 3) Deepen Obsidian (pure B&W) and Nitro (demon red) palettes + themed icons + Nitro effects inside Search Hub
$sh = $sh.Replace(
    'self.icons.get(target, gen, &app.target, 64)',
    'self.icons.get_themed(target, gen, &app.target, 64, self.theme)'
)
$sh = $sh.Replace(
    'if self.theme == THEME_PRISM {
            draw_optical_prism_effects(&target, &brush, shell_r, R_OUTER, a, self.cursor_norm);
        } else {',
    'if self.theme == THEME_PRISM {
            draw_optical_prism_effects(&target, &brush, shell_r, R_OUTER, a, self.cursor_norm);
        } else if self.theme == THEME_NITRO {
            draw_nitro_demon_effects(&target, &brush, shell_r, R_OUTER, a, self.cursor_norm, 0.0);
        } else {'
)
$sh = $sh.Replace("shell_bg: 0x0D090A,", "shell_bg: 0x0A0305,")
$sh = $sh.Replace("card_bg: 0x181113,", "card_bg: 0x16070B,")
$sh = $sh.Replace("card_hover: 0x261B1E,", "card_hover: 0x2B0C13,")
$sh = $sh.Replace("accent: 0xE53935,", "accent: 0xFF1E32,")
$sh = $sh.Replace("pill_active_bg: 0xE53935,", "pill_active_bg: 0xFF1E32,")
$sh = $sh.Replace("shell_bg: 0x0B0C0E,", "shell_bg: 0x060607,")
$sh = $sh.Replace("card_bg: 0x16181C,", "card_bg: 0x111113,")
$sh = $sh.Replace("card_hover: 0x22252B,", "card_hover: 0x1E1E22,")
$sh = $sh.Replace(
    'let prism_moved = self.theme == THEME_PRISM && (new_norm - self.cursor_norm).abs() > 0.015;',
    'let prism_moved = (self.theme == THEME_PRISM || self.theme == THEME_NITRO) && (new_norm - self.cursor_norm).abs() > 0.015;'
)
$sh = $sh.Replace(
    'WM_ERASEBKGND => LRESULT(1),',
    'WM_ERASEBKGND => LRESULT(1), 0x8001 => { state.theme = load_theme(); state.mica_accent = windows_accent_rgb(); if state.visible { state.render(); } LRESULT(0) }'
)
[IO.File]::WriteAllText($shPath, $sh, $u)

Write-Host "[3/6] Upgrading mac_dock.rs (ALL 5 working layouts: Clear, Pill, Islands, Shelf, Prism + ALL 4 live themes & themed icons)..." -ForegroundColor Cyan
$macDockRs = @'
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

/// Reads (enabled, layout_code, opacity, corner_radius) from taskbar.json.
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

pub(crate) fn is_user_dragging() -> bool {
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
            "Progman" | "WorkerW" | "Shell_TrayWnd" | "WallpaperEngine1SearchHub"
                | "WallpaperEngine1SmartHud" | "WallpaperEngine1MacDock" | "WallpaperEngine1DragWheel"
        ) {
            return false;
        }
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
    win_shown: bool,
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
    last_list_poll: Instant,
    last_tick: Instant,
    anim_on: bool,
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
            win_shown: false,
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
            last_list_poll: Instant::now(),
            last_tick: Instant::now(),
            anim_on: false,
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

    fn show_win(&mut self) {
        if !self.win_shown && !self.hwnd.0.is_null() {
            self.win_shown = true;
            unsafe {
                let _ = ShowWindow(self.hwnd, SW_SHOWNOACTIVATE);
                let _ = SetWindowPos(self.hwnd, Some(HWND_TOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
            }
        }
    }

    fn hide_win(&mut self) {
        if self.win_shown && !self.hwnd.0.is_null() {
            self.win_shown = false;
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
        let (tb_enabled, layout, op, rad) = read_taskbar_layout();
        self.bar_layout = layout;
        self.bar_opacity = op;
        self.bar_radius = rad;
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
            let covered = app_occupies_bottom(self.hwnd) && !is_user_dragging();
            self.reveal.target = if self.cfg.auto_hide && covered { 0.0 } else { 1.0 };
            if self.reveal.target > 0.5 {
                self.show_win();
            }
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
        let do_heavy = now.duration_since(self.last_list_poll) >= Duration::from_millis(450);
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
        let edge_active = if dragging {
            true
        } else if got_pt {
            if prev_edge {
                let in_bottom_band = pt.y >= self.mon_bottom - (84.0 * scale) as i32;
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

        let covered = self.cfg.auto_hide && app_occupies_bottom(self.hwnd) && !edge_active;
        let want_rev = if covered { 0.0 } else { 1.0 };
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

        let sig = self.rebuild_items() ^ if covered { 0xA5A5 } else { 0 };
        if (sig != self.last_sig || minute_changed) && self.win_shown {
            self.last_sig = sig;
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
        if self.hovering || edge_active {
            self.reveal.target = 1.0;
            self.show_win();
        } else if self.cfg.auto_hide && app_occupies_bottom(self.hwnd) {
            self.reveal.target = 0.0;
        } else {
            self.reveal.target = 1.0;
            self.show_win();
        }

        if self.hovering && (self.theme == THEME_PRISM || self.theme == THEME_NITRO) {
            self.prism_phase += dt * 1.65;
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
        let dock_bottom = if self.bar_layout == LAYOUT_SHELF {
            CANVAS_H + slide_y
        } else {
            CANVAS_H - 6.0 + slide_y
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

        let glass_a = (0.48 + (self.bar_opacity as f32 / 100.0) * 0.46).clamp(0.48, 0.94);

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
            Some(DockAction::StartMenu) => press_win_key(),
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
            let _ = SetTimer(Some(hwnd), TIMER_POLL, 110, None);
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

Write-Host "[4/6] Upgrading smart_hud.rs (strictly follows active Theme: Obsidian B&W, Nitro Demon Red, Mica, Prism Rainbow)..." -ForegroundColor Cyan
$hudPath = "$repo\crates\litewall-win\src\smart_hud.rs"
$hc = [IO.File]::ReadAllText($hudPath)
$hc = $hc.Replace(
    'color_f, data_dir, draw_optical_prism_animated, load_theme, windows_accent_rgb, THEME_MICA,',
    'color_f, data_dir, draw_nitro_demon_effects, draw_optical_prism_animated, load_theme, windows_accent_rgb, THEME_MICA,'
)
$hc = $hc.Replace(
    'let use_prism = self.prism_mode || self.theme == THEME_PRISM;',
    'let use_prism = self.theme == THEME_PRISM;'
)
$hc = $hc.Replace(
    'THEME_NITRO => (0x0E0A0C_u32, 0xE53935_u32, 0xE53935_u32, 0x9E8E91_u32, 0xF7F3F3_u32),',
    'THEME_NITRO => (0x0C0305_u32, 0xFF1E32_u32, 0xFF1E32_u32, 0xD69CA3_u32, 0xFFF5F6_u32),'
)
$hc = $hc.Replace(
    '_ => (0x0B0C0F_u32, 0xD8DCE3_u32, 0xF5F6F8_u32, 0x8C929D_u32, 0xF5F6F8_u32),',
    '_ => (0x060607_u32, 0xE5E5E5_u32, 0xFFFFFF_u32, 0xA3A3A3_u32, 0xFFFFFF_u32),'
)
$hc = $hc.Replace(
    'if use_prism {
            draw_optical_prism_animated(&target, &brush, pill_r, pill_rad, rev, 0.25 + 0.5 * exp, self.prism_phase);
        } else {',
    'if use_prism {
            draw_optical_prism_animated(&target, &brush, pill_r, pill_rad, rev, 0.25 + 0.5 * exp, self.prism_phase);
        } else if self.theme == THEME_NITRO {
            draw_nitro_demon_effects(&target, &brush, pill_r, pill_rad, rev, 0.25 + 0.5 * exp, self.prism_phase);
        } else {'
)
[IO.File]::WriteAllText($hudPath, $hc, $u)

Write-Host "[5/6] Polishing Obsidian (pure B&W) & Nitro (demon crimson beam) in render.rs..." -ForegroundColor Cyan
$renderPath = "$repo\crates\litewall-ui\src\render.rs"
$rs = [IO.File]::ReadAllText($renderPath)
$rs = $rs.Replace('1 => 0xE53935,', '1 => 0xFF1E32,')
$rs = $rs.Replace('bg: 0x0B0708,', 'bg: 0x090204,')
$rs = $rs.Replace('sidebar_bg: 0x100A0C,', 'sidebar_bg: 0x0E0406,')
$rs = $rs.Replace('surface: 0x1A1013,', 'surface: 0x17070B,')
$rs = $rs.Replace('bg: 0x090A0C,', 'bg: 0x050506,')
$rs = $rs.Replace('sidebar_bg: 0x0D0F12,', 'sidebar_bg: 0x09090B,')
$rs = $rs.Replace('surface: 0x16191F,', 'surface: 0x111113,')
if ($rs.Contains('if UI_THEME.with(|th| th.get()) == 3 {') -and -not $rs.Contains('else if UI_THEME.with(|th| th.get()) == 1 {')) {
    $rs = $rs.Replace(
        '    if UI_THEME.with(|th| th.get()) == 3 {
        let segs: [u32; 6] = [0xFF5E7E, 0xFBBF24, 0x34D399, 0x38BDF8, 0x818CF8, 0xE879F9];
        let sw = s.width / segs.len() as f32;
        for (i, rgb) in segs.into_iter().enumerate() {
            c.fill(Rect::new(i as f32 * sw, 0.0, sw + 1.0, 2.0), rgb, 0.0);
        }
    }',
        '    let th_id = UI_THEME.with(|th| th.get());
    if th_id == 3 {
        let segs: [u32; 6] = [0xFF5E7E, 0xFBBF24, 0x34D399, 0x38BDF8, 0x818CF8, 0xE879F9];
        let sw = s.width / segs.len() as f32;
        for (i, rgb) in segs.into_iter().enumerate() {
            c.fill(Rect::new(i as f32 * sw, 0.0, sw + 1.0, 2.0), rgb, 0.0);
        }
    } else if th_id == 1 {
        let segs: [u32; 5] = [0x7F0010, 0xFF1744, 0xFF521B, 0xFF1744, 0x7F0010];
        let sw = s.width / segs.len() as f32;
        for (i, rgb) in segs.into_iter().enumerate() {
            c.fill(Rect::new(i as f32 * sw, 0.0, sw + 1.0, 2.0), rgb, 0.0);
        }
    }'
    )
}
[IO.File]::WriteAllText($renderPath, $rs, $u)

Write-Host "[6/6] Compiling & launching..." -ForegroundColor Cyan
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

Start-Process "$dist\WallpaperEngine1.exe"
Write-Host "`nLIVE! Test ALL 5 Taskbar Layouts (Clear / Pill / Islands / Shelf / Prism) AND ALL 4 Themes (Obsidian B&W / Nitro Demon Red / Mica / Prism Rainbow)!" -ForegroundColor Green