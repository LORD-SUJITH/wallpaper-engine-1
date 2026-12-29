$repo = "C:\dev\wallpaper-engine-1"
$dist = "C:\Apps\WallpaperEngine1"
Set-Location $repo
$u = [System.Text.UTF8Encoding]::new($false)

# 1. Finish Build 1 fix (safe to re-run)
$a = Join-Path $repo "crates\litewall-ui\src\app.rs"
$t = [IO.File]::ReadAllText($a)
$t = $t.Replace("if id == SUPPORT_BUTTON {`r`n            return;", "if id == SUPPORT_BUTTON {`r`n            let _ = id;")
$t = $t.Replace("if id == SUPPORT_BUTTON {`n            return;", "if id == SUPPORT_BUTTON {`n            let _ = id;")
[IO.File]::WriteAllText($a, $t, $u)

$s = Join-Path $repo "crates\litewall-win\src\shell_icons.rs"
$t = [IO.File]::ReadAllText($s)
$t = $t.Replace("LiteWallpaper.exe", "WallpaperEngine1.exe").Replace("LiteWallpaper", "WallpaperEngine1").Replace("Lite Wallpaper", "Wallpaper Engine 1.0")
[IO.File]::WriteAllText($s, $t, $u)

Write-Host "[1/2] Compiling Build 1..." -ForegroundColor Cyan
cargo build --release --workspace
if ($LASTEXITCODE -eq 0) {
    Stop-Process -Name "WallpaperEngine1","WallpaperEngine1.Runtime" -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
    Copy-Item "$repo\target\release\WallpaperEngine1.exe"        "$dist\WallpaperEngine1.exe" -Force
    Copy-Item "$repo\target\release\WallpaperEngine1Runtime.exe" "$dist\WallpaperEngine1.Runtime.exe" -Force
    Copy-Item "$repo\target\release\litewall_taskbar_tap.dll"    "$dist\WallpaperEngine1.TaskbarTap.dll" -Force
    Start-Process "$dist\WallpaperEngine1.exe"
    Write-Host "BUILD 1 SUCCESS!" -ForegroundColor Green
} else {
    Write-Host "Build 1 failed - send me the red error above." -ForegroundColor Red
}

# 2. Grab exact 5 hook signatures for zero-error Build 2
Write-Host "[2/2] Exporting splice_points.txt for Build 2..." -ForegroundColor Cyan
$out = Join-Path $repo "splice_points.txt"
& {
    "=== 1. HOTKEYS.RS (lines 95+) ==="
    Get-Content "$repo\crates\litewall-win\src\hotkeys.rs" | Select-Object -Skip 94
    "=== 2. CONTROLLER.RS HOTKEY & PUMP ==="
    Select-String -Path "$repo\crates\litewall-runtime\src\controller.rs" -Pattern "QueuedMsg::Hotkey|WM_HOTKEY_MSG|HotkeyAction::|radial\.tick|radial\.toggle" -Context 3,10
    "=== 3. D2D_SHARED.RS (lines 75+) ==="
    Get-Content "$repo\crates\litewall-win\src\d2d_shared.rs" | Select-Object -Skip 74
    "=== 4. SHELL_ICONS.RS IconCache (lines 455-525) ==="
    Get-Content "$repo\crates\litewall-win\src\shell_icons.rs" | Select-Object -Skip 454 -First 70
    "=== 5. RENDER.RS button() & CANVAS.RS fill/rgba ==="
    Select-String -Path "$repo\crates\litewall-ui\src\render.rs" -Pattern "pub fn button|pub fn shell" -Context 0,35
    Select-String -Path "$repo\crates\litewall-ui\src\canvas.rs" -Pattern "pub fn fill|pub fn rgba|pub fn label" -Context 0,8
    "=== 6. LITEWALL-WIN LIB.RS ==="
    Get-Content "$repo\crates\litewall-win\src\lib.rs"
} | Out-File $out -Encoding UTF8
notepad $out