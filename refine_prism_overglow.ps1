$repo = "C:\dev\wallpaper-engine-1"
$dist = "C:\Apps\WallpaperEngine1"
Set-Location $repo
$u = [System.Text.UTF8Encoding]::new($false)

function PatchStrict($relPath, $oldText, $newText) {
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
        Write-Host "  (anchor note in $relPath)" -ForegroundColor DarkYellow
        return
    }
    [IO.File]::WriteAllText($full, $c, $u)
}

Write-Host "[1/5] Redesigning Prism into subtle moving optical overglow (search_hub.rs)..." -ForegroundColor Cyan
$shPath = "$repo\crates\litewall-win\src\search_hub.rs"
$sh = [IO.File]::ReadAllText($shPath)

$newPrismFn = @'
pub(crate) fn draw_optical_prism_animated(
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
    // Seamless periodic orbit so the overglow glides continuously with zero jumps
    let angle = phase * 0.85;
    let orbit = angle.cos();
    let tilt = angle.sin();
    let pos = (0.50 + 0.24 * orbit + (cursor_norm.clamp(0.0, 1.0) - 0.5) * 0.16).clamp(0.26, 0.74);

    // 1. Subtle moving internal pearl-glass sheen (clipped cleanly inside the glass)
    let inner = D2D_RECT_F {
        left: rect.left + 1.5,
        top: rect.top + 1.5,
        right: rect.right - 1.5,
        bottom: rect.bottom - 1.5,
    };
    unsafe { target.PushAxisAlignedClip(&inner, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE); }
    let sheen_x = rect.left + w * pos;
    let streaks: [(f32, f32, u32, f32); 3] = [
        (-16.0, 20.0, 0x7DD3FC, 0.032),
        (0.0,   30.0, 0xFFFFFF, 0.052),
        (16.0,  20.0, 0xE9D5FF, 0.028),
    ];
    for (dx, width, rgb, a) in streaks {
        let c = color_f(rgb, a * alpha);
        unsafe {
            brush.SetColor(&c);
            target.DrawLine(
                Vector2 { X: sheen_x + dx + 10.0, Y: rect.top - 8.0 },
                Vector2 { X: sheen_x + dx - h * 0.45, Y: rect.bottom + 8.0 },
                brush,
                width,
                None,
            );
        }
    }
    unsafe { target.PopAxisAlignedClip(); }

    // 2. Calm frosted-glass base hairline (keeps 65%+ of the rim refined & neutral)
    let base_rr = D2D1_ROUNDED_RECT { rect, radiusX: radius, radiusY: radius };
    let base_c = color_f(0xE2E8F0, 0.17 * alpha);
    unsafe {
        brush.SetColor(&base_c);
        target.DrawRoundedRectangle(&base_rr, brush, 1.0, None);
    }

    // 3. Moving chromatic overglow pocket: luminous pearl crest + soft pastel cyan/violet edges
    let mk_stops = |boost: f32| -> [D2D1_GRADIENT_STOP; 7] {
        [
            D2D1_GRADIENT_STOP { position: 0.00, color: color_f(0xFFFFFF, 0.01 * boost * alpha) },
            D2D1_GRADIENT_STOP { position: pos - 0.24, color: color_f(0x7DD3FC, 0.14 * boost * alpha) },
            D2D1_GRADIENT_STOP { position: pos - 0.10, color: color_f(0xBAE6FD, 0.36 * boost * alpha) },
            D2D1_GRADIENT_STOP { position: pos,        color: color_f(0xFFFFFF, 0.56 * boost * alpha) },
            D2D1_GRADIENT_STOP { position: pos + 0.10, color: color_f(0xF0ABFC, 0.30 * boost * alpha) },
            D2D1_GRADIENT_STOP { position: pos + 0.24, color: color_f(0xFDE68A, 0.12 * boost * alpha) },
            D2D1_GRADIENT_STOP { position: 1.00, color: color_f(0xFFFFFF, 0.01 * boost * alpha) },
        ]
    };

    let props = D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES {
        startPoint: Vector2 { X: rect.left, Y: rect.top + h * (0.25 + 0.22 * tilt) },
        endPoint: Vector2 { X: rect.right, Y: rect.bottom - h * (0.25 + 0.22 * tilt) },
    };

    // Pass A: Soft outer atmospheric overglow halo
    let outer_rect = D2D_RECT_F {
        left: rect.left - 1.2,
        top: rect.top - 1.2,
        right: rect.right + 1.2,
        bottom: rect.bottom + 1.2,
    };
    let outer_rr = D2D1_ROUNDED_RECT { rect: outer_rect, radiusX: radius + 1.2, radiusY: radius + 1.2 };
    let halo_stops = mk_stops(0.36);
    if let Ok(coll) = unsafe { target.CreateGradientStopCollection(&halo_stops, D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP) } {
        if let Ok(grad) = unsafe { target.CreateLinearGradientBrush(&props, None, &coll) } {
            unsafe { target.DrawRoundedRectangle(&outer_rr, &grad, 5.2, None); }
        }
    }

    // Pass B: Medium diffused overglow bloom
    let mid_stops = mk_stops(0.62);
    if let Ok(coll) = unsafe { target.CreateGradientStopCollection(&mid_stops, D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP) } {
        if let Ok(grad) = unsafe { target.CreateLinearGradientBrush(&props, None, &coll) } {
            unsafe { target.DrawRoundedRectangle(&base_rr, &grad, 2.4, None); }
        }
    }

    // Pass C: Crisp optical edge crest
    let core_stops = mk_stops(1.0);
    if let Ok(coll) = unsafe { target.CreateGradientStopCollection(&core_stops, D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP) } {
        if let Ok(grad) = unsafe { target.CreateLinearGradientBrush(&props, None, &coll) } {
            unsafe { target.DrawRoundedRectangle(&base_rr, &grad, 1.1, None); }
        }
    }

    // 4. Gliding specular top-bevel glint
    let spot = color_f(0xFFFFFF, 0.50 * alpha);
    unsafe {
        brush.SetColor(&spot);
        target.DrawLine(
            Vector2 { X: (sheen_x - 34.0).max(rect.left + radius), Y: rect.top + 0.8 },
            Vector2 { X: (sheen_x + 34.0).min(rect.right - radius), Y: rect.top + 0.8 },
            brush,
            1.2,
            None,
        );
    }
}

'@

$sh = [regex]::Replace(
    $sh,
    'pub\(crate\)\s+fn\s+draw_optical_prism_animated\([\s\S]*?(?=(?:///[^\r\n]*\r?\n)?pub\(crate\)\s+fn\s+draw_nitro_demon_effects)',
    $newPrismFn
)
[IO.File]::WriteAllText($shPath, $sh, $u)

# Add smooth 25 FPS ambient overglow motion to Search Hub while open (0% CPU when closed)
PatchStrict "crates\litewall-win\src\search_hub.rs" "const TIMER_SPRING: usize = 71;" "const TIMER_SPRING: usize = 71;`r`nconst TIMER_AMBIENT: usize = 72;"
PatchStrict "crates\litewall-win\src\search_hub.rs" "    timer_on: bool," "    timer_on: bool,`r`n    ambient_on: bool,`r`n    prism_phase: f32,"
PatchStrict "crates\litewall-win\src\search_hub.rs" "            timer_on: false," "            timer_on: false,`r`n            ambient_on: false,`r`n            prism_phase: 0.0,"
PatchStrict "crates\litewall-win\src\search_hub.rs" @"
    fn stop_timer(&mut self) {
        if self.timer_on && !self.hwnd.0.is_null() {
            unsafe { let _ = KillTimer(Some(self.hwnd), TIMER_SPRING); }
            self.timer_on = false;
        }
    }
"@ @"
    fn stop_timer(&mut self) {
        if self.timer_on && !self.hwnd.0.is_null() {
            unsafe { let _ = KillTimer(Some(self.hwnd), TIMER_SPRING); }
            self.timer_on = false;
        }
    }

    fn sync_ambient(&mut self) {
        let want = self.visible && !self.closing && (self.theme == THEME_PRISM || self.theme == THEME_NITRO);
        if want && !self.ambient_on && !self.hwnd.0.is_null() {
            unsafe { let _ = SetTimer(Some(self.hwnd), TIMER_AMBIENT, 40, None); }
            self.ambient_on = true;
        } else if !want && self.ambient_on && !self.hwnd.0.is_null() {
            unsafe { let _ = KillTimer(Some(self.hwnd), TIMER_AMBIENT); }
            self.ambient_on = false;
        }
    }
"@
PatchStrict "crates\litewall-win\src\search_hub.rs" @"
        self.render();
        self.force_foreground();
        self.start_timer();
"@ @"
        self.render();
        self.force_foreground();
        self.start_timer();
        self.sync_ambient();
"@
PatchStrict "crates\litewall-win\src\search_hub.rs" @"
    fn finish_hide(&mut self) {
        self.visible = false;
        self.closing = false;
        self.stop_timer();
"@ @"
    fn finish_hide(&mut self) {
        self.visible = false;
        self.closing = false;
        self.stop_timer();
        self.sync_ambient();
"@
PatchStrict "crates\litewall-win\src\search_hub.rs" @"
        if self.theme == THEME_PRISM {
            draw_optical_prism_effects(&target, &brush, shell_r, R_OUTER, a, self.cursor_norm);
        } else if self.theme == THEME_NITRO {
            draw_nitro_demon_effects(&target, &brush, shell_r, R_OUTER, a, self.cursor_norm, 0.0);
        } else {
"@ @"
        if self.theme == THEME_PRISM {
            draw_optical_prism_animated(&target, &brush, shell_r, R_OUTER, a, self.cursor_norm, self.prism_phase);
        } else if self.theme == THEME_NITRO {
            draw_nitro_demon_effects(&target, &brush, shell_r, R_OUTER, a, self.cursor_norm, self.prism_phase);
        } else {
"@
PatchStrict "crates\litewall-win\src\search_hub.rs" @"
            Hit::ThemeBtn => {
                self.theme = (self.theme + 1) % 4;
                save_theme(self.theme);
                self.mica_accent = windows_accent_rgb();
                self.render();
            }
"@ @"
            Hit::ThemeBtn => {
                self.theme = (self.theme + 1) % 4;
                save_theme(self.theme);
                self.mica_accent = windows_accent_rgb();
                self.sync_ambient();
                self.render();
            }
"@
PatchStrict "crates\litewall-win\src\search_hub.rs" "        WM_TIMER if wparam.0 == TIMER_SPRING => { state.tick_springs(); LRESULT(0) }" "        WM_TIMER if wparam.0 == TIMER_SPRING => { state.tick_springs(); LRESULT(0) }`r`n        WM_TIMER if wparam.0 == TIMER_AMBIENT => { if state.visible && !state.timer_on { state.prism_phase += 0.045; state.render(); } LRESULT(0) }"
PatchStrict "crates\litewall-win\src\search_hub.rs" "        self.inner.stop_timer();" "        self.inner.stop_timer();`r`n        self.inner.visible = false;`r`n        self.inner.sync_ambient();"

Write-Host "[2/5] Adding continuous 25 FPS ambient overglow drift (0% CPU when hidden) to mac_dock.rs..." -ForegroundColor Cyan
PatchStrict "crates\litewall-win\src\mac_dock.rs" "const TIMER_POLL: usize = 82;" "const TIMER_POLL: usize = 82;`r`nconst TIMER_AMBIENT: usize = 83;"
PatchStrict "crates\litewall-win\src\mac_dock.rs" "    anim_on: bool," "    anim_on: bool,`r`n    ambient_on: bool,"
PatchStrict "crates\litewall-win\src\mac_dock.rs" "            anim_on: false," "            anim_on: false,`r`n            ambient_on: false,"
PatchStrict "crates\litewall-win\src\mac_dock.rs" @"
    fn stop_anim(&mut self) {
        if self.anim_on && !self.hwnd.0.is_null() {
            unsafe { let _ = KillTimer(Some(self.hwnd), TIMER_ANIM); }
            self.anim_on = false;
        }
    }
"@ @"
    fn stop_anim(&mut self) {
        if self.anim_on && !self.hwnd.0.is_null() {
            unsafe { let _ = KillTimer(Some(self.hwnd), TIMER_ANIM); }
            self.anim_on = false;
        }
    }

    fn sync_ambient(&mut self) {
        let want = self.dock_active && self.win_shown && (self.theme == THEME_PRISM || self.theme == THEME_NITRO);
        if want && !self.ambient_on && !self.hwnd.0.is_null() {
            unsafe { let _ = SetTimer(Some(self.hwnd), TIMER_AMBIENT, 40, None); }
            self.ambient_on = true;
        } else if !want && self.ambient_on && !self.hwnd.0.is_null() {
            unsafe { let _ = KillTimer(Some(self.hwnd), TIMER_AMBIENT); }
            self.ambient_on = false;
        }
    }
"@
PatchStrict "crates\litewall-win\src\mac_dock.rs" @"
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
"@ @"
    fn show_win(&mut self) {
        if !self.win_shown && !self.hwnd.0.is_null() {
            self.win_shown = true;
            unsafe {
                let _ = ShowWindow(self.hwnd, SW_SHOWNOACTIVATE);
                let _ = SetWindowPos(self.hwnd, Some(HWND_TOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
            }
            self.sync_ambient();
        }
    }

    fn hide_win(&mut self) {
        if self.win_shown && !self.hwnd.0.is_null() {
            self.win_shown = false;
            self.sync_ambient();
            unsafe { let _ = ShowWindow(self.hwnd, SW_HIDE); }
        }
    }
"@
PatchStrict "crates\litewall-win\src\mac_dock.rs" @"
            self.start_anim();
        }
    }
"@ @"
            self.sync_ambient();
            self.start_anim();
        }
    }
"@
PatchStrict "crates\litewall-win\src\mac_dock.rs" @"
        if self.hovering && (self.theme == THEME_PRISM || self.theme == THEME_NITRO) {
            self.prism_phase += dt * 1.65;
        }
"@ @"
        if self.theme == THEME_PRISM || self.theme == THEME_NITRO {
            self.prism_phase += dt * if self.hovering { 1.45 } else { 1.12 };
        }
"@
PatchStrict "crates\litewall-win\src\mac_dock.rs" "        WM_TIMER if wparam.0 == TIMER_POLL => { state.poll_housekeeping(); LRESULT(0) }" "        WM_TIMER if wparam.0 == TIMER_POLL => { state.poll_housekeeping(); LRESULT(0) }`r`n        WM_TIMER if wparam.0 == TIMER_AMBIENT => { if !state.anim_on && state.win_shown && state.reveal.value > 0.4 { state.prism_phase += 0.045; state.render(); } LRESULT(0) }"
PatchStrict "crates\litewall-win\src\mac_dock.rs" "                let _ = KillTimer(Some(self.inner.hwnd), TIMER_POLL);" "                let _ = KillTimer(Some(self.inner.hwnd), TIMER_POLL);`r`n                let _ = KillTimer(Some(self.inner.hwnd), TIMER_AMBIENT);"

Write-Host "[3/5] Syncing continuous ambient overglow drift to smart_hud.rs..." -ForegroundColor Cyan
PatchStrict "crates\litewall-win\src\smart_hud.rs" "const TIMER_TICK: usize = 92;" "const TIMER_TICK: usize = 92;`r`nconst TIMER_AMBIENT: usize = 93;"
PatchStrict "crates\litewall-win\src\smart_hud.rs" "    anim_on: bool," "    anim_on: bool,`r`n    ambient_on: bool,"
PatchStrict "crates\litewall-win\src\smart_hud.rs" "            anim_on: false," "            anim_on: false,`r`n            ambient_on: false,"
PatchStrict "crates\litewall-win\src\smart_hud.rs" @"
    fn stop_anim(&mut self) {
        if self.anim_on && !self.hwnd.0.is_null() {
            unsafe { let _ = KillTimer(Some(self.hwnd), TIMER_ANIM); }
            self.anim_on = false;
        }
    }
"@ @"
    fn stop_anim(&mut self) {
        if self.anim_on && !self.hwnd.0.is_null() {
            unsafe { let _ = KillTimer(Some(self.hwnd), TIMER_ANIM); }
            self.anim_on = false;
        }
    }

    fn sync_ambient(&mut self) {
        let want = self.cfg.enabled && self.win_shown && (self.theme == THEME_PRISM || self.theme == THEME_NITRO);
        if want && !self.ambient_on && !self.hwnd.0.is_null() {
            unsafe { let _ = SetTimer(Some(self.hwnd), TIMER_AMBIENT, 40, None); }
            self.ambient_on = true;
        } else if !want && self.ambient_on && !self.hwnd.0.is_null() {
            unsafe { let _ = KillTimer(Some(self.hwnd), TIMER_AMBIENT); }
            self.ambient_on = false;
        }
    }
"@
PatchStrict "crates\litewall-win\src\smart_hud.rs" @"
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
"@ @"
    fn show_win(&mut self) {
        if !self.win_shown && !self.hwnd.0.is_null() {
            self.win_shown = true;
            unsafe {
                let _ = ShowWindow(self.hwnd, SW_SHOWNOACTIVATE);
                let _ = SetWindowPos(self.hwnd, Some(HWND_TOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
            }
            self.sync_ambient();
        }
    }

    fn hide_win(&mut self) {
        if self.win_shown && !self.hwnd.0.is_null() {
            self.win_shown = false;
            self.sync_ambient();
            unsafe { let _ = ShowWindow(self.hwnd, SW_HIDE); }
        }
    }
"@
PatchStrict "crates\litewall-win\src\smart_hud.rs" @"
        self.position_window();
        self.start_anim();
    }
"@ @"
        self.position_window();
        self.sync_ambient();
        self.start_anim();
    }
"@
PatchStrict "crates\litewall-win\src\smart_hud.rs" @"
        if self.hovering {
            self.prism_phase += dt * 1.65;
        }
"@ @"
        if self.theme == THEME_PRISM || self.theme == THEME_NITRO {
            self.prism_phase += dt * if self.hovering { 1.45 } else { 1.12 };
        }
"@
PatchStrict "crates\litewall-win\src\smart_hud.rs" "        WM_TIMER if wparam.0 == TIMER_TICK => { state.tick_poll(); LRESULT(0) }" "        WM_TIMER if wparam.0 == TIMER_TICK => { state.tick_poll(); LRESULT(0) }`r`n        WM_TIMER if wparam.0 == TIMER_AMBIENT => { if !state.anim_on && state.win_shown && state.reveal > 0.4 { state.prism_phase += 0.045; state.render(); } LRESULT(0) }"
PatchStrict "crates\litewall-win\src\smart_hud.rs" "                let _ = KillTimer(Some(self.inner.hwnd), TIMER_TICK);" "                let _ = KillTimer(Some(self.inner.hwnd), TIMER_TICK);`r`n                let _ = KillTimer(Some(self.inner.hwnd), TIMER_AMBIENT);"

Write-Host "[4/5] Softening Prism top accent line in main UI (render.rs)..." -ForegroundColor Cyan
PatchStrict "crates\litewall-ui\src\render.rs" "[0xFF5E7E, 0xFBBF24, 0x34D399, 0x38BDF8, 0x818CF8, 0xE879F9]" "[0x141D31, 0x38BDF8, 0xE0F2FE, 0xE9D5FF, 0x38BDF8, 0x141D31]"

Write-Host "[5/5] Compiling & launching..." -ForegroundColor Cyan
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
Write-Host "`nPRISM OVERGLOW LIVE! Enjoy the subtle moving pearl-chromatic overglow on Dock, HUD & Search Hub!" -ForegroundColor Green