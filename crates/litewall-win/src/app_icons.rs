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