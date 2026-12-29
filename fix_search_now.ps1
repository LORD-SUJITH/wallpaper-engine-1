$repo = "C:\dev\wallpaper-engine-1"
$dist = "C:\Apps\WallpaperEngine1"
Set-Location $repo
$u = [System.Text.UTF8Encoding]::new($false)

Write-Host "[1/4] Fixing Search Hub foreground focus & keyboard capture (search_hub.rs)..." -ForegroundColor Cyan
$shPath = "$repo\crates\litewall-win\src\search_hub.rs"
$sh = [IO.File]::ReadAllText($shPath)

$oldOpen = @"
        self.render();
        unsafe {
            let _ = SetWindowPos(self.hwnd, Some(HWND_TOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
            let _ = BringWindowToTop(self.hwnd);
            let _ = SetForegroundWindow(self.hwnd);
            let _ = SetFocus(Some(self.hwnd));
        }
        self.start_timer();
"@

$newOpen = @"
        self.render();
        unsafe {
            // Unlock Windows foreground focus from background runtime process so typing works immediately
            windows::Win32::UI::Input::KeyboardAndMouse::keybd_event(
                0x12,
                0,
                windows::Win32::UI::Input::KeyboardAndMouse::KEYBD_EVENT_FLAGS(0),
                0,
            );
            windows::Win32::UI::Input::KeyboardAndMouse::keybd_event(
                0x12,
                0,
                windows::Win32::UI::Input::KeyboardAndMouse::KEYEVENTF_KEYUP,
                0,
            );
            let _ = ShowWindow(self.hwnd, windows::Win32::UI::WindowsAndMessaging::SW_SHOW);
            let _ = SetWindowPos(
                self.hwnd,
                Some(HWND_TOPMOST),
                self.win_x,
                self.win_y,
                0,
                0,
                SWP_NOSIZE | SWP_SHOWWINDOW,
            );
            let _ = BringWindowToTop(self.hwnd);
            let _ = SetForegroundWindow(self.hwnd);
            let _ = SetFocus(Some(self.hwnd));
        }
        self.start_timer();
"@

if ($sh.Contains($oldOpen.Replace("`r`n", "`n").Replace("`n", "`r`n"))) {
    $sh = $sh.Replace($oldOpen.Replace("`r`n", "`n").Replace("`n", "`r`n"), $newOpen)
} elseif ($sh.Contains($oldOpen.Replace("`r`n", "`n"))) {
    $sh = $sh.Replace($oldOpen.Replace("`r`n", "`n"), $newOpen)
} else {
    Write-Host "  (search_hub.rs open block already patched or modified)" -ForegroundColor DarkYellow
}
[IO.File]::WriteAllText($shPath, $sh, $u)

Write-Host "[2/4] Adding fallback hotkey (Ctrl+Alt+S) if Ctrl+Shift+Space is taken by Windows (hotkeys.rs)..." -ForegroundColor Cyan
$hkPath = "$repo\crates\litewall-win\src\hotkeys.rs"
$hk = [IO.File]::ReadAllText($hkPath)
$oldReg = 'self.search_registered = unsafe { RegisterHotKey(Some(hwnd), HotkeyAction::SearchHub as i32, HOT_KEY_MODIFIERS(MOD_CONTROL.0 | MOD_SHIFT.0 | MOD_NOREPEAT.0), 0x20) }.is_ok();'
$newReg = 'self.search_registered = unsafe { RegisterHotKey(Some(hwnd), HotkeyAction::SearchHub as i32, HOT_KEY_MODIFIERS(MOD_CONTROL.0 | MOD_SHIFT.0 | MOD_NOREPEAT.0), 0x20) }.is_ok() || unsafe { RegisterHotKey(Some(hwnd), HotkeyAction::SearchHub as i32, HOT_KEY_MODIFIERS(MOD_CONTROL.0 | MOD_ALT.0 | MOD_NOREPEAT.0), 0x53) }.is_ok();'
if ($hk.Contains($oldReg)) {
    $hk = $hk.Replace($oldReg, $newReg)
    [IO.File]::WriteAllText($hkPath, $hk, $u)
}

Write-Host "[3/4] Compiling..." -ForegroundColor Cyan
cargo build --release --workspace
if ($LASTEXITCODE -ne 0) {
    Write-Host "`nCompile failed! Paste the red error lines above." -ForegroundColor Red
    return
}

Write-Host "[4/4] Deploying & restarting..." -ForegroundColor Green
Stop-Process -Name "WallpaperEngine1","WallpaperEngine1.Runtime" -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 600
Copy-Item "$repo\target\release\WallpaperEngine1.exe"        "$dist\WallpaperEngine1.exe" -Force
Copy-Item "$repo\target\release\WallpaperEngine1Runtime.exe" "$dist\WallpaperEngine1.Runtime.exe" -Force
Copy-Item "$repo\target\release\litewall_taskbar_tap.dll"    "$dist\WallpaperEngine1.TaskbarTap.dll" -Force

Start-Process "$dist\WallpaperEngine1.exe"
Write-Host "`nSEARCH HUB FIXED! Press Ctrl+Shift+Space (or Ctrl+Alt+S / Dock Search icon) and start typing." -ForegroundColor Green