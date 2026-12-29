$repo = "C:\dev\wallpaper-engine-1"
Set-Location $repo
$utf8 = [System.Text.UTF8Encoding]::new($false)

function PatchFile($relPath, $oldText, $newText) {
    $full = Join-Path $repo $relPath
    if (-not (Test-Path $full)) {
        Write-Host "Missing: $relPath" -ForegroundColor Yellow
        return
    }
    $content = [System.IO.File]::ReadAllText($full)
    if ($content.Contains($oldText)) {
        $content = $content.Replace($oldText, $newText)
        [System.IO.File]::WriteAllText($full, $content, $utf8)
    }
}

# 1. Delete Cloudflare folder and clear release identity
$cf = Join-Path $repo "cloudflare"
if (Test-Path $cf) { Remove-Item $cf -Recurse -Force }

$idFile = Join-Path $repo "release\identity.json"
if (Test-Path $idFile) {
    $idJson = '{"author":"Local Build","copyright":"Personal Offline Build","repository":"","support_url":"","update_url":""}'
    [System.IO.File]::WriteAllText($idFile, $idJson, $utf8)
}

# 2. Clear GitHub & update URLs in build.rs
PatchFile "crates\litewall-core\build.rs" "https://github.com/HM-dev3/lite-wallpaper/issues" ""
PatchFile "crates\litewall-core\build.rs" "https://github.com/HM-dev3/lite-wallpaper" ""
PatchFile "crates\litewall-core\build.rs" "https://api.github.com/repos/HM-dev3/lite-wallpaper/releases/latest" ""

# 3. Disable WinHTTP update checks completely
PatchFile "crates\litewall-win\src\updates.rs" "pub fn load_state() -> UpdateState {" 'pub fn load_state() -> UpdateState { if std::env::var_os("WE1_NEVER").is_none() { return UpdateState::default(); }'
PatchFile "crates\litewall-win\src\updates.rs" "pub fn save_state(state: &UpdateState) {" 'pub fn save_state(state: &UpdateState) { if std::env::var_os("WE1_NEVER").is_none() { let _ = state; return; }'
PatchFile "crates\litewall-win\src\updates.rs" "pub fn check_for_update(forced: bool) -> Option<UpdateInfo> {" 'pub fn check_for_update(forced: bool) -> Option<UpdateInfo> { if std::env::var_os("WE1_NEVER").is_none() { let _ = forced; return None; }'
PatchFile "crates\litewall-runtime\src\controller.rs" "fn service_update_check(&mut self) {" 'fn service_update_check(&mut self) { if std::env::var_os("WE1_NEVER").is_none() { return; }'
PatchFile "crates\litewall-ui\src\app.rs" "fn spawn_update_check(&self) {" 'fn spawn_update_check(&self) { if std::env::var_os("WE1_NEVER").is_none() { return; }'

# 4. Strip author social & donation links
PatchFile "crates\litewall-ui\src\social_links.rs" "https://buymeacoffee.com/Lite.Wallpaper" ""
PatchFile "crates\litewall-ui\src\social_links.rs" "buymeacoffee.com/Lite.Wallpaper" "Offline Build"
PatchFile "crates\litewall-ui\src\social_links.rs" "https://github.com/HM-dev3" ""
PatchFile "crates\litewall-ui\src\social_links.rs" "https://t.me/hasib_on" ""
PatchFile "crates\litewall-ui\src\social_links.rs" "https://x.com/hasib_on" ""
PatchFile "crates\litewall-ui\src\social_links.rs" "https://www.instagram.com/hasib_on_?jplx=MTV6bnNvMDF1c3V1cA==" ""
PatchFile "crates\litewall-ui\src\social_links.rs" "https://tiktok.com/@hasib_on" ""
PatchFile "crates\litewall-ui\src\social_links.rs" "https://www.facebook.com/share/19vHjuY2Ys/" ""

Write-Host "`nStep 2 DONE! Changed files:" -ForegroundColor Green
git status -s