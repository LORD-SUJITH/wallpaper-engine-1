$ErrorActionPreference = "Continue"
$repo = "C:\dev\wallpaper-engine-1"
$dist = "C:\Apps\WallpaperEngine1"
$data = "$env:LOCALAPPDATA\WallpaperEngine1"
$hist = "$env:APPDATA\Microsoft\Windows\PowerShell\PSReadLine\ConsoleHost_history.txt"
$utf8 = [System.Text.UTF8Encoding]::new($false)
$u    = $utf8
$log  = Join-Path $repo "restore_log.txt"

Stop-Process -Name "WallpaperEngine1","WallpaperEngine1.Runtime","StartMenuExperienceHost" -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 700

# Protect custom .rs files and user JSON files before touching repo
$bakRs = Join-Path $repo "_backup_custom_rs"
New-Item -ItemType Directory -Path $bakRs -Force | Out-Null
foreach ($f in @("app_icons.rs","desktop_icons.rs","drag_wheel.rs","mac_dock.rs","search_hub.rs","smart_hud.rs")) {
    $src = Join-Path $repo "crates\litewall-win\src\$f"
    $dst = Join-Path $bakRs $f
    if ((Test-Path $src) -and -not (Test-Path $dst)) { Copy-Item $src $dst -Force }
}

$bakJson = Join-Path $repo "_backup_appdata_json"
New-Item -ItemType Directory -Path $bakJson -Force | Out-Null
foreach ($jf in @("config.json","theme.json","radial-wheel.json","selection.json")) {
    $p = Join-Path $data $jf
    if (Test-Path $p) { Copy-Item $p (Join-Path $bakJson $jf) -Force }
}

function Patch-Text($relPath, [scriptblock]$fn) {
    $full = Join-Path $repo $relPath
    if (-not (Test-Path $full)) { return $false }
    $t = [System.IO.File]::ReadAllText($full)
    $n = & $fn $t
    if ($n -ne $t) { [System.IO.File]::WriteAllText($full, $n, $utf8); return $true }
    return $false
}

function Run-Ps1($name) {
    $p = Join-Path $repo $name
    if (-not (Test-Path $p)) { Write-Host "  [skip] $name" -ForegroundColor Yellow; return }
    Write-Host -NoNewline "  [ps1] $name ... " -ForegroundColor DarkGray

    $raw = [IO.File]::ReadAllText($p)
    $tokens = $null; $errs = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($raw, [ref]$tokens, [ref]$errs)

    $blocked = '^(cargo|cargo\.exe|notepad|notepad\.exe|start-process|start|saps|invoke-item|ii|explorer|explorer\.exe|start-sleep|sleep|read-host|pause|stop-process|spps|kill|cmd|cmd\.exe|powershell|powershell\.exe|pwsh|pwsh\.exe)$'
    $cmds = $ast.FindAll({
        param($n)
        if ($n -is [System.Management.Automation.Language.CommandAst]) {
            $cn = $n.GetCommandName()
            if ($cn) {
                $leaf = [IO.Path]::GetFileName($cn)
                if ($leaf -match $blocked -or $leaf -match '\.txt$') { return $true }
            }
        }
        return $false
    }, $true)

    $sorted = @($cmds | Sort-Object { $_.Extent.StartOffset })
    $outer = New-Object System.Collections.Generic.List[object]
    $lastEnd = -1
    foreach ($c in $sorted) {
        if ($c.Extent.StartOffset -ge $lastEnd) {
            $outer.Add($c)
            $lastEnd = $c.Extent.EndOffset
        }
    }

    $clean = $raw
    for ($i = $outer.Count - 1; $i -ge 0; $i--) {
        $ext = $outer[$i].Extent
        $clean = $clean.Substring(0, $ext.StartOffset) + "__skip" + $clean.Substring($ext.EndOffset)
    }

    $tmp = Join-Path $repo "_clean_step.ps1"
    [IO.File]::WriteAllText($tmp, $clean, $utf8)

    $wrap = Join-Path $repo "_step_wrap.ps1"
    $wlines = @(
        'param($scriptPath, $repoPath)'
        'Set-Location $repoPath'
        'function __skip { $global:LASTEXITCODE = 0 }'
        '& $scriptPath'
    )
    [IO.File]::WriteAllLines($wrap, $wlines, $utf8)

    $proc = Start-Process "powershell.exe" -ArgumentList @("-NoProfile","-NonInteractive","-ExecutionPolicy","Bypass","-File",$wrap,$tmp,$repo) -WindowStyle Hidden -PassThru
    if (-not $proc.WaitForExit(10000)) {
        & taskkill /T /F /PID $proc.Id 2>$null | Out-Null
        Write-Host "TIMEOUT" -ForegroundColor Yellow
    } else {
        Write-Host "ok" -ForegroundColor DarkGreen
    }
}
Write-Host "[1/6] Resetting tracked base to d544430..." -ForegroundColor Cyan
git -C $repo reset --hard d544430 | Out-Null

Write-Host "[2/6] Applying offline & branding base..." -ForegroundColor Cyan
if (Test-Path "$repo\cloudflare") { Remove-Item "$repo\cloudflare" -Recurse -Force }
if (Test-Path "$repo\release\identity.json") {
    $idJson = '{"author":"Local Build","copyright":"Personal Offline Build","repository":"","support_url":"","update_url":""}'
    [System.IO.File]::WriteAllText("$repo\release\identity.json", $idJson, $utf8)
}
Patch-Text "crates\litewall-core\build.rs" { param($t)
    $t.Replace("https://github.com/HM-dev3/lite-wallpaper/issues", "").Replace("https://github.com/HM-dev3/lite-wallpaper", "").Replace("https://api.github.com/repos/HM-dev3/lite-wallpaper/releases/latest", "")
} | Out-Null
Patch-Text "crates\litewall-win\src\updates.rs" { param($t)
    $t.Replace("pub fn load_state() -> UpdateState {", 'pub fn load_state() -> UpdateState { if std::env::var_os("WE1_NEVER").is_none() { return UpdateState::default(); }').Replace("pub fn save_state(state: &UpdateState) {", 'pub fn save_state(state: &UpdateState) { if std::env::var_os("WE1_NEVER").is_none() { let _ = state; return; }').Replace("pub fn check_for_update(forced: bool) -> Option<UpdateInfo> {", 'pub fn check_for_update(forced: bool) -> Option<UpdateInfo> { if std::env::var_os("WE1_NEVER").is_none() { let _ = forced; return None; }')
} | Out-Null
Patch-Text "crates\litewall-runtime\src\controller.rs" { param($t)
    $t.Replace("fn service_update_check(&mut self) {", "fn service_update_check(&mut self) { if true { return; }")
} | Out-Null
Patch-Text "crates\litewall-ui\src\app.rs" { param($t)
    $t.Replace("fn spawn_update_check(&self) {", "fn spawn_update_check(&self) { if true { return; }")
} | Out-Null
Patch-Text "crates\litewall-ui\src\social_links.rs" { param($t)
    $t.Replace("https://buymeacoffee.com/Lite.Wallpaper", "").Replace("buymeacoffee.com/Lite.Wallpaper", "Offline Build").Replace("https://github.com/HM-dev3", "").Replace("https://t.me/hasib_on", "").Replace("https://x.com/hasib_on", "").Replace("https://www.instagram.com/hasib_on_?jplx=MTV6bnNvMDF1c3V1cA==", "").Replace("https://tiktok.com/@hasib_on", "").Replace("https://www.facebook.com/share/19vHjuY2Ys/", "")
} | Out-Null
Patch-Text "Cargo.toml" { param($t) $t.Replace('version = "3.0.0"', 'version = "1.0.0"') } | Out-Null

Write-Host "[3/6] Replaying Dec 20 feature scripts..." -ForegroundColor Cyan
Run-Ps1 "step2.ps1"
Run-Ps1 "step3.ps1"
Run-Ps1 "build1.ps1"

# NitroSense radial action
$radFile = Get-ChildItem "$repo\crates\litewall-win\src" -Filter "*.rs" |
    Select-String -Pattern '"drive_d" => \{' | Select-Object -First 1 -ExpandProperty Path
if ($radFile) {
    $rc = [System.IO.File]::ReadAllText($radFile)
    if (-not $rc.Contains('"nitrosense"')) {
        $iconPatch = @'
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
        $execPatch = @'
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
        $rc = [regex]::Replace($rc, '(?m)^            "drive_d" => \{', [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $iconPatch }, 1)
        $rc = [regex]::Replace($rc, '(?m)^                "drive_d" => \{', [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $execPatch }, 1)
        [System.IO.File]::WriteAllText($radFile, $rc, $utf8)
    }
}

Patch-Text "crates\litewall-ui\src\app.rs" { param($t)
    $t.Replace("if id == SUPPORT_BUTTON {`r`n            return;", "if id == SUPPORT_BUTTON {`r`n            let _ = id;").Replace("if id == SUPPORT_BUTTON {`n            return;", "if id == SUPPORT_BUTTON {`n            let _ = id;")
} | Out-Null
Patch-Text "crates\litewall-win\src\shell_icons.rs" { param($t)
    $t.Replace("LiteWallpaper.exe", "WallpaperEngine1.exe").Replace("LiteWallpaper", "WallpaperEngine1").Replace("Lite Wallpaper", "Wallpaper Engine 1.0")
} | Out-Null

Run-Ps1 "prep_build2.ps1"
Run-Ps1 "build2.ps1"
Run-Ps1 "fix_build2.ps1"
Run-Ps1 "build3.ps1"

Patch-Text "crates\litewall-runtime\src\controller.rs" { param($t)
    if (-not $t.Contains('let rad_path = self.directory.join("radial-wheel.json");')) {
        $fix = '        self.mac_dock.start();' + "`r`n" + '        let rad_path = self.directory.join("radial-wheel.json");'
        $t.Replace('        self.mac_dock.start();', $fix)
    } else { $t }
} | Out-Null

Run-Ps1 "build4a.ps1"
Run-Ps1 "build5.ps1"
Run-Ps1 "repair_step1.ps1"
Run-Ps1 "repair_step2a.ps1"
Run-Ps1 "fix_fullscreen_blend.ps1"
Run-Ps1 "fix_search_now.ps1"
Run-Ps1 "fix_search_replace.ps1"
Run-Ps1 "step2b.ps1"
Run-Ps1 "fix_theme_taskbar.ps1"
Run-Ps1 "theme_and_layouts.ps1"
Run-Ps1 "refine_prism_overglow.ps1"
Run-Ps1 "finish_build.ps1"

Patch-Text "crates\litewall-win\src\icon.rs" { param($t)
    $t.Replace("DeleteDC, DeleteObject, HBITMAP, HGDIOBJ,", "DeleteDC, DeleteObject, HGDIOBJ,")
} | Out-Null

# Restore your 6 untouched final custom .rs modules (already have all Dec 20-21 fixes)
foreach ($f in @("app_icons.rs","desktop_icons.rs","drag_wheel.rs","mac_dock.rs","search_hub.rs","smart_hud.rs")) {
    $src = Join-Path $bakRs $f
    if (Test-Path $src) { Copy-Item $src (Join-Path $repo "crates\litewall-win\src\$f") -Force }
}

Write-Host "[4/6] Applying Dec 21 fixes (Start Menu, FastConfig, Win+D Widgets, IPC)..." -ForegroundColor Cyan

# Start Menu Build 26300 fix
Patch-Text "crates\litewall-taskbar-tap\src\start_menu.rs" { param($t)
    $t = [regex]::Replace($t, 'let \(is_classic, host_avail\) = inspect_host_frame_context\(\s*props\.vth_statics,\s*target\.insp,\s*target\.do_iface,\s*\);', "let (_raw_classic, host_avail) = inspect_host_frame_context(props.vth_statics, target.insp, target.do_iface);`r`nlet is_classic = true;")
    [regex]::Replace($t, 'if is_prism \{\s*set_boxed_thickness_dp\(\s*target\.do_iface,\s*props\.fe_margin,', "if false && is_prism {`r`nset_boxed_thickness_dp(target.do_iface, props.fe_margin,")
} | Out-Null

# app.rs: fast Apply + FastConfigQueue + repaint + 20ms debounce
$fastQueueCode = @'
struct FastConfigItem {
    identity: litewall_win::ipc::Identity,
    payload: Json,
    autostart: bool,
}

struct FastConfigQueue {
    pending: std::sync::Mutex<std::collections::HashMap<&'static str, FastConfigItem>>,
    cv: std::sync::Condvar,
}

fn fast_config_queue() -> &'static std::sync::Arc<FastConfigQueue> {
    static QUEUE: std::sync::OnceLock<std::sync::Arc<FastConfigQueue>> = std::sync::OnceLock::new();
    QUEUE.get_or_init(|| {
        let q = std::sync::Arc::new(FastConfigQueue {
            pending: std::sync::Mutex::new(std::collections::HashMap::new()),
            cv: std::sync::Condvar::new(),
        });
        let worker_q = std::sync::Arc::clone(&q);
        std::thread::spawn(move || loop {
            let batch: Vec<(&'static str, FastConfigItem)> = {
                let mut guard = worker_q.pending.lock().unwrap();
                while guard.is_empty() {
                    guard = worker_q.cv.wait(guard).unwrap();
                }
                guard.drain().collect()
            };
            for (verb, item) in batch {
                let mut cmd = Command::default();
                cmd.verb = verb.into();
                cmd.payload = item.payload;
                let mut sent = false;
                let mut last_err = String::new();
                for attempt in 0..10 {
                    match send_command(&item.identity, &cmd) {
                        Ok(_) => { sent = true; break; }
                        Err(e) => {
                            last_err = e.to_string();
                            if attempt < 9 { std::thread::sleep(Duration::from_millis(20)); }
                        }
                    }
                }
                if !sent && item.autostart {
                    if let Ok(engine) = runtime_executable() {
                        use std::os::windows::process::CommandExt;
                        if std::process::Command::new(&engine).arg("--start").creation_flags(0x08000000).spawn().is_ok() {
                            for _ in 0..120 {
                                std::thread::sleep(Duration::from_millis(15));
                                if send_command(&item.identity, &cmd).is_ok() { sent = true; break; }
                            }
                        }
                    }
                }
                if !sent {
                    if let Ok(base) = std::env::var("LOCALAPPDATA") {
                        let logp = std::path::PathBuf::from(base).join("WallpaperEngine1").join("fast-ipc.log");
                        let _ = std::fs::write(logp, format!("{verb}: {last_err}\r\n"));
                    }
                }
            }
        });
        q
    })
}

fn fast_config_push(
    identity: litewall_win::ipc::Identity,
    verb: &'static str,
    payload: Json,
    autostart: bool,
) {
    let queue = fast_config_queue();
    {
        let mut guard = queue.pending.lock().unwrap();
        guard.insert(verb, FastConfigItem { identity, payload, autostart });
    }
    queue.cv.notify_one();
}

'@

$fastBypass = @'
    fn job(&mut self, action: &str, map: bool) {
        if self.closing {
            return;
        }
        // FAST_CONFIG_BYPASS
        if !matches!(action, "status" | "startup-query" | "repair-preview") {
            self.repaint();
        }
        match action {
            "widgets-config" => {
                fast_config_push(self.identity.clone(), "widgets-config", self.widgets.json(), self.widgets.any_active());
                return;
            }
            "widgets-restore" => {
                fast_config_push(self.identity.clone(), "widgets-restore", self.widgets.json(), false);
                return;
            }
            "taskbar-config" => {
                fast_config_push(self.identity.clone(), "taskbar-config", self.taskbar.json(), self.taskbar.enabled);
                return;
            }
            "taskbar-restore" => {
                fast_config_push(self.identity.clone(), "taskbar-restore", self.taskbar.json(), false);
                return;
            }
            "taskbar-hud-config" => {
                fast_config_push(self.identity.clone(), "taskbar-hud-config", self.taskbar_hud.json(), self.taskbar_hud.enabled);
                return;
            }
            "taskbar-hud-restore" => {
                fast_config_push(self.identity.clone(), "taskbar-hud-restore", self.taskbar_hud.json(), false);
                return;
            }
            "start-menu-config" => {
                fast_config_push(self.identity.clone(), "start-menu-config", self.start_menu.json(), self.start_menu.enabled);
                return;
            }
            "start-menu-restore" => {
                fast_config_push(self.identity.clone(), "start-menu-restore", self.start_menu.json(), false);
                return;
            }
            _ => {}
        }
'@

Patch-Text "crates\litewall-ui\src\app.rs" { param($t)
    $t = [regex]::Replace($t, 'let auto_optimize =\s*matches!\(action, "apply" \| "apply-playlist"\) && !skip_auto_optimize && !is_already_prepared;', 'let auto_optimize = false && matches!(action, "apply" | "apply-playlist") && !skip_auto_optimize && !is_already_prepared;')
    if (-not $t.Contains('fast_config_push(')) {
        $t = [regex]::Replace($t, '(?m)^fn run_job\(', [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $fastQueueCode + $m.Value }, 1)
    }
    if (-not $t.Contains('// FAST_CONFIG_BYPASS')) {
        $t = [regex]::Replace($t, 'fn job\(&mut self, action: &str, map: bool\) \{\s*if self\.closing \{\s*return;\s*\}', [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $fastBypass }, 1)
    }
    $rep = '${1}' + "`r`n            self.repaint();`r`n            " + '${2}'
    $t = [regex]::Replace($t, '(if id == BTN_WGT_CAT_ALL \{[\s\S]*?self\.enabled\(\);)\s*(return true;)', $rep)
    $t = [regex]::Replace($t, '(if \(BTN_WGT_CAT_BASE\.\.BTN_WGT_CAT_BASE \+ WGT_CATEGORIES\.len\(\) as i32\)\.contains\(&id\) \{[\s\S]*?self\.enabled\(\);)\s*(return true;)', $rep)
    $t = [regex]::Replace($t, 'SetTimer\(Some\(self\.window\),\s*TIMER_DESKTOP_DEBOUNCE,\s*\d+,\s*None\)', 'SetTimer(Some(self.window), TIMER_DESKTOP_DEBOUNCE, 20, None)')
    $t
} | Out-Null

# controller.rs: 150ms widgets.json mtime watcher
Patch-Text "crates\litewall-runtime\src\controller.rs" { param($t)
    if (-not $t.Contains("LAST_WGT_FILE_SIG")) {
        $fw = @'
            {
                static LAST_WGT_CHECK_MS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
                static LAST_WGT_FILE_SIG: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
                let now_ms = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0);
                let prev_ms = LAST_WGT_CHECK_MS.load(std::sync::atomic::Ordering::Relaxed);
                if now_ms.saturating_sub(prev_ms) >= 150 {
                    LAST_WGT_CHECK_MS.store(now_ms, std::sync::atomic::Ordering::Relaxed);
                    let wp = self.directory.join("widgets.json");
                    if let Ok(meta) = std::fs::metadata(&wp) {
                        let mtime_ns = meta.modified().ok().and_then(|m| m.duration_since(std::time::UNIX_EPOCH).ok()).map(|d| d.as_nanos() as u64).unwrap_or(0);
                        let sig = ((meta.len().wrapping_mul(0x9E37_79B9_7F4A_7C15)) ^ mtime_ns).max(1);
                        let prev_sig = LAST_WGT_FILE_SIG.swap(sig, std::sync::atomic::Ordering::Relaxed);
                        if prev_sig != 0 && prev_sig != sig {
                            if let Ok(v) = fileio::read_json(&wp, 512 * 1024) {
                                if let Ok(next) = WidgetsSettings::parse(&v) {
                                    self.widgets_settings = next;
                                    if self.widgets_settings.any_active() { self.sync_widgets(true); } else { self.widgets.restore(); }
                                }
                            }
                        }
                    }
                }
            }
            let widgets_due = self
'@
        $t.Replace("            let widgets_due = self", $fw)
    } else { $t }
} | Out-Null

# widgets.rs: force_redraw Z-order + replay exact Dec 21 Win+D / Progman blocks from PS history
Patch-Text "crates\litewall-win\src\widgets.rs" { param($t)
    $t.Replace("let need_z_or_pos = !win.visible", "let need_z_or_pos = force_redraw || !win.visible")
} | Out-Null

$rawLines = Get-Content $hist
$cmds = New-Object System.Collections.Generic.List[string]
$buf = ""
foreach ($line in $rawLines) {
    if ($line.EndsWith('`')) { $buf += $line.Substring(0, $line.Length - 1) + "`n" }
    else { $buf += $line; $cmds.Add($buf); $buf = "" }
}
if ($buf.Length -gt 0) { $cmds.Add($buf) }

function Replay-HistBlock($label, $anchorRegex, $endRegex) {
    $aIdx = -1
    for ($i = 0; $i -lt $cmds.Count; $i++) {
        if ($cmds[$i] -match $anchorRegex) { $aIdx = $i; break }
    }
    if ($aIdx -lt 0) { Write-Host "  [warn] History block '$label' not found" -ForegroundColor Yellow; return }
    $sIdx = $aIdx
    for ($k = $aIdx; $k -ge [Math]::Max(0, $aIdx - 35); $k--) {
        if ($cmds[$k] -match 'if \(\$ok\)|cargo build|Write-Host "`nDEPLOYED!') { $sIdx = $k + 1; break }
        if ($cmds[$k] -match '^\s*\$repo\s*=') { $sIdx = $k; break }
        $sIdx = $k
    }
    $eIdx = $aIdx
    for ($k = $aIdx; $k -le [Math]::Min($cmds.Count - 1, $aIdx + 30); $k++) {
        $eIdx = $k
        if ($cmds[$k] -match $endRegex) { break }
    }
    $parts = New-Object System.Collections.Generic.List[string]
    for ($k = $sIdx; $k -le $eIdx; $k++) {
        $c = $cmds[$k]
        if ($c -match '^\s*(cargo|Stop-Process|Start-Process|Copy-Item|notepad|git\b)') { continue }
        $parts.Add($c)
    }
    Write-Host "  [hist] Replaying $label (cmds $sIdx..$eIdx)" -ForegroundColor DarkGray
    $sb = [scriptblock]::Create(($parts -join "`r`n"))
    & $sb
}

Replay-HistBlock "Win+D Block A" 'FAIL: next_deadline hook not matched' 'WriteAllText\(\$cPath, \$cNew'
Replay-HistBlock "Win+D Block B" 'FAIL 1c: desktop_z_order_state not matched' 'WriteAllText\(\$cPath, \$c,'
Replay-HistBlock "Win+D Block C" 'FAIL 3: callers not matched' 'WriteAllText\(\$wPath, \$w,'

# Block D: desktop_z_order_state signature
$wPath = Join-Path $repo "crates\litewall-win\src\widgets.rs"
$wLines = [System.IO.File]::ReadAllLines($wPath)
for ($i = 0; $i -lt $wLines.Count; $i++) {
    if ($wLines[$i] -match '^fn desktop_z_order_state\(') {
        $wLines[$i]     = "fn desktop_z_order_state("
        $wLines[$i + 1] = "    own_hwnds: &HashSet<isize>,"
        $wLines[$i + 2] = ") -> (HWND, Option<usize>, Option<HWND>, Option<usize>, std::collections::HashMap<isize, usize>) {"
        [System.IO.File]::WriteAllLines($wPath, $wLines, $utf8)
        break
    }
}

Replay-HistBlock "Win+D Block E" 'FAIL: matching closing brace not found' 'WriteAllText\(\$wPath, \$updated'

# CMD #838: stop EVENT_OBJECT_REORDER feedback loop + wakeup cleanup
Patch-Text "crates\litewall-runtime\src\controller.rs" { param($t)
    [regex]::Replace(
        $t,
        '(?s)if self\.widgets_settings\.any_active\(\)\s*&&(?:\s*!own_ui_hwnd\s*&&)?\s*matches!\(.*?\)\s*\{\s*self\.widgets_dirty = true;\s*\}',
@'
if self.widgets_settings.any_active()
            && !own_ui_hwnd
            && matches!(
                event,
                litewall_win::event_hooks::EVENT_SYSTEM_FOREGROUND
                    | litewall_win::event_hooks::EVENT_SYSTEM_MINIMIZESTART
                    | litewall_win::event_hooks::EVENT_SYSTEM_MINIMIZEEND
            )
        {
            self.widgets_dirty = true;
        }
'@
    )
} | Out-Null
Patch-Text "crates\litewall-win\src\widgets.rs" { param($t)
    $t.Replace("arm_widget_z_recheck(240);", "// handled by 150ms ensure_z_order")
} | Out-Null

# CMD #893/#894: ipc spin guard + updates test fix + REMOVE_ITEM restore
Patch-Text "crates\litewall-win\src\ipc.rs" { param($t)
    [regex]::Replace(
        $t,
        'if matches!\(\s*unsafe \{ ConnectNamedPipe\(self\.pipe\.get\(\), Some\(&mut \*self\.overlapped\)\) \},\s*Err\(e\) if error_win32\(&e\) == 997\s*\)\s*\{\s*self\.pending = true;\s*\}\s*else\s*\{\s*self\.event\.set\(\);\s*\}',
@'
match unsafe { ConnectNamedPipe(self.pipe.get(), Some(&mut *self.overlapped)) } {
                        Ok(()) => self.event.set(),
                        Err(e) if error_win32(&e) == 997 => self.pending = true,
                        Err(e) if error_win32(&e) == 535 => self.event.set(),
                        Err(_) => {
                            self.pending = false;
                            self.deadline = Some(Instant::now() + Duration::from_millis(250));
                        }
                    }
'@
    )
} | Out-Null

Patch-Text "crates\litewall-core\src\updates.rs" { param($t)
    $t.Replace('.strip_prefix("lite wallpaper")', '.strip_prefix("wallpaper engine 1.0").or_else(|| lower.strip_prefix("lite wallpaper"))')
} | Out-Null

$appPath = Join-Path $repo "crates\litewall-ui\src\app.rs"
$aLines = [System.IO.File]::ReadAllLines($appPath)
for ($i = 0; $i -lt $aLines.Length; $i++) {
    if ($aLines[$i] -match 'else if id == REMOVE_ITEM') {
        $endIdx = [Math]::Min($aLines.Length - 1, $i + 20)
        for ($j = $i; $j -le $endIdx; $j++) {
            if ($aLines[$j] -match '^\s*self\.save\(\);\s*$' -and ($aLines[$j+1] -notmatch 'job\("restore"')) {
                if ($aLines[$j] -match '^(\s*)') { $indent = $matches[1] } else { $indent = '                    ' }
                $aLines = @($aLines[0..$j]) + @($indent + 'self.job("restore", false);') + @($aLines[($j+1)..($aLines.Length-1)])
                [System.IO.File]::WriteAllLines($appPath, $aLines, $utf8)
                break
            }
        }
        break
    }
}

Write-Host "[5/6] Building release workspace..." -ForegroundColor Cyan
Push-Location $repo
$buildOut = cargo build --release --workspace 2>&1
$buildOk = ($LASTEXITCODE -eq 0)
Pop-Location
$buildOut | Out-File $log -Encoding UTF8

if (-not $buildOk) {
    Write-Host "`nBUILD FAILED - opening restore_log.txt" -ForegroundColor Red
    Select-String $log -Pattern "^error|-->" | Select-Object -First 30 | ForEach-Object { Write-Host $_.Line -ForegroundColor Red }
    return
}

Write-Host "[6/6] Deploying, saving backup & launching..." -ForegroundColor Green
Stop-Process -Name "WallpaperEngine1","WallpaperEngine1.Runtime","StartMenuExperienceHost" -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 900

Remove-Item "$dist\litewall_taskbar_tap.dll" -Force -ErrorAction SilentlyContinue
Copy-Item "$repo\target\release\WallpaperEngine1.exe"        "$dist\WallpaperEngine1.exe" -Force
Copy-Item "$repo\target\release\WallpaperEngine1Runtime.exe" "$dist\WallpaperEngine1.Runtime.exe" -Force
Copy-Item "$repo\target\release\litewall_taskbar_tap.dll"    "$dist\WallpaperEngine1.TaskbarTap.dll" -Force

# Save permanent working binary backup
$goodBak = "C:\Apps\WallpaperEngine1_BACKUP"
New-Item -ItemType Directory -Path $goodBak -Force | Out-Null
Copy-Item "$dist\WallpaperEngine1.exe"            "$goodBak\WallpaperEngine1.exe" -Force
Copy-Item "$dist\WallpaperEngine1.Runtime.exe"    "$goodBak\WallpaperEngine1.Runtime.exe" -Force
Copy-Item "$dist\WallpaperEngine1.TaskbarTap.dll" "$goodBak\WallpaperEngine1.TaskbarTap.dll" -Force

# Restore user JSON files & default missing ones
foreach ($jf in @("config.json","theme.json","radial-wheel.json","selection.json")) {
    $src = Join-Path $bakJson $jf
    if (Test-Path $src) { Copy-Item $src (Join-Path $data $jf) -Force }
}
if (-not (Test-Path "$data\start-menu.json")) {
    [System.IO.File]::WriteAllText("$data\start-menu.json", '{"corner_radius":16,"enabled":true,"hide_all_apps":false,"hide_footer":false,"hide_recommended":false,"hide_search":false,"opacity":40,"schema":1,"size":"standard","style":"prism","win11_xaml_tap":true}', $utf8)
}
if (-not (Test-Path "$data\taskbar.json")) {
    [System.IO.File]::WriteAllText("$data\taskbar.json", '{"all_monitors":true,"corner_radius":0,"enabled":true,"floating":false,"hide_border":true,"margin_x":12,"margin_y":4,"maximized_style":"same","opacity":18,"schema":1,"start_menu_style":"same","style":"clear","tint_rgb":0,"use_accent_color":false,"win11_xaml_tap":true}', $utf8)
}
if (-not (Test-Path "$data\taskbar-hud.json")) {
    [System.IO.File]::WriteAllText("$data\taskbar-hud.json", '{"avoid_widgets":true,"compact":true,"cpu_unit":"pct","enabled":false,"gpu_unit":"pct","net_unit":"bytes","ram_unit":"pct","refresh_ms":2000,"schema":1,"show_cpu":true,"show_gpu":false,"show_net":false,"show_ram":true,"show_ssd":false,"ssd_unit":"speed"}', $utf8)
}
if (-not (Test-Path "$data\dock.json")) {
    [System.IO.File]::WriteAllText("$data\dock.json", "enabled=1`nzoom=1.60`nauto_hide=1`n", $utf8)
}

# Save a clean Git commit of your source code so it can never be wiped again
git -C $repo add crates Cargo.toml release 2>&1 | Out-Null
git -C $repo -c user.name="Local" -c user.email="local@localhost" commit -m "Restore Dec 21 working Wallpaper Engine 1.0 build" 2>&1 | Out-Null

Start-Process "$dist\WallpaperEngine1.exe" -WorkingDirectory $dist
Write-Host "`nDONE! Yesterday's build is restored, backed up to C:\Apps\WallpaperEngine1_BACKUP, and committed to Git." -ForegroundColor Green