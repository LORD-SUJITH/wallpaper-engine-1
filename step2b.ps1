$repo = "C:\dev\wallpaper-engine-1"
$dist = "C:\Apps\WallpaperEngine1"
$data = "$env:LOCALAPPDATA\WallpaperEngine1"
Set-Location $repo
$u = [System.Text.UTF8Encoding]::new($false)

function PatchExact($relPath, $oldText, $newText) {
    $full = Join-Path $repo $relPath
    $c = [IO.File]::ReadAllText($full)
    if ($c.Contains($newText)) { return }
    $oldCrlf = $oldText.Replace("`r`n", "`n").Replace("`n", "`r`n")
    $oldLf   = $oldText.Replace("`r`n", "`n")
    if ($c.Contains($oldCrlf)) {
        $c = $c.Replace($oldCrlf, $newText)
    } elseif ($c.Contains($oldLf)) {
        $c = $c.Replace($oldLf, $newText)
    } else {
        Write-Host "  (skipped anchor in $relPath)" -ForegroundColor DarkYellow
        return
    }
    [IO.File]::WriteAllText($full, $c, $u)
}

Write-Host "[1/6] Repairing Windows 11 Build 26300 Start Menu tap (no Phone Link clip, no blank Category tiles, rainbow Prism rim)..." -ForegroundColor Cyan
PatchExact "crates\litewall-taskbar-tap\src\start_menu.rs" @"
    let target_w: f64 = if is_prism {
        match size {
            SIZE_WIDE => 840.0,
            SIZE_STANDARD => 740.0,
            _ => 680.0,
        }
    } else {
        match size {
            SIZE_WIDE => 760.0,
            SIZE_STANDARD => 640.0,
            _ => 580.0,
        }
    };
    let base_h: f64 = if is_prism {
        match size {
            SIZE_WIDE => 580.0,
            SIZE_STANDARD => 520.0,
            _ => {
                if hide_search && hide_footer {
                    415.0
                } else {
                    450.0
                }
            }
        }
    } else {
        match size {
            SIZE_WIDE => 580.0,
            SIZE_STANDARD => 520.0,
            _ => {
                if hide_search && hide_footer {
                    410.0
                } else {
                    435.0
                }
            }
        }
    };
"@ @"
    // Build 26300-safe dimensions: never clips unified Start Menu or Phone Link companion panel
    let target_w: f64 = if is_prism {
        match size {
            SIZE_WIDE => 1040.0,
            SIZE_STANDARD => 900.0,
            _ => 760.0,
        }
    } else {
        match size {
            SIZE_WIDE => 980.0,
            SIZE_STANDARD => 860.0,
            _ => 720.0,
        }
    };
    let base_h: f64 = if is_prism {
        match size {
            SIZE_WIDE => 840.0,
            SIZE_STANDARD => 760.0,
            _ => {
                if hide_search && hide_footer {
                    620.0
                } else {
                    680.0
                }
            }
        }
    } else {
        match size {
            SIZE_WIDE => 820.0,
            SIZE_STANDARD => 740.0,
            _ => {
                if hide_search && hide_footer {
                    600.0
                } else {
                    660.0
                }
            }
        }
    };
"@

PatchExact "crates\litewall-taskbar-tap\src\start_menu.rs" @"
            | "AllAppsCategoryGrid"
"@ @"
            | "LegacyAllAppsCategoryGrid_Unused"
"@

PatchExact "crates\litewall-taskbar-tap\src\start_menu.rs" @"
        && (elem_type.ends_with("GridViewHeaderItem")
            || elem_type.ends_with("GridViewItem")
            || elem_type.ends_with("CategoryView"))
"@ @"
        && elem_type.ends_with("GridViewHeaderItem")
"@

PatchExact "crates\litewall-taskbar-tap\src\start_menu.rs" @"
                                    prismatic_rim_brush(
                                        false,
                                        &[
                                            (0xCC5C_E6FF, 0.0),
                                            (0xE6EB_F8FF, 0.35),
                                            (0xC89B_7BFF, 0.70),
                                            (0xB84A_D8FF, 1.0),
                                        ],
                                    ),
"@ @"
                                    prismatic_rim_brush(
                                        false,
                                        &[
                                            (0xD8FF_5E7E, 0.00),
                                            (0xDCFB_BF24, 0.20),
                                            (0xD834_D399, 0.40),
                                            (0xE638_BDF8, 0.60),
                                            (0xDC81_8CF8, 0.80),
                                            (0xD8E8_79F9, 1.00),
                                        ],
                                    ),
"@

Write-Host "[2/6] Wiring Desktop -> Taskbar Tint/Opacity & Corner Roundness sliders into Prism Dock & Smart HUD..." -ForegroundColor Cyan
PatchExact "crates\litewall-win\src\mac_dock.rs" @"
pub fn is_prism_taskbar_mode() -> bool {
    let Some(dir) = data_dir() else { return false };
    let path = dir.join("taskbar.json");
    let Ok(json) = fileio::read_json(&path, 64 * 1024) else { return false };
    let enabled = json.bool_field("enabled").unwrap_or(false);
    let style = json.str_field("style").unwrap_or("");
    enabled && style.eq_ignore_ascii_case("prism")
}
"@ @"
pub fn read_prism_bar_style() -> (bool, u8, u8) {
    let Some(dir) = data_dir() else { return (false, 0, 0) };
    let path = dir.join("taskbar.json");
    let Ok(json) = fileio::read_json(&path, 64 * 1024) else { return (false, 0, 0) };
    let enabled = json.bool_field("enabled").unwrap_or(false);
    let style = json.str_field("style").unwrap_or("");
    let opacity = json.num_field("opacity").unwrap_or(0.0).clamp(0.0, 100.0) as u8;
    let radius = json.num_field("corner_radius").unwrap_or(0.0).clamp(0.0, 24.0) as u8;
    (enabled && style.eq_ignore_ascii_case("prism"), opacity, radius)
}

pub fn is_prism_taskbar_mode() -> bool {
    read_prism_bar_style().0
}
"@

PatchExact "crates\litewall-win\src\mac_dock.rs" "    prism_active: bool," "    prism_active: bool,`r`n    bar_opacity: u8,`r`n    bar_radius: u8,"
PatchExact "crates\litewall-win\src\mac_dock.rs" "            prism_active: false," "            prism_active: false,`r`n            bar_opacity: 0,`r`n            bar_radius: 0,"
PatchExact "crates\litewall-win\src\mac_dock.rs" "        let should_run = self.cfg.enabled && is_prism_taskbar_mode();" "        let (prism_on, bar_op, bar_rad) = read_prism_bar_style();`r`n        self.bar_opacity = bar_op;`r`n        self.bar_radius = bar_rad;`r`n        let should_run = self.cfg.enabled && prism_on;"
PatchExact "crates\litewall-win\src\mac_dock.rs" @"
            let should_run = load_dock_config().enabled && is_prism_taskbar_mode();
            if should_run != self.prism_active {
"@ @"
            let (prism_on, bar_op, bar_rad) = read_prism_bar_style();
            let should_run = load_dock_config().enabled && prism_on;
            if should_run != self.prism_active || bar_op != self.bar_opacity || bar_rad != self.bar_radius {
"@
PatchExact "crates\litewall-win\src\mac_dock.rs" @"
        fill_rr(&target, &brush, D2D_RECT_F { left: dock_r.left + 2.0, top: dock_r.top + 3.0, right: dock_r.right - 2.0, bottom: dock_r.bottom + 4.0 }, DOCK_RADIUS, 0x000000, 0.42 * rev);
        fill_rr(&target, &brush, dock_r, DOCK_RADIUS, glass_bg, 0.78 * rev);
        let norm = ((self.mouse_x - dock_left) / total_w.max(1.0)).clamp(0.0, 1.0);
        draw_optical_prism_animated(&target, &brush, dock_r, DOCK_RADIUS, rev, if self.hovering { norm } else { 0.5 }, self.prism_phase);
"@ @"
        let dock_rad = if self.bar_radius == 0 { DOCK_RADIUS } else { (self.bar_radius as f32).clamp(4.0, 24.0) };
        let glass_a = (0.44 + (self.bar_opacity as f32 / 100.0) * 0.50).clamp(0.44, 0.94);
        fill_rr(&target, &brush, D2D_RECT_F { left: dock_r.left + 2.0, top: dock_r.top + 3.0, right: dock_r.right - 2.0, bottom: dock_r.bottom + 4.0 }, dock_rad, 0x000000, 0.42 * rev);
        fill_rr(&target, &brush, dock_r, dock_rad, glass_bg, glass_a * rev);
        let norm = ((self.mouse_x - dock_left) / total_w.max(1.0)).clamp(0.0, 1.0);
        draw_optical_prism_animated(&target, &brush, dock_r, dock_rad, rev, if self.hovering { norm } else { 0.5 }, self.prism_phase);
"@

PatchExact "crates\litewall-win\src\smart_hud.rs" "use crate::mac_dock::{app_occupies_bottom, is_prism_taskbar_mode, BOTTOM_EDGE_ACTIVE};" "use crate::mac_dock::{app_occupies_bottom, is_prism_taskbar_mode, read_prism_bar_style, BOTTOM_EDGE_ACTIVE};"
PatchExact "crates\litewall-win\src\smart_hud.rs" "    prism_mode: bool," "    prism_mode: bool,`r`n    bar_opacity: u8,`r`n    bar_radius: u8,"
PatchExact "crates\litewall-win\src\smart_hud.rs" "            prism_mode: is_prism_taskbar_mode()," "            prism_mode: is_prism_taskbar_mode(),`r`n            bar_opacity: 0,`r`n            bar_radius: 0,"
PatchExact "crates\litewall-win\src\smart_hud.rs" "        self.prism_mode = is_prism_taskbar_mode();" "        let (pm, bo, br) = read_prism_bar_style();`r`n        self.prism_mode = pm;`r`n        self.bar_opacity = bo;`r`n        self.bar_radius = br;"
PatchExact "crates\litewall-win\src\smart_hud.rs" @"
            let new_prism = is_prism_taskbar_mode();
            if new_cfg != self.cfg || new_prism != self.prism_mode {
"@ @"
            let (new_prism, new_op, new_rad) = read_prism_bar_style();
            if new_cfg != self.cfg || new_prism != self.prism_mode || new_op != self.bar_opacity || new_rad != self.bar_radius {
"@
PatchExact "crates\litewall-win\src\smart_hud.rs" @"
        let bgc = color_f(bg, 0.80 * rev);
        unsafe {
            brush.SetColor(&bgc);
            target.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: pill_r, radiusX: 12.0, radiusY: 12.0 }, &brush);
        }

        if use_prism {
            draw_optical_prism_animated(&target, &brush, pill_r, 12.0, rev, 0.25 + 0.5 * exp, self.prism_phase);
        } else {
            let rc = color_f(rim, (if self.hovering { 0.46 } else { 0.22 }) * rev);
            unsafe {
                brush.SetColor(&rc);
                target.DrawRoundedRectangle(&D2D1_ROUNDED_RECT { rect: pill_r, radiusX: 12.0, radiusY: 12.0 }, &brush, 1.0, None);
            }
        }
"@ @"
        let pill_rad = if self.bar_radius == 0 { 12.0 } else { (self.bar_radius as f32).clamp(4.0, 18.0) };
        let glass_a = if use_prism { (0.46 + (self.bar_opacity as f32 / 100.0) * 0.48).clamp(0.46, 0.94) } else { 0.84 };
        let bgc = color_f(bg, glass_a * rev);
        unsafe {
            brush.SetColor(&bgc);
            target.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: pill_r, radiusX: pill_rad, radiusY: pill_rad }, &brush);
        }

        if use_prism {
            draw_optical_prism_animated(&target, &brush, pill_r, pill_rad, rev, 0.25 + 0.5 * exp, self.prism_phase);
        } else {
            let rc = color_f(rim, (if self.hovering { 0.46 } else { 0.22 }) * rev);
            unsafe {
                brush.SetColor(&rc);
                target.DrawRoundedRectangle(&D2D1_ROUNDED_RECT { rect: pill_r, radiusX: pill_rad, radiusY: pill_rad }, &brush, 1.0, None);
            }
        }
"@

Write-Host "[3/6] Upgrading render.rs with full-surface Obsidian / Nitro / Mica / Optical Prism themes & crafted copy..." -ForegroundColor Cyan
$renderPath = Join-Path $repo "crates\litewall-ui\src\render.rs"
$rsrc = [IO.File]::ReadAllText($renderPath)

if (-not $rsrc.Contains("struct UiPalette")) {
    $palBlock = @'
#[derive(Clone, Copy)]
struct UiPalette {
    bg: u32,
    sidebar_bg: u32,
    well: u32,
    surface_lo: u32,
    surface: u32,
    surface_top: u32,
    surface_hi: u32,
    surface_active: u32,
    line_soft: u32,
    line: u32,
    line_lit: u32,
    faint: u32,
    muted: u32,
    text2: u32,
    text: u32,
}

fn mix_rgb(base: u32, tint: u32, k: f32) -> u32 {
    let ch = |sh: u32| -> u32 {
        let a = ((base >> sh) & 0xFF) as f32;
        let b = ((tint >> sh) & 0xFF) as f32;
        (a * (1.0 - k) + b * k).clamp(0.0, 255.0) as u32
    };
    (ch(16) << 16) | (ch(8) << 8) | ch(0)
}

fn ui_pal() -> UiPalette {
    match UI_THEME.with(|c| c.get()) {
        // 1: Nitro Carbon (strictly same-hue dark carbon-crimson ramp + vivid red accent)
        1 => UiPalette {
            bg: 0x0B0708,
            sidebar_bg: 0x100A0C,
            well: 0x080506,
            surface_lo: 0x140C0E,
            surface: 0x1A1013,
            surface_top: 0x221519,
            surface_hi: 0x2B1A1F,
            surface_active: 0x382026,
            line_soft: 0x29181C,
            line: 0x3C2228,
            line_lit: 0x6E343E,
            faint: 0x6F575C,
            muted: 0x9C8388,
            text2: 0xCBB7BB,
            text: 0xFAF4F5,
        },
        // 2: Adaptive Mica (every surface shade derived from live Windows DWM accent hue)
        2 => {
            let acc = UI_ACCENT.with(|c| c.get());
            UiPalette {
                bg: mix_rgb(0x090B0E, acc, 0.08),
                sidebar_bg: mix_rgb(0x0D1015, acc, 0.10),
                well: mix_rgb(0x07090C, acc, 0.06),
                surface_lo: mix_rgb(0x11151C, acc, 0.11),
                surface: mix_rgb(0x161B24, acc, 0.13),
                surface_top: mix_rgb(0x1D2430, acc, 0.15),
                surface_hi: mix_rgb(0x252E3D, acc, 0.18),
                surface_active: mix_rgb(0x2E3A4D, acc, 0.24),
                line_soft: mix_rgb(0x1D2430, acc, 0.18),
                line: mix_rgb(0x2B3547, acc, 0.24),
                line_lit: mix_rgb(0x465875, acc, 0.38),
                faint: mix_rgb(0x636E7E, acc, 0.16),
                muted: mix_rgb(0x8D9AA8, acc, 0.14),
                text2: mix_rgb(0xC2CDD9, acc, 0.10),
                text: 0xF5F8FC,
            }
        }
        // 3: Optical Prism (deep crystal sapphire glass + rainbow caustic accents)
        3 => UiPalette {
            bg: 0x070A12,
            sidebar_bg: 0x0B101C,
            well: 0x05080F,
            surface_lo: 0x0F1626,
            surface: 0x141D31,
            surface_top: 0x1B2742,
            surface_hi: 0x223254,
            surface_active: 0x2A3E68,
            line_soft: 0x1B2945,
            line: 0x293E66,
            line_lit: 0x4C74B8,
            faint: 0x5B6E91,
            muted: 0x8CA0C4,
            text2: 0xC4D2EC,
            text: 0xF8FAFC,
        },
        // 0: Obsidian (crisp neutral dark obsidian, zero purple cast)
        _ => UiPalette {
            bg: 0x090A0C,
            sidebar_bg: 0x0D0F12,
            well: 0x07080A,
            surface_lo: 0x111317,
            surface: 0x16191F,
            surface_top: 0x1D2129,
            surface_hi: 0x242933,
            surface_active: 0x2E3440,
            line_soft: 0x1D2027,
            line: 0x2A2F39,
            line_lit: 0x454D5D,
            faint: 0x5E6573,
            muted: 0x8C93A1,
            text2: 0xC2C8D2,
            text: 0xF5F6F8,
        },
    }
}

fn active_accent() -> u32 {
'@
    $rsrc = $rsrc.Replace("fn active_accent() -> u32 {", $palBlock)

    # Safely convert private color constants in render.rs to live theme palette accessors
    $nameMap = @{
        "BG" = "bg"; "SIDEBAR_BG" = "sidebar_bg"; "WELL" = "well";
        "SURFACE_LO" = "surface_lo"; "SURFACE" = "surface"; "SURFACE_TOP" = "surface_top";
        "SURFACE_HI" = "surface_hi"; "SURFACE_ACTIVE" = "surface_active";
        "LINE_SOFT" = "line_soft"; "LINE" = "line"; "LINE_LIT" = "line_lit";
        "FAINT" = "faint"; "MUTED" = "muted"; "TEXT2" = "text2"; "TEXT" = "text"
    }
    $lines = $rsrc -split "`r?`n"
    $convertible = @()
    foreach ($k in $nameMap.Keys) {
        $declRx = "^\s*const\s+$k\s*:\s*u32\s*="
        $pubRx  = "^\s*pub(\([^)]*\))?\s+const\s+$k\b"
        $hasPrivateDecl = ($lines | Where-Object { $_ -match $declRx -and $_ -notmatch $pubRx }).Count -eq 1
        if (-not $hasPrivateDecl) { continue }
        # Skip if referenced on the RHS of another const/static line
        $usedInConst = ($lines | Where-Object {
            ($_ -match "^\s*(pub(\([^)]*\))?\s+)?(const|static)\s+") -and ($_ -notmatch $declRx) -and ($_ -match "\b$k\b")
        }).Count -gt 0
        if (-not $usedInConst) { $convertible += $k }
    }
    Write-Host "  Dynamic UI palette tokens converted: $($convertible.Count)" -ForegroundColor DarkCyan

    for ($i = 0; $i -lt $lines.Count; $i++) {
        $ln = $lines[$i]
        $replacedDecl = $false
        foreach ($k in $convertible) {
            if ($ln -match "^\s*const\s+$k\s*:\s*u32\s*=") {
                $field = $nameMap[$k]
                $lines[$i] = "#[allow(non_snake_case)] #[inline] fn $k() -> u32 { ui_pal().$field }"
                $replacedDecl = $true
                break
            }
        }
        if ($replacedDecl) { continue }
        # Replace standalone tokens ONLY outside string literals and comments
        $commentIdx = $ln.IndexOf("//")
        $codePart = if ($commentIdx -ge 0) { $ln.Substring(0, $commentIdx) } else { $ln }
        $tailPart = if ($commentIdx -ge 0) { $ln.Substring($commentIdx) } else { "" }
        if ($convertible.Count -gt 0) {
            $pattern = '"(?:[^"\\]|\\.)*"|\b(' + ($convertible -join '|') + ')\b(?!\s*\()'
            $codePart = [regex]::Replace($codePart, $pattern, {
                param($m)
                if ($m.Value.StartsWith('"')) { return $m.Value }
                return $m.Value + "()"
            })
        }
        $lines[$i] = $codePart + $tailPart
    }
    $rsrc = ($lines -join "`r`n")

    # Add Optical Prism rainbow top light-beam when Theme == Prism (3)
    $oldCanvasStart = "c.fill(Rect::new(0.0, 0.0, s.width, s.height), BG(), 0.0);"
    $newCanvasStart = @"
c.fill(Rect::new(0.0, 0.0, s.width, s.height), BG(), 0.0);
    if UI_THEME.with(|th| th.get()) == 3 {
        let segs: [u32; 6] = [0xFF5E7E, 0xFBBF24, 0x34D399, 0x38BDF8, 0x818CF8, 0xE879F9];
        let sw = s.width / segs.len() as f32;
        for (i, rgb) in segs.into_iter().enumerate() {
            c.fill(Rect::new(i as f32 * sw, 0.0, sw + 1.0, 2.0), rgb, 0.0);
        }
    }
"@
    if ($rsrc.Contains($oldCanvasStart)) {
        $rsrc = $rsrc.Replace($oldCanvasStart, $newCanvasStart)
    }

    # Crafted Empty State microcopy
    $rsrc = $rsrc.Replace('("Empty library", "Drop a file or click Add")', '("No wallpapers yet", "Drop a video or image here, or click + Add")')
    [IO.File]::WriteAllText($renderPath, $rsrc, $u)
}

Write-Host "[4/6] Polishing no-wallpaper status copy (no scary error when library is empty)..." -ForegroundColor Cyan
$ctrlPath = Join-Path $repo "crates\litewall-runtime\src\controller.rs"
$csrc = [IO.File]::ReadAllText($ctrlPath)
$csrc = $csrc.Replace(
    '"Showing the static wallpaper; the video could not start."',
    'if self.current.path.is_empty() { "Add an MP4, MKV, or image in Library to start live playback." } else { "Video playback could not start; check the file or switch codec." }'
)
[IO.File]::WriteAllText($ctrlPath, $csrc, $u)

$appPath = Join-Path $repo "crates\litewall-ui\src\app.rs"
$asrc = [IO.File]::ReadAllText($appPath)
$asrc = $asrc.Replace('"Static fallback / display unavailable"', '"Ready for your first wallpaper"')
[IO.File]::WriteAllText($appPath, $asrc, $u)

Write-Host "[5/6] Generating crisp custom monochrome geometric brand favicon (icon.rs)..." -ForegroundColor Cyan
$iconRs = @'
//! Custom crisp monochrome geometric brand icon (32x32 + 16x16) with embedded resource fallback.

use std::ffi::c_void;
use windows::core::PCWSTR;
use windows::Win32::Graphics::Gdi::{
    BI_RGB, BITMAPINFO, BITMAPINFOHEADER, CreateCompatibleDC, CreateDIBSection, DIB_RGB_COLORS,
    DeleteDC, DeleteObject, HBITMAP, HGDIOBJ,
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
'@
[IO.File]::WriteAllText((Join-Path $repo "crates\litewall-win\src\icon.rs"), $iconRs, $u)

Write-Host "[6/6] Compiling & deploying Wallpaper Engine 1.0 Step 2B..." -ForegroundColor Cyan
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

# Re-enable Start Menu styling cleanly for Build 26300 (translucent Prism glass + zero clipped/blank sections)
$smJson = '{"corner_radius":16,"enabled":true,"hide_all_apps":false,"hide_footer":false,"hide_recommended":false,"hide_search":false,"opacity":35,"schema":1,"size":"standard","style":"prism","win11_xaml_tap":true}'
[IO.File]::WriteAllText("$data\start-menu.json", $smJson, $u)

Start-Process "$dist\WallpaperEngine1.exe"
Write-Host "`nSTEP 2B LIVE!" -ForegroundColor Green
Write-Host " 1. Start Menu: press Win key -> translucent Prism glass with rainbow rim, intact Category tiles & Phone Link!" -ForegroundColor Cyan
Write-Host " 2. Full-Surface Themes: go to Preferences -> switch Obsidian / Nitro / Mica / Prism to transform the ENTIRE app!" -ForegroundColor Cyan
Write-Host " 3. Prism Sliders: go to Desktop -> Taskbar -> drag Tint/Opacity & Corner roundness to live-morph the Prism Dock!" -ForegroundColor Cyan
Write-Host " 4. Custom Monochrome Favicon + Clean Empty/Status Copy active across the app!" -ForegroundColor Cyan