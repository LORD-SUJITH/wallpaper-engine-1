$repo = "C:\dev\wallpaper-engine-1"
$dist = "C:\Apps\WallpaperEngine1"
Set-Location $repo
$u = [System.Text.UTF8Encoding]::new($false)

Write-Host "[1/5] Syncing save_theme() in search_hub.rs to switch taskbar.json + notify runtime..." -ForegroundColor Cyan
$shPath = "$repo\crates\litewall-win\src\search_hub.rs"
$sh = [IO.File]::ReadAllText($shPath)

$oldSave = @"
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
"@

$newSave = @"
pub fn save_theme(theme: u8) {
    let Some(dir) = data_dir() else { return };
    let _ = std::fs::create_dir_all(&dir);
    let (name, tb_json) = match theme {
        THEME_NITRO => (
            "nitro",
            r#"{"all_monitors":true,"corner_radius":14,"enabled":true,"floating":true,"hide_border":true,"margin_x":12,"margin_y":4,"maximized_style":"same","opacity":84,"schema":1,"start_menu_style":"same","style":"pill","tint_rgb":2492942,"use_accent_color":false,"win11_xaml_tap":true}"#,
        ),
        THEME_MICA => (
            "mica",
            r#"{"all_monitors":true,"corner_radius":14,"enabled":true,"floating":true,"hide_border":true,"margin_x":12,"margin_y":4,"maximized_style":"same","opacity":65,"schema":1,"start_menu_style":"same","style":"islands","tint_rgb":0,"use_accent_color":true,"win11_xaml_tap":true}"#,
        ),
        THEME_PRISM => (
            "prism",
            r#"{"all_monitors":true,"corner_radius":0,"enabled":true,"floating":false,"hide_border":true,"margin_x":12,"margin_y":4,"maximized_style":"same","opacity":0,"schema":1,"start_menu_style":"same","style":"prism","tint_rgb":0,"use_accent_color":false,"win11_xaml_tap":true}"#,
        ),
        _ => (
            "obsidian",
            r#"{"all_monitors":true,"corner_radius":0,"enabled":true,"floating":false,"hide_border":true,"margin_x":12,"margin_y":4,"maximized_style":"same","opacity":72,"schema":1,"start_menu_style":"same","style":"clear","tint_rgb":592396,"use_accent_color":false,"win11_xaml_tap":true}"#,
        ),
    };
    let _ = std::fs::write(dir.join("theme.json"), format!("{{\"theme\":\"{name}\"}}"));
    let _ = std::fs::write(dir.join("taskbar.json"), tb_json);

    // Tell runtime controller to reload taskbar.json & apply immediately (id 99)
    let ctrl_cls = to_wide(crate::desktop::CONTROLLER_CLASS);
    unsafe {
        if let Ok(ch) = FindWindowW(PCWSTR(ctrl_cls.as_ptr()), PCWSTR::null()) {
            if !ch.0.is_null() {
                let _ = PostMessageW(Some(ch), 0x0312, WPARAM(99), LPARAM(0));
            }
        }
    }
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
"@

$oldCrlf = $oldSave.Replace("`r`n", "`n").Replace("`n", "`r`n")
$oldLf   = $oldSave.Replace("`r`n", "`n")
if ($sh.Contains($oldCrlf)) {
    $sh = $sh.Replace($oldCrlf, $newSave)
} elseif ($sh.Contains($oldLf)) {
    $sh = $sh.Replace($oldLf, $newSave)
} elseif (-not $sh.Contains("WPARAM(99)")) {
    Write-Host "ERROR: save_theme anchor not found in search_hub.rs" -ForegroundColor Red
    return
}
[IO.File]::WriteAllText($shPath, $sh, $u)

Write-Host "[2/5] Wiring live taskbar.json reload on theme switch in controller.rs..." -ForegroundColor Cyan
$ctrlPath = "$repo\crates\litewall-runtime\src\controller.rs"
$cc = [IO.File]::ReadAllText($ctrlPath)
if (-not $cc.Contains("if id == 99 {")) {
    $m = [regex]::Match($cc, 'let\s+\w+\s*=\s*self\.directory\.join\("taskbar\.json"\);[\s\S]{1,360}?self\.taskbar_settings\s*=\s*parsed;\s*\}\s*\}')
    if (-not $m.Success) {
        Write-Host "ERROR: could not locate taskbar.json loader block in controller.rs" -ForegroundColor Red
        return
    }
    $loaderBlock = $m.Value
    $oldHook = @"
            QueuedMsg::Hotkey { id } => {
                if let Some(action) = HotkeyAction::from_id(id.max(0) as usize) {
                    self.handle_hotkey_action(action);
                }
            }
"@
    $newHook = @"
            QueuedMsg::Hotkey { id } => {
                if id == 99 {
                    $loaderBlock
                    self.taskbar.apply(&self.taskbar_settings);
                    self.mac_dock.notify_reload();
                    self.smart_hud.notify_reload();
                } else if let Some(action) = HotkeyAction::from_id(id.max(0) as usize) {
                    self.handle_hotkey_action(action);
                }
            }
"@
    $ohCrlf = $oldHook.Replace("`r`n", "`n").Replace("`n", "`r`n")
    $ohLf   = $oldHook.Replace("`r`n", "`n")
    if ($cc.Contains($ohCrlf)) {
        $cc = $cc.Replace($ohCrlf, $newHook)
    } elseif ($cc.Contains($ohLf)) {
        $cc = $cc.Replace($ohLf, $newHook)
    } else {
        Write-Host "ERROR: QueuedMsg::Hotkey anchor not found in controller.rs" -ForegroundColor Red
        return
    }
    [IO.File]::WriteAllText($ctrlPath, $cc, $u)
}

Write-Host "[3/5] Making Windows taskbar restore guaranteed (never stuck in auto-hide) in mac_dock.rs..." -ForegroundColor Cyan
$mdPath = "$repo\crates\litewall-win\src\mac_dock.rs"
$md = [IO.File]::ReadAllText($mdPath)
$oldRestore = @"
        if let Some(prev) = guard.take() {
            if let Some(tray) = find_primary_tray() {
                let mut abd = AppBarData {
                    cb_size: std::mem::size_of::<AppBarData>() as u32,
                    hwnd: tray,
                    u_callback_message: 0,
                    u_edge: 3,
                    rc: RECT::default(),
                    l_param: prev,
                };
                unsafe { let _ = SHAppBarMessage(ABM_SETSTATE, &mut abd); }
            }
        }
"@
$newRestore = @"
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
"@
$orCrlf = $oldRestore.Replace("`r`n", "`n").Replace("`n", "`r`n")
$orLf   = $oldRestore.Replace("`r`n", "`n")
if ($md.Contains($orCrlf)) {
    $md = $md.Replace($orCrlf, $newRestore)
} elseif ($md.Contains($orLf)) {
    $md = $md.Replace($orLf, $newRestore)
}
[IO.File]::WriteAllText($mdPath, $md, $u)

Write-Host "[4/5] Syncing SmartHud theme polling so rainbow drops immediately on Nitro / Obsidian / Mica..." -ForegroundColor Cyan
$hudPath = "$repo\crates\litewall-win\src\smart_hud.rs"
$hc = [IO.File]::ReadAllText($hudPath)
$oldPoll = 'if new_cfg != self.cfg || new_prism != self.prism_mode || new_op != self.bar_opacity || new_rad != self.bar_radius {'
$newPoll = 'let new_theme = load_theme(); if new_cfg != self.cfg || new_prism != self.prism_mode || new_op != self.bar_opacity || new_rad != self.bar_radius || new_theme != self.theme {'
if ($hc.Contains($oldPoll)) {
    $hc = $hc.Replace($oldPoll, $newPoll)
    [IO.File]::WriteAllText($hudPath, $hc, $u)
}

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
Write-Host "`nFIXED! Switch between Obsidian, Nitro, Mica, and Prism in Preferences (or Search Hub) to see the taskbar & HUD switch live!" -ForegroundColor Green