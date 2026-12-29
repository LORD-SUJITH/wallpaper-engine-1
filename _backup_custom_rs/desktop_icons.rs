//! Native Windows desktop icon visibility controller via SHELLDLL_DefView.

use crate::strings::to_wide;
use windows::core::PCWSTR;
use windows::Win32::Foundation::{HWND, LPARAM, WPARAM};
use windows::Win32::UI::WindowsAndMessaging::{
    FindWindowExW, FindWindowW, IsWindowVisible, SendMessageW, WM_COMMAND,
};

const TOGGLE_DESKTOP_ICONS_CMD: usize = 0x7402;

fn find_defview() -> Option<HWND> {
    let progman_cls = to_wide("Progman");
    let defview_cls = to_wide("SHELLDLL_DefView");
    let worker_cls = to_wide("WorkerW");

    unsafe {
        if let Ok(progman) = FindWindowW(PCWSTR(progman_cls.as_ptr()), PCWSTR::null()) {
            if !progman.0.is_null() {
                if let Ok(dv) = FindWindowExW(
                    Some(progman),
                    None,
                    PCWSTR(defview_cls.as_ptr()),
                    PCWSTR::null(),
                ) {
                    if !dv.0.is_null() {
                        return Some(dv);
                    }
                }
            }
        }
        let mut worker = HWND::default();
        for _ in 0..64 {
            let after = if worker.0.is_null() { None } else { Some(worker) };
            let Ok(next) = FindWindowExW(None, after, PCWSTR(worker_cls.as_ptr()), PCWSTR::null())
            else {
                break;
            };
            if next.0.is_null() {
                break;
            }
            worker = next;
            if let Ok(dv) = FindWindowExW(
                Some(worker),
                None,
                PCWSTR(defview_cls.as_ptr()),
                PCWSTR::null(),
            ) {
                if !dv.0.is_null() {
                    return Some(dv);
                }
            }
        }
    }
    None
}

pub fn desktop_icons_visible() -> bool {
    let Some(dv) = find_defview() else {
        return true;
    };
    let lv_cls = to_wide("SysListView32");
    unsafe {
        if let Ok(lv) = FindWindowExW(Some(dv), None, PCWSTR(lv_cls.as_ptr()), PCWSTR::null()) {
            if !lv.0.is_null() {
                return IsWindowVisible(lv).as_bool();
            }
        }
    }
    true
}

pub fn toggle_desktop_icons() -> bool {
    if let Some(dv) = find_defview() {
        unsafe {
            let _ = SendMessageW(dv, WM_COMMAND, Some(WPARAM(TOGGLE_DESKTOP_ICONS_CMD)), Some(LPARAM(0)));
        }
    }
    desktop_icons_visible()
}