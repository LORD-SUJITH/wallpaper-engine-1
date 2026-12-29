$repo = "C:\dev\wallpaper-engine-1"
Set-Location $repo
$utf8 = [System.Text.UTF8Encoding]::new($false)

# 1. Set workspace version to 1.0.0
$rootCargo = Join-Path $repo "Cargo.toml"
$ct = [System.IO.File]::ReadAllText($rootCargo)
$ct = $ct.Replace('version = "3.0.0"', 'version = "1.0.0"')
[System.IO.File]::WriteAllText($rootCargo, $ct, $utf8)

# 2. Rebrand binaries, titles, AppData folder, pipes, and metadata across all crates
$files = Get-ChildItem (Join-Path $repo "crates") -Recurse -Include "*.rs","Cargo.toml"
$changed = 0

foreach ($f in $files) {
    $orig = [System.IO.File]::ReadAllText($f.FullName)
    $t = $orig
    $t = $t.Replace("LiteWallpaper.Runtime.exe", "WallpaperEngine1.Runtime.exe")
    $t = $t.Replace("LiteWallpaperRuntime.exe", "WallpaperEngine1Runtime.exe")
    $t = $t.Replace("litewallpaper.runtime.exe", "wallpaperengine1.runtime.exe")
    $t = $t.Replace("litewallpaperruntime.exe", "wallpaperengine1runtime.exe")
    $t = $t.Replace("LiteWallpaper.exe", "WallpaperEngine1.exe")
    $t = $t.Replace("LiteWallpaper.TaskbarTap", "WallpaperEngine1.TaskbarTap")
    $t = $t.Replace("LiteWallpaperControl", "WallpaperEngine1Control")
    $t = $t.Replace("LiteWallpaperRadialWheel", "WallpaperEngine1RadialWheel")
    $t = $t.Replace("LiteWallpaperRadialTrigger", "WallpaperEngine1RadialTrigger")
    $t = $t.Replace("LiteWallpaper", "WallpaperEngine1")
    $t = $t.Replace("Lite Wallpaper", "Wallpaper Engine 1.0")
    $t = $t.Replace("Hasib (@HM-dev3)", "Local Build")
    $t = $t.Replace("Copyright (c) 2026 Hasib (HM-dev3)", "Personal Offline Build")

    if ($t -ne $orig) {
        [System.IO.File]::WriteAllText($f.FullName, $t, $utf8)
        $changed++
    }
}

Write-Host "`nStep 3 DONE! Rebranded $changed files to Wallpaper Engine 1.0." -ForegroundColor Green