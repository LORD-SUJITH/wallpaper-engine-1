$repo = "C:\dev\wallpaper-engine-1"
$dist = "C:\Apps\WallpaperEngine1"
$data = "$env:LOCALAPPDATA\WallpaperEngine1"
Set-Location $repo
$utf8 = [System.Text.UTF8Encoding]::new($false)

function PatchFile($relPath, $oldText, $newText) {
    $full = Join-Path $repo $relPath
    if (-not (Test-Path $full)) { Write-Host "Missing: $relPath" -ForegroundColor Yellow; return }
    $content = [System.IO.File]::ReadAllText($full)
    if ($content.Contains($oldText)) {
        $content = $content.Replace($oldText, $newText)
        [System.IO.File]::WriteAllText($full, $content, $utf8)
    }
}

Write-Host "[1/6] Stopping running Wallpaper Engine 1.0 processes..." -ForegroundColor Cyan
Stop-Process -Name "WallpaperEngine1","WallpaperEngine1.Runtime" -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 600

Write-Host "[2/6] Wiping all creator links, handles, and Support button..." -ForegroundColor Cyan
$cleanSocial = @'
#[allow(dead_code)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SocialPlatform {
    Github,
    Telegram,
    X,
    Instagram,
    Tiktok,
    Facebook,
}

#[allow(dead_code)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SocialLink {
    pub platform: SocialPlatform,
    pub name: &'static str,
    pub subtitle: &'static str,
    pub url: &'static str,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct WallpaperSource {
    pub name: &'static str,
    pub subtitle: &'static str,
    pub url: &'static str,
}

#[allow(dead_code)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SupportLink {
    pub name: &'static str,
    pub label: &'static str,
    pub subtitle: &'static str,
    pub url: &'static str,
}

pub const SUPPORT_LINK: SupportLink = SupportLink {
    name: "",
    label: "",
    subtitle: "",
    url: "",
};

pub struct WallpaperSources;

impl WallpaperSources {
    #[allow(non_upper_case_globals)]
    pub const all: [WallpaperSource; 2] = [
        WallpaperSource {
            name: "WallpaperWaves",
            subtitle: "wallpaperwaves.com",
            url: "https://wallpaperwaves.com/",
        },
        WallpaperSource {
            name: "MotionBGs",
            subtitle: "motionbgs.com",
            url: "https://motionbgs.com/",
        },
    ];
}

pub struct SocialLinks;

impl SocialLinks {
    #[allow(non_upper_case_globals)]
    pub const all: [SocialLink; 0] = [];
}
'@
[System.IO.File]::WriteAllText((Join-Path $repo "crates\litewall-ui\src\social_links.rs"), $cleanSocial, $utf8)

PatchFile "crates\litewall-ui\src\render.rs" "pub const SUPPORT_PILL_W: f32 = 104.0;" "pub const SUPPORT_PILL_W: f32 = 0.0;"
PatchFile "crates\litewall-ui\src\render.rs" "let support_reserve = SUPPORT_PILL_W + 10.0;" "let support_reserve = 0.0;"

PatchFile "crates\litewall-ui\src\app.rs" 'widget.name = "Support Wallpaper Engine 1.0 (Buy Me a Coffee)".into();' 'widget.name = String::new(); widget.visible = false;'
PatchFile "crates\litewall-ui\src\app.rs" "} else if placement.id == SUPPORT_BUTTON {`r`n                placement.visible = true;`r`n                placement.rect = support_rect;" "} else if placement.id == SUPPORT_BUTTON {`r`n                placement.visible = false;`r`n                placement.rect = Rect::default();"
PatchFile "crates\litewall-ui\src\app.rs" "} else if placement.id == SUPPORT_BUTTON {`n                placement.visible = true;`n                placement.rect = support_rect;" "} else if placement.id == SUPPORT_BUTTON {`n                placement.visible = false;`n                placement.rect = Rect::default();"
PatchFile "crates\litewall-ui\src\app.rs" "if let Some(widget) = self.controls.get_mut(&SUPPORT_BUTTON) {`r`n            widget.visible = true;`r`n            widget.rect = support_rect;" "if let Some(widget) = self.controls.get_mut(&SUPPORT_BUTTON) {`r`n            widget.visible = false;`r`n            widget.rect = Rect::default();"
PatchFile "crates\litewall-ui\src\app.rs" "if let Some(widget) = self.controls.get_mut(&SUPPORT_BUTTON) {`n            widget.visible = true;`n            widget.rect = support_rect;" "if let Some(widget) = self.controls.get_mut(&SUPPORT_BUTTON) {`n            widget.visible = false;`n            widget.rect = Rect::default();"
PatchFile "crates\litewall-ui\src\app.rs" "render::support_pill(&mut self.canvas, rect, &component);" "let _ = (rect, &component);"
PatchFile "crates\litewall-ui\src\app.rs" "self.open_external(SUPPORT_LINK.url);" "return;"
PatchFile "crates\litewall-core\src\updates.rs" "HM-dev3/lite-wallpaper" "local/wallpaper-engine-1"

Write-Host "[3/6] Replacing Drive D with native NitroSense shortcut..." -ForegroundColor Cyan
PatchFile "crates\litewall-core\src\radial.rs" '"drive_d", "notepad",' '"drive_d", "nitrosense", "notepad",'
PatchFile "crates\litewall-core\src\radial.rs" 'RadialItem::new("drive_d", "Drive D", "action:drive_d", "", "action"),' 'RadialItem::new("nitrosense", "NitroSense", "action:nitrosense", "", "action"),'
PatchFile "crates\litewall-core\src\radial.rs" '("drive_d", "Drive D", "action:drive_d"),' '("nitrosense", "NitroSense", "action:nitrosense"),'

$nitroIcon = @'
            "nitrosense" => {
                let candidates = [
                    r"C:\Program Files\Acer\NitroSense\NitroSense.exe",
                    r"C:\Program Files (x86)\Acer\NitroSense\NitroSense.exe",
                ];
                candidates
                    .iter()
                    .find(|p| std::path::Path::new(p).exists())
                    .map(|p| (*p).to_string())
                    .or_else(|| Some(format!(r"{sys}\Taskmgr.exe")))
            }
            "drive_d" => {
'@
PatchFile "crates\litewall-win\src\shell_icons.rs" '            "drive_d" => {' $nitroIcon

$nitroExec = @'
                "nitrosense" => {
                    shell_open(
                        owner_hwnd,
                        "open",
                        &format!(r"{sys}\explorer.exe"),
                        r"shell:AppsFolder\ULICTekInc.NitroSenseforNotebook_nt9dgb7efx6bt!NitroSense",
                    )?;
                    Ok(RadialLaunchOutcome::Launched)
                }
                "drive_d" => {
'@
PatchFile "crates\litewall-win\src\shell_icons.rs" '                "drive_d" => {' $nitroExec

Write-Host "[4/6] Incremental compile (usually ~30-60 seconds)..." -ForegroundColor Cyan
cargo build --release --workspace
if ($LASTEXITCODE -ne 0) {
    Write-Host "Compile failed! Send me the red error lines above." -ForegroundColor Red
    return
}

Write-Host "[5/6] Deploying updated app + tuning live configs (HUD, Glass Pill, NitroSense)..." -ForegroundColor Cyan
Copy-Item "$repo\target\release\WallpaperEngine1.exe"        "$dist\WallpaperEngine1.exe" -Force
Copy-Item "$repo\target\release\WallpaperEngine1Runtime.exe" "$dist\WallpaperEngine1.Runtime.exe" -Force
Copy-Item "$repo\target\release\litewall_taskbar_tap.dll"    "$dist\WallpaperEngine1.TaskbarTap.dll" -Force

if (Test-Path "$data\taskbar-hud.json") {
    $h = [System.IO.File]::ReadAllText("$data\taskbar-hud.json")
    $h = $h.Replace('"avoid_widgets":false', '"avoid_widgets":true').Replace('"show_gpu":true', '"show_gpu":false')
    [System.IO.File]::WriteAllText("$data\taskbar-hud.json", $h, $utf8)
}
if (Test-Path "$data\taskbar.json") {
    $tb = '{"all_monitors":true,"corner_radius":14,"enabled":true,"floating":true,"hide_border":true,"margin_x":12,"margin_y":4,"maximized_style":"same","opacity":32,"schema":1,"start_menu_style":"same","style":"pill","tint_rgb":0,"use_accent_color":false,"win11_xaml_tap":true}'
    [System.IO.File]::WriteAllText("$data\taskbar.json", $tb, $utf8)
}
if (Test-Path "$data\start-menu.json") {
    $sm = '{"corner_radius":24,"enabled":true,"hide_all_apps":true,"hide_footer":false,"hide_recommended":true,"hide_search":false,"opacity":28,"schema":1,"size":"standard","style":"prism","win11_xaml_tap":true}'
    [System.IO.File]::WriteAllText("$data\start-menu.json", $sm, $utf8)
}
if (Test-Path "$data\radial-wheel.json") {
    $rw = [System.IO.File]::ReadAllText("$data\radial-wheel.json")
    $rw = $rw.Replace('"id":"drive_d","kind":"action","label":"Drive D","target":"action:drive_d"', '"id":"nitrosense","kind":"action","label":"NitroSense","target":"action:nitrosense"')
    [System.IO.File]::WriteAllText("$data\radial-wheel.json", $rw, $utf8)
}

Write-Host "[6/6] Launching Wallpaper Engine 1.0 + scanning renderer for Build 2..." -ForegroundColor Green
Start-Process "$dist\WallpaperEngine1.exe"

$scan = "$repo\ui_engine_scan.txt"
& {
    "=== RENDER.RS PALETTE & PREFS ==="
    Get-Content "$repo\crates\litewall-ui\src\render.rs" | Select-Object -Skip 85 -First 115
    "=== RENDER.RS PREFS RIGHT PANE ==="
    Select-String -Path "$repo\crates\litewall-ui\src\render.rs" -Pattern "Social|Community|Creator|Download|WallpaperWaves|Connect|Preferences" -Context 4,8 | Select-Object -First 15
    "=== CANVAS.RS TOP 120 ==="
    Get-Content "$repo\crates\litewall-ui\src\canvas.rs" -TotalCount 120
    "=== CONTROLLER.RS HOTKEY & LOOP ==="
    Select-String -Path "$repo\crates\litewall-runtime\src\controller.rs" -Pattern "WM_HOTKEY|HotkeyAction|RadialMenu|radial" -Context 3,8 | Select-Object -First 20
    "=== WIDGET_PROVIDERS SPOTLIGHT ==="
    Get-Content "$repo\crates\litewall-win\src\widget_providers.rs" | Select-Object -Skip 2525 -First 130
} | Out-File $scan -Encoding UTF8
notepad $scan