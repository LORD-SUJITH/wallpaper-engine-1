$repo = "C:\dev\wallpaper-engine-1"
$dist = "C:\Apps\WallpaperEngine1"
Set-Location $repo
$u = [System.Text.UTF8Encoding]::new($false)

$appPath = Join-Path $repo "crates\litewall-ui\src\app.rs"
$c = [System.IO.File]::ReadAllText($appPath)

# 1. Remove the mutable spring-kick block from read-only view(&self)
$springBlock = @'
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
'@
$c = $c.Replace($springBlock + "`r`n", "").Replace($springBlock + "`n", "")

# 2. Place the spring-kick block inside paint_widget(&mut self) instead
$paintAnchor = "        let ht = self.spring_hover.get(&widget.id)"
if (-not $c.Contains("self.last_spring_hovered = self.hovered;")) {
    $c = $c.Replace($paintAnchor, $springBlock + "`r`n" + $paintAnchor)
}

# 3. Remove the duplicate click handler from paint_widget (keep it only in product_action)
$dupPattern = '(?s)        if \(SOCIAL_BUTTON_BASE\.\.=SOCIAL_BUTTON_BASE \+ 2\)\.contains\(&id\) \{.*?        let social_end = SOCIAL_BUTTON_BASE \+ SocialLinks::all\.len\(\) as i32;\r?\n        if \(SOCIAL_BUTTON_BASE\.\.social_end\)\.contains\(&widget\.id\) \{'
$keepPaint = "        let social_end = SOCIAL_BUTTON_BASE + SocialLinks::all.len() as i32;`r`n        if (SOCIAL_BUTTON_BASE..social_end).contains(&widget.id) {"
$c = [regex]::Replace($c, $dupPattern, $keepPaint, 1)

[System.IO.File]::WriteAllText($appPath, $c, $u)

Write-Host "[1/2] Compiling Wallpaper Engine 1.0 Build 2..." -ForegroundColor Cyan
cargo build --release --workspace
if ($LASTEXITCODE -ne 0) {
    Write-Host "Build failed - paste the red error lines above." -ForegroundColor Red
    return
}

Write-Host "[2/2] Deploying & launching Wallpaper Engine 1.0..." -ForegroundColor Green
Stop-Process -Name "WallpaperEngine1","WallpaperEngine1.Runtime" -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 500
Copy-Item "$repo\target\release\WallpaperEngine1.exe"        "$dist\WallpaperEngine1.exe" -Force
Copy-Item "$repo\target\release\WallpaperEngine1Runtime.exe" "$dist\WallpaperEngine1.Runtime.exe" -Force
Copy-Item "$repo\target\release\litewall_taskbar_tap.dll"    "$dist\WallpaperEngine1.TaskbarTap.dll" -Force

Start-Process "$dist\WallpaperEngine1.exe"
Write-Host "`nBUILD 2 LIVE! Press Ctrl+Shift+Space anywhere to open your Glass Pill Search Hub." -ForegroundColor Green