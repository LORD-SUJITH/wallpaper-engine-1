//! Custom crisp monochrome geometric brand icon (32x32 + 16x16) with embedded resource fallback.

use std::ffi::c_void;
use windows::core::PCWSTR;
use windows::Win32::Graphics::Gdi::{
    BI_RGB, BITMAPINFO, BITMAPINFOHEADER, CreateCompatibleDC, CreateDIBSection, DIB_RGB_COLORS,
    DeleteDC, DeleteObject, HGDIOBJ,
};
use windows::Win32::Foundation::{HINSTANCE, HWND, LPARAM, WPARAM};
use windows::Win32::UI::WindowsAndMessaging::{
    CreateIconIndirect, GetSystemMetrics, LoadIconW, LoadImageW, SendMessageW, HICON, ICONINFO,
    ICON_BIG, ICON_SMALL, IMAGE_ICON, LR_DEFAULTCOLOR, LR_SHARED, SM_CXICON, SM_CXSMICON,
    SM_CYICON, SM_CYSMICON, WM_SETICON,
};

fn build_geometric_favicon(size: i32) -> Option<HICON> {
    let s = size.clamp(16, 64);
    let dc = unsafe { CreateCompatibleDC(None) };
    if dc.0.is_null() { return None; }
    let bmi = BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: s,
            biHeight: -s,
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB.0,
            ..Default::default()
        },
        ..Default::default()
    };
    let mut color_bits: *mut c_void = std::ptr::null_mut();
    let Ok(hbm_color) = (unsafe { CreateDIBSection(Some(dc), &bmi, DIB_RGB_COLORS, &mut color_bits, None, 0) }) else {
        unsafe { let _ = DeleteDC(dc); }
        return None;
    };
    let mut mask_bits: *mut c_void = std::ptr::null_mut();
    let Ok(hbm_mask) = (unsafe { CreateDIBSection(Some(dc), &bmi, DIB_RGB_COLORS, &mut mask_bits, None, 0) }) else {
        unsafe {
            let _ = DeleteObject(HGDIOBJ(hbm_color.0));
            let _ = DeleteDC(dc);
        }
        return None;
    };

    // Draw sleek monochrome obsidian rounded squircle + crisp geometric prism diamond mark
    let pixels = unsafe { std::slice::from_raw_parts_mut(color_bits.cast::<u8>(), (s * s * 4) as usize) };
    let sf = s as f32;
    let half = sf * 0.5;
    let r_box = sf * 0.44;
    let corner = sf * 0.22;

    for y in 0..s {
        for x in 0..s {
            let px = x as f32 + 0.5 - half;
            let py = y as f32 + 0.5 - half;
            // Signed distance to rounded square
            let qx = px.abs() - (r_box - corner);
            let qy = py.abs() - (r_box - corner);
            let dist = (qx.max(0.0).hypot(qy.max(0.0)) + qx.max(qy).min(0.0)) - corner;
            let alpha_outer = (0.5 - dist).clamp(0.0, 1.0);

            let idx = ((y * s + x) * 4) as usize;
            if alpha_outer <= 0.01 {
                pixels[idx] = 0;
                pixels[idx + 1] = 0;
                pixels[idx + 2] = 0;
                pixels[idx + 3] = 0;
                continue;
            }

            // Deep obsidian tile base + crisp top bevel
            let mut r = 14.0_f32;
            let mut g = 16.0_f32;
            let mut b = 22.0_f32;
            if dist > -1.35 {
                let rim = ((dist + 1.35) / 1.35).clamp(0.0, 1.0);
                r += rim * 115.0;
                g += rim * 125.0;
                b += rim * 140.0;
            }

            // Crisp geometric hollow prism diamond + inner core dot
            let manhattan = px.abs() + py.abs();
            let d_outer = sf * 0.27;
            let d_inner = sf * 0.16;
            let core_r = sf * 0.075;
            let core_dist = px.hypot(py);
            let stroke = ((d_outer - manhattan).clamp(0.0, 1.0)) * ((manhattan - d_inner).clamp(0.0, 1.0));
            let core = (core_r - core_dist + 0.6).clamp(0.0, 1.0);
            let mark = stroke.max(core);
            if mark > 0.01 {
                r = r * (1.0 - mark) + 248.0 * mark;
                g = g * (1.0 - mark) + 250.0 * mark;
                b = b * (1.0 - mark) + 252.0 * mark;
            }

            pixels[idx] = b.clamp(0.0, 255.0) as u8;
            pixels[idx + 1] = g.clamp(0.0, 255.0) as u8;
            pixels[idx + 2] = r.clamp(0.0, 255.0) as u8;
            pixels[idx + 3] = (alpha_outer * 255.0).clamp(0.0, 255.0) as u8;
        }
    }

    let ii = ICONINFO {
        fIcon: true.into(),
        xHotspot: 0,
        yHotspot: 0,
        hbmMask: hbm_mask,
        hbmColor: hbm_color,
    };
    let icon = unsafe { CreateIconIndirect(&ii) }.ok();
    unsafe {
        let _ = DeleteObject(HGDIOBJ(hbm_color.0));
        let _ = DeleteObject(HGDIOBJ(hbm_mask.0));
        let _ = DeleteDC(dc);
    }
    icon
}

fn load_icon_metric(instance: HINSTANCE, cx: i32, cy: i32) -> Option<HICON> {
    if cx <= 0 || cy <= 0 { return None; }
    let handle = unsafe {
        LoadImageW(Some(instance), PCWSTR(std::ptr::without_provenance::<u16>(1)), IMAGE_ICON, cx, cy, LR_DEFAULTCOLOR | LR_SHARED)
    }.ok()?;
    if handle.0.is_null() { None } else { Some(HICON(handle.0)) }
}

pub fn load_app_icons(instance: HINSTANCE) -> (HICON, HICON) {
    let big_w = unsafe { GetSystemMetrics(SM_CXICON) }.max(32);
    let small_w = unsafe { GetSystemMetrics(SM_CXSMICON) }.max(16);

    if let (Some(big), Some(small)) = (build_geometric_favicon(big_w), build_geometric_favicon(small_w)) {
        return (big, small);
    }

    let big_h = unsafe { GetSystemMetrics(SM_CYICON) }.max(32);
    let small_h = unsafe { GetSystemMetrics(SM_CYSMICON) }.max(16);
    let fallback = unsafe { LoadIconW(Some(instance), PCWSTR(std::ptr::without_provenance::<u16>(1))) }.unwrap_or_default();
    let big = load_icon_metric(instance, big_w, big_h).unwrap_or(fallback);
    let small = load_icon_metric(instance, small_w, small_h).unwrap_or(big);
    (big, small)
}

pub fn apply_window_icons(window: HWND, big: HICON, small: HICON) {
    if window.0.is_null() { return; }
    if !big.0.is_null() {
        unsafe { let _ = SendMessageW(window, WM_SETICON, Some(WPARAM(ICON_BIG as usize)), Some(LPARAM(big.0 as isize))); }
    }
    if !small.0.is_null() {
        unsafe { let _ = SendMessageW(window, WM_SETICON, Some(WPARAM(ICON_SMALL as usize)), Some(LPARAM(small.0 as isize))); }
    }
}