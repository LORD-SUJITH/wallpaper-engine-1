//! System-wide desktop wallpaper hotkeys registered via Win32 RegisterHotKey,
//! plus a dedicated zero-blocking hook thread for Win+S and default 3-finger Search tap.

use crate::strings::to_wide;
use litewall_core::radial::{key_name_to_vk, parse_trigger_binding, TriggerBinding, TriggerKind};
use litewall_core::settings::{parse_hotkey_binding, HotkeyBinding};
use litewall_core::Json;
use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, AtomicIsize, AtomicU64, Ordering};
use std::time::Duration;
use windows::core::{PCWSTR, PWSTR};
use windows::Win32::Foundation::{CloseHandle, HWND, LPARAM, LRESULT, WPARAM};
use windows::Win32::Graphics::Dwm::{DwmGetWindowAttribute, DWMWA_CLOAKED};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Threading::{
    AttachThreadInput, GetCurrentProcessId, GetCurrentThreadId, OpenProcess, QueryFullProcessImageNameW, PROCESS_NAME_WIN32,
    PROCESS_QUERY_LIMITED_INFORMATION,
};
use windows::Win32::UI::Accessibility::{SetWinEventHook, UnhookWinEvent, HWINEVENTHOOK};
use windows::Win32::UI::Input::KeyboardAndMouse::{
    GetAsyncKeyState, keybd_event, RegisterHotKey, UnregisterHotKey, HOT_KEY_MODIFIERS,
    KEYBD_EVENT_FLAGS, KEYEVENTF_KEYUP, MOD_ALT, MOD_CONTROL, MOD_NOREPEAT, MOD_SHIFT, MOD_WIN,
    VK_CONTROL, VK_LWIN, VK_MENU, VK_RWIN, VK_SHIFT,
};
use windows::Win32::UI::WindowsAndMessaging::{
    AllowSetForegroundWindow, CallNextHookEx, DispatchMessageW, FindWindowW, GetForegroundWindow, GetMessageW, GetShellWindow, SetForegroundWindow,
    GetWindowThreadProcessId, IsWindowVisible, PeekMessageW, PostMessageW, PostThreadMessageW,
    SetWindowsHookExW, ShowWindowAsync, TranslateMessage, UnhookWindowsHookEx, KBDLLHOOKSTRUCT,
    MSG, PM_NOREMOVE, SW_HIDE, WH_KEYBOARD_LL, WM_KEYDOWN, WM_KEYUP, WM_QUIT, WM_SYSKEYDOWN,
    WM_SYSKEYUP,
};

pub const WM_HOTKEY_MSG: u32 = 0x0312;
const EVENT_SYSTEM_FOREGROUND: u32 = 0x0003;
const EVENT_OBJECT_UNCLOAKED: u32 = 0x8018;
const WINEVENT_SKIPOWNPROCESS: u32 = 0x0002;

static SEARCH_HOOK_HWND: AtomicIsize = AtomicIsize::new(0);
static SEARCH_HOOK_ACTIVE: AtomicBool = AtomicBool::new(false);
static WIN_HELD: AtomicBool = AtomicBool::new(false);
static WIN_MASKED: AtomicBool = AtomicBool::new(false);
static S_SWALLOWED: AtomicBool = AtomicBool::new(false);
static LAST_SEARCH_MS: AtomicU64 = AtomicU64::new(0);
static LAST_WIN_TAP_MS: AtomicU64 = AtomicU64::new(0);
static LAST_START_MENU_MS: AtomicU64 = AtomicU64::new(0);

fn now_epoch_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

unsafe fn exe_name_for_hwnd(hwnd: HWND) -> Option<String> {
    if hwnd.0.is_null() {
        return None;
    }
    let mut pid: u32 = 0;
    let _ = GetWindowThreadProcessId(hwnd, Some(&mut pid));
    if pid == 0 {
        return None;
    }
    let proc_h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid).ok()?;
    let mut buf = [0u16; 260];
    let mut len = buf.len() as u32;
    let ok = QueryFullProcessImageNameW(
        proc_h,
        PROCESS_NAME_WIN32,
        PWSTR(buf.as_mut_ptr()),
        &mut len,
    )
    .is_ok();
    let _ = CloseHandle(proc_h);
    if !ok || len == 0 {
        return None;
    }
    let path = String::from_utf16_lossy(&buf[..len as usize]);
    std::path::Path::new(&path)
        .file_name()
        .and_then(|s| s.to_str())
        .map(|s| s.to_ascii_lowercase())
}

unsafe fn is_cloaked(hwnd: HWND) -> bool {
    let mut cloaked: u32 = 0;
    DwmGetWindowAttribute(
        hwnd,
        DWMWA_CLOAKED,
        (&mut cloaked as *mut u32).cast(),
        std::mem::size_of::<u32>() as u32,
    )
    .is_ok()
        && cloaked != 0
}

unsafe fn is_search_hub_visible() -> bool {
    let cls = to_wide("WallpaperEngine1SearchHub");
    if let Ok(h) = FindWindowW(PCWSTR(cls.as_ptr()), PCWSTR::null()) {
        return !h.0.is_null() && IsWindowVisible(h).as_bool();
    }
    false
}

unsafe fn trigger_search_hub_debounced(min_gap_ms: u64) {
    let now = now_epoch_ms();
    let prev = LAST_SEARCH_MS.load(Ordering::Acquire);
    if now.saturating_sub(prev) < min_gap_ms {
        return;
    }
    LAST_SEARCH_MS.store(now, Ordering::Release);
    let raw = SEARCH_HOOK_HWND.load(Ordering::Acquire);
    if raw != 0 {
        let _ = PostMessageW(
            Some(HWND(raw as *mut c_void)),
            WM_HOTKEY_MSG,
            WPARAM(HotkeyAction::SearchHub as usize),
            LPARAM(0),
        );
    }
}

unsafe extern "system" fn low_level_search_kb_proc(
    code: i32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    if code < 0 || !SEARCH_HOOK_ACTIVE.load(Ordering::Acquire) || lparam.0 == 0 {
        return CallNextHookEx(None, code, wparam, lparam);
    }
    let kb = &*(lparam.0 as *const KBDLLHOOKSTRUCT);
    let msg = wparam.0 as u32;
    let is_down = msg == WM_KEYDOWN || msg == WM_SYSKEYDOWN;
    let is_up = msg == WM_KEYUP || msg == WM_SYSKEYUP;

    if kb.vkCode == u32::from(VK_LWIN.0) || kb.vkCode == u32::from(VK_RWIN.0) {
        if is_down {
            WIN_HELD.store(true, Ordering::Release);
        } else if is_up {
            let was_masked = WIN_MASKED.swap(false, Ordering::AcqRel);
            WIN_HELD.store(false, Ordering::Release);
            S_SWALLOWED.store(false, Ordering::Release);
            if !was_masked {
                // Bare Win key tapped (Start Menu) — block SearchHost echoes for a short window
                LAST_WIN_TAP_MS.store(now_epoch_ms(), Ordering::Release);
            }
        }
        return CallNextHookEx(None, code, wparam, lparam);
    }

    if kb.vkCode == 0x53 {
        if is_down {
            let win_down = WIN_HELD.load(Ordering::Acquire)
                || GetAsyncKeyState(i32::from(VK_LWIN.0)) < 0
                || GetAsyncKeyState(i32::from(VK_RWIN.0)) < 0;
            let other_mods = GetAsyncKeyState(i32::from(VK_CONTROL.0)) < 0
                || GetAsyncKeyState(i32::from(VK_MENU.0)) < 0
                || GetAsyncKeyState(i32::from(VK_SHIFT.0)) < 0;
            if win_down && !other_mods {
                if !WIN_MASKED.swap(true, Ordering::AcqRel) {
                    LAST_WIN_TAP_MS.store(0, Ordering::Release);
                    keybd_event(0xE8, 0, KEYBD_EVENT_FLAGS(0), 0);
                    keybd_event(0xE8, 0, KEYEVENTF_KEYUP, 0);
                }
                if !S_SWALLOWED.swap(true, Ordering::AcqRel) {
                    trigger_search_hub_debounced(220);
                }
                return LRESULT(1);
            }
        } else if is_up && S_SWALLOWED.swap(false, Ordering::AcqRel) {
            return LRESULT(1);
        }
    }

    CallNextHookEx(None, code, wparam, lparam)
}

unsafe extern "system" fn search_host_event_proc(
    _hook: HWINEVENTHOOK,
    event: u32,
    hwnd: HWND,
    id_object: i32,
    id_child: i32,
    _thread: u32,
    _time: u32,
) {
    if id_object != 0
        || id_child != 0
        || hwnd.0.is_null()
        || !SEARCH_HOOK_ACTIVE.load(Ordering::Acquire)
    {
        return;
    }
    let Some(exe) = exe_name_for_hwnd(hwnd) else {
        return;
    };
    let now = now_epoch_ms();
    if exe == "startmenuexperiencehost.exe" {
        if !is_cloaked(hwnd) {
            LAST_START_MENU_MS.store(now, Ordering::Release);
        }
        return;
    }
    if exe != "searchhost.exe" && exe != "searchapp.exe" {
        return;
    }
    if event == EVENT_OBJECT_UNCLOAKED && is_cloaked(hwnd) {
        return;
    }
    let fg = GetForegroundWindow();
    if let Some(fg_exe) = exe_name_for_hwnd(fg) {
        if fg_exe == "startmenuexperiencehost.exe" {
            LAST_START_MENU_MS.store(now, Ordering::Release);
            return;
        }
    }
    if now.saturating_sub(LAST_START_MENU_MS.load(Ordering::Acquire)) < 700
        || now.saturating_sub(LAST_WIN_TAP_MS.load(Ordering::Acquire)) < 700
    {
        return;
    }
    // Steal foreground from SearchHost via AttachThreadInput so Windows 11 auto-dismisses it
    let host_tid = GetWindowThreadProcessId(hwnd, None);
    let our_tid = GetCurrentThreadId();
    if host_tid != 0 && host_tid != our_tid {
        let _ = AttachThreadInput(our_tid, host_tid, true);
        let shell = GetShellWindow();
        if !shell.0.is_null() {
            let _ = SetForegroundWindow(shell);
        }
        let _ = AllowSetForegroundWindow(GetCurrentProcessId());
        let _ = AttachThreadInput(our_tid, host_tid, false);
    }
    let _ = ShowWindowAsync(hwnd, SW_HIDE);
    if !is_search_hub_visible() {
        trigger_search_hub_debounced(200);
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(i32)]
pub enum HotkeyAction {
    PauseResume = 1,
    MuteToggle = 2,
    NextWallpaper = 3,
    PrevWallpaper = 4,
    RadialMenu = 5,
    SearchHub = 6,
}

impl HotkeyAction {
    pub fn from_id(id: usize) -> Option<Self> {
        match id {
            1 => Some(Self::PauseResume),
            2 => Some(Self::MuteToggle),
            3 => Some(Self::NextWallpaper),
            4 => Some(Self::PrevWallpaper),
            5 => Some(Self::RadialMenu),
            6 | 7 => Some(Self::SearchHub),
            _ => None,
        }
    }

    pub fn from_name(name: &str) -> Option<Self> {
        match name.trim().to_ascii_lowercase().as_str() {
            "pause" | "pause-resume" | "toggle-pause" => Some(Self::PauseResume),
            "mute" | "mute-toggle" | "toggle-mute" => Some(Self::MuteToggle),
            "next" => Some(Self::NextWallpaper),
            "previous" | "prev" => Some(Self::PrevWallpaper),
            "radial" | "wheel" | "radial-menu" | "launcher" => Some(Self::RadialMenu),
            "search" | "search-hub" | "spotlight" => Some(Self::SearchHub),
            _ => None,
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            Self::PauseResume => "Ctrl+Alt+P",
            Self::MuteToggle => "Ctrl+Alt+M",
            Self::NextWallpaper => "Ctrl+Alt+Right",
            Self::PrevWallpaper => "Ctrl+Alt+Left",
            Self::RadialMenu => "Ctrl+Alt+Space",
            Self::SearchHub => "Win+S",
        }
    }
}

pub fn vk_from_key_name(key: &str) -> Option<u32> {
    key_name_to_vk(key)
}

pub fn mods_from_trigger(b: &TriggerBinding) -> HOT_KEY_MODIFIERS {
    let mut flags = MOD_NOREPEAT.0;
    if b.ctrl { flags |= MOD_CONTROL.0; }
    if b.alt { flags |= MOD_ALT.0; }
    if b.shift { flags |= MOD_SHIFT.0; }
    if b.win { flags |= MOD_WIN.0; }
    HOT_KEY_MODIFIERS(flags)
}

pub fn mods_from_binding(b: &HotkeyBinding) -> HOT_KEY_MODIFIERS {
    let mut flags = MOD_NOREPEAT.0;
    if b.ctrl { flags |= MOD_CONTROL.0; }
    if b.alt { flags |= MOD_ALT.0; }
    if b.shift { flags |= MOD_SHIFT.0; }
    if b.win { flags |= MOD_WIN.0; }
    HOT_KEY_MODIFIERS(flags)
}

pub struct GlobalHotkeys {
    hwnd: HWND,
    registered: [bool; 5],
    search_registered: bool,
    applied_specs: [String; 5],
    search_kb_tid: u32,
    search_kb_thread: Option<std::thread::JoinHandle<()>>,
}

impl Default for GlobalHotkeys {
    fn default() -> Self {
        Self::new()
    }
}

impl GlobalHotkeys {
    pub fn new() -> Self {
        Self {
            hwnd: HWND::default(),
            registered: [false; 5],
            search_registered: false,
            applied_specs: [
                HotkeyAction::PauseResume.label().into(),
                HotkeyAction::MuteToggle.label().into(),
                HotkeyAction::NextWallpaper.label().into(),
                HotkeyAction::PrevWallpaper.label().into(),
                HotkeyAction::RadialMenu.label().into(),
            ],
            search_kb_tid: 0,
            search_kb_thread: None,
        }
    }

    pub fn register(&mut self, hwnd: HWND) {
        self.register_bindings(hwnd, ["", "", "", ""]);
    }

    pub fn register_bindings(&mut self, hwnd: HWND, specs: [&str; 4]) {
        self.register_bindings_with_radial(hwnd, true, specs, None);
    }

    pub fn register_bindings_with_radial(
        &mut self,
        hwnd: HWND,
        wallpaper_enabled: bool,
        specs: [&str; 4],
        radial_spec: Option<&str>,
    ) {
        if hwnd.0.is_null() {
            return;
        }
        let defaults = [
            HotkeyAction::PauseResume,
            HotkeyAction::MuteToggle,
            HotkeyAction::NextWallpaper,
            HotkeyAction::PrevWallpaper,
        ];
        let mut effective: [String; 5] = [
            String::new(),
            String::new(),
            String::new(),
            String::new(),
            String::new(),
        ];
        let mut wants: [bool; 5] = [wallpaper_enabled; 5];
        for i in 0..4 {
            let trimmed = specs[i].trim();
            effective[i] = if trimmed.is_empty() {
                defaults[i].label().to_string()
            } else if let Some(parsed) = parse_hotkey_binding(trimmed) {
                parsed.canonical()
            } else {
                defaults[i].label().to_string()
            };
        }
        match radial_spec {
            Some(spec) if !spec.trim().is_empty() => {
                if let Some(parsed) = parse_trigger_binding(spec) {
                    effective[4] = parsed.canonical();
                    wants[4] = matches!(parsed.kind, TriggerKind::Key(_));
                } else {
                    wants[4] = false;
                    effective[4].clear();
                }
            }
            Some(_) => {
                wants[4] = false;
                effective[4] = String::new();
            }
            None => {
                wants[4] = false;
                effective[4] = HotkeyAction::RadialMenu.label().to_string();
            }
        }
        if self.hwnd == hwnd
            && self.applied_specs == effective
            && self.registered == wants
            && self.search_registered
        {
            return;
        }
        self.unregister();
        self.hwnd = hwnd;
        let actions = [
            HotkeyAction::PauseResume,
            HotkeyAction::MuteToggle,
            HotkeyAction::NextWallpaper,
            HotkeyAction::PrevWallpaper,
            HotkeyAction::RadialMenu,
        ];
        for (idx, action) in actions.into_iter().enumerate() {
            if !wants[idx] {
                self.registered[idx] = false;
                continue;
            }
            if action == HotkeyAction::RadialMenu {
                self.registered[idx] = match parse_trigger_binding(&effective[idx]) {
                    Some(ref trig) => match trig.kind {
                        TriggerKind::Key(vk) => {
                            let mods = mods_from_trigger(trig);
                            unsafe { RegisterHotKey(Some(hwnd), action as i32, mods, vk) }.is_ok()
                        }
                        TriggerKind::Mouse(_) => false,
                    },
                    None => false,
                };
                continue;
            }
            let parsed = parse_hotkey_binding(&effective[idx])
                .or_else(|| parse_hotkey_binding(action.label()));
            self.registered[idx] = match parsed {
                Some(ref binding) => match vk_from_key_name(&binding.key) {
                    Some(vk) => {
                        let mods = mods_from_binding(binding);
                        unsafe { RegisterHotKey(Some(hwnd), action as i32, mods, vk) }.is_ok()
                    }
                    None => false,
                },
                None => false,
            };
        }
        self.start_search_kb_hook(hwnd);
        self.search_registered = self.search_kb_tid != 0;
        self.applied_specs = effective;
    }

    fn start_search_kb_hook(&mut self, hwnd: HWND) {
        SEARCH_HOOK_HWND.store(hwnd.0 as isize, Ordering::Release);
        SEARCH_HOOK_ACTIVE.store(true, Ordering::Release);
        if self.search_kb_tid != 0
            && self
                .search_kb_thread
                .as_ref()
                .is_some_and(|h| !h.is_finished())
        {
            return;
        }
        self.stop_search_kb_hook();
        SEARCH_HOOK_HWND.store(hwnd.0 as isize, Ordering::Release);
        SEARCH_HOOK_ACTIVE.store(true, Ordering::Release);

        let (tx, rx) = std::sync::mpsc::sync_channel::<Option<u32>>(1);
        let Ok(handle) = std::thread::Builder::new()
            .name("litewall-search-hook".into())
            .spawn(move || unsafe {
                let mut msg = MSG::default();
                let _ = PeekMessageW(&mut msg, None, 0, 0, PM_NOREMOVE);
                let module = GetModuleHandleW(None).ok();
                let Ok(hhook) = SetWindowsHookExW(
                    WH_KEYBOARD_LL,
                    Some(low_level_search_kb_proc),
                    module.map(Into::into),
                    0,
                ) else {
                    let _ = tx.send(None);
                    return;
                };
                let fg_hook = SetWinEventHook(
                    EVENT_SYSTEM_FOREGROUND,
                    EVENT_SYSTEM_FOREGROUND,
                    None,
                    Some(search_host_event_proc),
                    0,
                    0,
                    WINEVENT_SKIPOWNPROCESS,
                );
                let uncloak_hook = SetWinEventHook(
                    EVENT_OBJECT_UNCLOAKED,
                    EVENT_OBJECT_UNCLOAKED,
                    None,
                    Some(search_host_event_proc),
                    0,
                    0,
                    WINEVENT_SKIPOWNPROCESS,
                );
                let tid = GetCurrentThreadId();
                if tx.send(Some(tid)).is_err() {
                    if !uncloak_hook.0.is_null() { let _ = UnhookWinEvent(uncloak_hook); }
                    if !fg_hook.0.is_null() { let _ = UnhookWinEvent(fg_hook); }
                    let _ = UnhookWindowsHookEx(hhook);
                    return;
                }
                while GetMessageW(&mut msg, None, 0, 0).0 > 0 {
                    let _ = TranslateMessage(&msg);
                    DispatchMessageW(&msg);
                }
                if !uncloak_hook.0.is_null() { let _ = UnhookWinEvent(uncloak_hook); }
                if !fg_hook.0.is_null() { let _ = UnhookWinEvent(fg_hook); }
                let _ = UnhookWindowsHookEx(hhook);
            })
        else {
            SEARCH_HOOK_ACTIVE.store(false, Ordering::Release);
            return;
        };

        match rx.recv_timeout(Duration::from_secs(2)) {
            Ok(Some(tid)) => {
                self.search_kb_tid = tid;
                self.search_kb_thread = Some(handle);
            }
            _ => {
                SEARCH_HOOK_ACTIVE.store(false, Ordering::Release);
                if handle.is_finished() {
                    let _ = handle.join();
                } else {
                    drop(handle);
                }
            }
        }
    }

    fn stop_search_kb_hook(&mut self) {
        SEARCH_HOOK_ACTIVE.store(false, Ordering::Release);
        SEARCH_HOOK_HWND.store(0, Ordering::Release);
        WIN_HELD.store(false, Ordering::Release);
        WIN_MASKED.store(false, Ordering::Release);
        S_SWALLOWED.store(false, Ordering::Release);
        if self.search_kb_tid != 0 {
            unsafe {
                let _ = PostThreadMessageW(self.search_kb_tid, WM_QUIT, WPARAM(0), LPARAM(0));
            }
        }
        if let Some(handle) = self.search_kb_thread.take() {
            let _ = handle.join();
        }
        self.search_kb_tid = 0;
    }

    pub fn unregister(&mut self) {
        if self.hwnd.0.is_null() {
            return;
        }
        let ids = [
            HotkeyAction::PauseResume as i32,
            HotkeyAction::MuteToggle as i32,
            HotkeyAction::NextWallpaper as i32,
            HotkeyAction::PrevWallpaper as i32,
            HotkeyAction::RadialMenu as i32,
        ];
        for (idx, id) in ids.into_iter().enumerate() {
            if self.registered[idx] {
                unsafe {
                    let _ = UnregisterHotKey(Some(self.hwnd), id);
                }
                self.registered[idx] = false;
            }
        }
        self.search_registered = false;
        self.stop_search_kb_hook();
        self.hwnd = HWND::default();
    }

    pub fn active_count(&self) -> usize {
        self.registered[..4].iter().filter(|&&r| r).count()
    }

    pub fn total_active_count(&self) -> usize {
        self.registered.iter().filter(|&&r| r).count()
    }

    pub fn json(&self) -> Json {
        let mut obj = Json::object();
        let mut bindings = Json::object();
        bindings
            .set("pause_resume", self.applied_specs[0].clone())
            .set("mute_toggle", self.applied_specs[1].clone())
            .set("next", self.applied_specs[2].clone())
            .set("previous", self.applied_specs[3].clone())
            .set("radial_menu", self.applied_specs[4].clone());
        obj.set("active", self.total_active_count() as f64)
            .set("pause_resume", self.registered[0])
            .set("mute_toggle", self.registered[1])
            .set("next", self.registered[2])
            .set("previous", self.registered[3])
            .set("radial_menu", self.registered[4])
            .set("bindings", bindings);
        obj
    }
}

impl Drop for GlobalHotkeys {
    fn drop(&mut self) {
        self.unregister();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hotkey_id_and_name_mapping_roundtrips() {
        assert_eq!(HotkeyAction::from_id(1), Some(HotkeyAction::PauseResume));
        assert_eq!(HotkeyAction::from_id(2), Some(HotkeyAction::MuteToggle));
        assert_eq!(HotkeyAction::from_id(3), Some(HotkeyAction::NextWallpaper));
        assert_eq!(HotkeyAction::from_id(4), Some(HotkeyAction::PrevWallpaper));
        assert_eq!(HotkeyAction::from_id(0), None);
        assert_eq!(HotkeyAction::from_name("Pause"), Some(HotkeyAction::PauseResume));
        assert_eq!(HotkeyAction::from_name("mute-toggle"), Some(HotkeyAction::MuteToggle));
        assert_eq!(HotkeyAction::from_name("NEXT"), Some(HotkeyAction::NextWallpaper));
        assert_eq!(HotkeyAction::from_name("prev"), Some(HotkeyAction::PrevWallpaper));
        assert_eq!(HotkeyAction::PauseResume.label(), "Ctrl+Alt+P");
    }

    #[test]
    fn vk_and_modifiers_map_cleanly() {
        assert_eq!(vk_from_key_name("p"), Some(0x50));
        assert_eq!(vk_from_key_name("0"), Some(0x30));
        assert_eq!(vk_from_key_name("F1"), Some(0x70));
        assert_eq!(vk_from_key_name("F12"), Some(0x7B));
        assert_eq!(vk_from_key_name("Left"), Some(0x25));
        assert_eq!(vk_from_key_name("Right"), Some(0x27));
        assert_eq!(vk_from_key_name("PageUp"), Some(0x21));
        assert_eq!(vk_from_key_name("PageDown"), Some(0x22));
        assert_eq!(vk_from_key_name("F13"), Some(0x7C));
        assert_eq!(vk_from_key_name("F24"), Some(0x87));
        assert_eq!(vk_from_key_name("F25"), None);
        assert_eq!(vk_from_key_name("CapsLock"), Some(0x14));

        let b = parse_hotkey_binding("win+shift+f9").unwrap();
        let mods = mods_from_binding(&b);
        assert_eq!(mods, HOT_KEY_MODIFIERS(MOD_WIN.0 | MOD_SHIFT.0 | MOD_NOREPEAT.0));
        assert_eq!(vk_from_key_name(&b.key), Some(0x78));

        let standalone = parse_trigger_binding("F9").unwrap();
        assert_eq!(mods_from_trigger(&standalone), MOD_NOREPEAT);
    }
}