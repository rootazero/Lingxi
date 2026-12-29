//! The taskbar input-mode button: left click switches modes, right click opens the menu.
use crate::candidate_popup::{light_theme_disabled, GdiObject, SelectedObject};
use crate::com::{Object, SERVICE_CLASS};
use crate::runtime::Runtime;
use std::cell::{Cell, RefCell};
use std::os::windows::ffi::{OsStrExt, OsStringExt};
use std::path::{Path, PathBuf};
use std::rc::{Rc, Weak};
use windows::Win32::Foundation::{
    COLORREF, E_FAIL, E_INVALIDARG, E_NOTIMPL, HMODULE, HWND, POINT, RECT,
};
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::System::LibraryLoader::{
    GetModuleFileNameW, GetModuleHandleExW, GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS,
    GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
};
use windows::Win32::UI::Input::KeyboardAndMouse::{GetActiveWindow, GetFocus};
use windows::Win32::UI::Shell::ShellExecuteW;
use windows::Win32::UI::TextServices::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows_core::{
    implement, w, IUnknown, Interface, Ref, Result, BOOL, BSTR, GUID, HSTRING, PCWSTR,
};

/// Must match the window title in `nsh/desktop/nsh.json`.
const SETTINGS_TITLE: PCWSTR = w!("灵犀偏好设置");
const COMMAND_SWITCH: usize = 1;
const COMMAND_SETTINGS: usize = 2;

/// The Chinese/English mode of one activation, shared by the keyboard and the taskbar button.
#[derive(Default)]
pub(crate) struct Mode {
    english: Cell<bool>,
    sinks: RefCell<Vec<(u32, ITfLangBarItemSink)>>,
    next_cookie: Cell<u32>,
}

impl Mode {
    pub(crate) fn is_english(&self) -> bool {
        self.english.get()
    }

    pub(crate) fn toggle(&self) {
        self.english.set(!self.english.get());
        // A sink may call straight back into the button, so release the borrow first.
        let sinks: Vec<_> = self
            .sinks
            .borrow()
            .iter()
            .map(|(_, sink)| sink.clone())
            .collect();
        for sink in sinks {
            let _ = unsafe { sink.OnUpdate(TF_LBI_ICON | TF_LBI_TEXT | TF_LBI_TOOLTIP) };
        }
    }

    fn label(&self) -> &'static str {
        if self.is_english() {
            "英"
        } else {
            "中"
        }
    }
}

/// Removes the button from the language bar on drop.
pub(crate) struct Installed {
    manager: ITfLangBarItemMgr,
    item: ITfLangBarItem,
}

impl Installed {
    /// `runtime` is dangling while no dictionary is loaded; the settings entry still works then.
    pub(crate) fn new(
        manager: &ITfThreadMgr,
        mode: Rc<Mode>,
        runtime: Weak<Runtime>,
    ) -> Result<Self> {
        let manager: ITfLangBarItemMgr = manager.cast()?;
        let button: ITfLangBarItemButton = ModeButton::new(mode, runtime).into();
        let item: ITfLangBarItem = button.cast()?;
        unsafe { manager.AddItem(&item)? };
        Ok(Self { manager, item })
    }
}

impl Drop for Installed {
    fn drop(&mut self) {
        let _ = unsafe { self.manager.RemoveItem(&self.item) };
    }
}

#[implement(ITfLangBarItemButton, ITfSource)]
struct ModeButton {
    mode: Rc<Mode>,
    runtime: Weak<Runtime>,
    _object: Object,
}

impl ModeButton {
    fn new(mode: Rc<Mode>, runtime: Weak<Runtime>) -> Self {
        Self {
            mode,
            runtime,
            _object: Object::new(),
        }
    }

    fn switch(&self) {
        if let Some(runtime) = self.runtime.upgrade() {
            runtime.toggle_mode();
        }
    }

    fn show_menu(&self, at: &POINT) -> Result<()> {
        let mut owner = unsafe { GetFocus() };
        if owner.is_invalid() {
            owner = unsafe { GetActiveWindow() };
        }
        if owner.is_invalid() {
            // A menu needs a window of this thread. Settings must stay reachable without one.
            return open_settings();
        }
        let menu = Menu(unsafe { CreatePopupMenu()? });
        let switch = if self.mode.is_english() {
            w!("切换到中文")
        } else {
            w!("切换到英文")
        };
        let switch_state = if self.runtime.strong_count() == 0 {
            MF_GRAYED
        } else {
            MF_ENABLED
        };
        unsafe {
            AppendMenuW(menu.0, MF_STRING | switch_state, COMMAND_SWITCH, switch)?;
            AppendMenuW(menu.0, MF_SEPARATOR, 0, PCWSTR::null())?;
            AppendMenuW(menu.0, MF_STRING, COMMAND_SETTINGS, w!("灵犀偏好设置…"))?;
        }
        let flags = TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON;
        // With TPM_RETURNCMD the result is the command, or zero when dismissed.
        let command = unsafe { TrackPopupMenuEx(menu.0, flags.0, at.x, at.y, owner, None) };
        match command.0 as usize {
            COMMAND_SWITCH => self.switch(),
            COMMAND_SETTINGS => open_settings()?,
            _ => {}
        }
        Ok(())
    }
}

impl ITfLangBarItem_Impl for ModeButton_Impl {
    fn GetInfo(&self, info: *mut TF_LANGBARITEMINFO) -> Result<()> {
        if info.is_null() {
            return Err(E_INVALIDARG.into());
        }
        let mut value = TF_LANGBARITEMINFO {
            clsidService: SERVICE_CLASS,
            guidItem: GUID_LBI_INPUTMODE,
            dwStyle: TF_LBI_STYLE_BTN_BUTTON | TF_LBI_STYLE_SHOWNINTRAY,
            ..Default::default()
        };
        let description = "灵犀输入模式".encode_utf16();
        for (dest, src) in value.szDescription.iter_mut().zip(description) {
            *dest = src;
        }
        unsafe { info.write(value) };
        Ok(())
    }
    fn GetStatus(&self) -> Result<u32> {
        Ok(0)
    }
    fn Show(&self, _: BOOL) -> Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn GetTooltipString(&self) -> Result<BSTR> {
        Ok(BSTR::from(if self.mode.is_english() {
            "灵犀：英文模式，右键打开菜单"
        } else {
            "灵犀：中文模式，右键打开菜单"
        }))
    }
}

impl ITfLangBarItemButton_Impl for ModeButton_Impl {
    fn OnClick(&self, click: TfLBIClick, at: &POINT, _: *const RECT) -> Result<()> {
        if click == TF_LBI_CLK_RIGHT {
            return self.show_menu(at);
        }
        if click == TF_LBI_CLK_LEFT {
            self.switch();
        }
        Ok(())
    }
    fn InitMenu(&self, _: Ref<ITfMenu>) -> Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn OnMenuSelect(&self, _: u32) -> Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn GetIcon(&self) -> Result<HICON> {
        let light = !light_theme_disabled(w!("SystemUsesLightTheme"));
        mode_icon(self.mode.label(), light)
    }
    fn GetText(&self) -> Result<BSTR> {
        Ok(BSTR::from(self.mode.label()))
    }
}

impl ITfSource_Impl for ModeButton_Impl {
    fn AdviseSink(&self, id: *const GUID, sink: Ref<IUnknown>) -> Result<u32> {
        if id.is_null() || unsafe { *id } != ITfLangBarItemSink::IID {
            return Err(E_INVALIDARG.into());
        }
        let sink = sink.ok()?.cast()?;
        let cookie = self.mode.next_cookie.get().wrapping_add(1);
        self.mode.next_cookie.set(cookie);
        self.mode.sinks.borrow_mut().push((cookie, sink));
        Ok(cookie)
    }
    fn UnadviseSink(&self, cookie: u32) -> Result<()> {
        let removed = {
            let mut sinks = self.mode.sinks.borrow_mut();
            let index = sinks.iter().position(|(id, _)| *id == cookie);
            index.map(|index| sinks.remove(index))
        };
        removed.map(drop).ok_or_else(|| E_INVALIDARG.into())
    }
}

struct Menu(HMENU);
impl Drop for Menu {
    fn drop(&mut self) {
        let _ = unsafe { DestroyMenu(self.0) };
    }
}

/// Setup installs the DLL below `{app}\tsf` and the settings app as `{app}\lingxi.exe`.
fn settings_app(module: &Path) -> Option<PathBuf> {
    let tsf = module
        .ancestors()
        .skip(1)
        .find(|path| path.file_name().is_some_and(|name| name == "tsf"))?;
    Some(tsf.parent()?.join("lingxi.exe"))
}

fn module_path() -> Option<PathBuf> {
    let mut module = HMODULE::default();
    let flags =
        GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT;
    let address = PCWSTR(module_path as *const () as *const u16);
    unsafe { GetModuleHandleExW(flags, address, &mut module) }.ok()?;
    let mut buffer = vec![0u16; 32_768];
    let length = unsafe { GetModuleFileNameW(Some(module), &mut buffer) } as usize;
    (length > 0 && length < buffer.len())
        .then(|| PathBuf::from(std::ffi::OsString::from_wide(&buffer[..length])))
}

/// Runs only on an explicit menu choice. The settings app has no single-instance guard of its own.
fn open_settings() -> Result<()> {
    if let Ok(window) = unsafe { FindWindowW(PCWSTR::null(), SETTINGS_TITLE) } {
        unsafe {
            if IsIconic(window).as_bool() {
                let _ = ShowWindow(window, SW_RESTORE);
            }
            let _ = SetForegroundWindow(window);
        }
        return Ok(());
    }
    let app = module_path()
        .as_deref()
        .and_then(settings_app)
        .ok_or(E_FAIL)?;
    let app = HSTRING::from_wide(&app.as_os_str().encode_wide().collect::<Vec<_>>());
    let result = unsafe {
        ShellExecuteW(
            None::<HWND>,
            w!("open"),
            &app,
            PCWSTR::null(),
            PCWSTR::null(),
            SW_SHOWNORMAL,
        )
    };
    // Documented contract: values up to 32 are errors.
    if result.0 as usize <= 32 {
        return Err(E_FAIL.into());
    }
    Ok(())
}

struct MemoryDc(HDC);
impl Drop for MemoryDc {
    fn drop(&mut self) {
        let _ = unsafe { DeleteDC(self.0) };
    }
}

/// Draws a monochrome glyph, black on a light taskbar and white on a dark one. The caller owns it.
fn mode_icon(label: &str, light: bool) -> Result<HICON> {
    let size = unsafe { GetSystemMetrics(SM_CXSMICON) }.max(16);
    let dc = MemoryDc(unsafe { CreateCompatibleDC(None) });
    if dc.0.is_invalid() {
        return Err(E_FAIL.into());
    }
    let info = BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: size,
            biHeight: -size,
            biPlanes: 1,
            biBitCount: 32,
            biCompression: BI_RGB.0,
            ..Default::default()
        },
        ..Default::default()
    };
    let mut bits = std::ptr::null_mut();
    let color = unsafe { CreateDIBSection(Some(dc.0), &info, DIB_RGB_COLORS, &mut bits, None, 0)? };
    let color_owner = GdiObject::new(color.into())?;
    {
        let font = GdiObject::font(size)?;
        let _bitmap = SelectedObject::new(dc.0, &color_owner)?;
        let _font = SelectedObject::new(dc.0, &font)?;
        let mut text: Vec<u16> = label.encode_utf16().collect();
        let mut bounds = RECT {
            right: size,
            bottom: size,
            ..Default::default()
        };
        let flags = DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX;
        unsafe {
            SetBkMode(dc.0, TRANSPARENT);
            SetTextColor(dc.0, COLORREF(0x00ff_ffff));
            if DrawTextW(dc.0, &mut text, &mut bounds, flags) == 0 {
                return Err(E_FAIL.into());
            }
            let _ = GdiFlush();
        }
    }
    // GDI leaves alpha at zero, so use the coverage of white on black as premultiplied alpha.
    let pixels =
        unsafe { std::slice::from_raw_parts_mut(bits.cast::<u32>(), (size * size) as usize) };
    for pixel in pixels {
        let [blue, green, red, _] = pixel.to_le_bytes();
        let alpha = blue.max(green).max(red);
        let ink = if light { 0 } else { alpha };
        *pixel = u32::from_le_bytes([ink, ink, ink, alpha]);
    }
    let stride = (size as usize).div_ceil(16) * 2;
    let opaque = vec![0u8; stride * size as usize];
    let mask = unsafe { CreateBitmap(size, size, 1, 1, Some(opaque.as_ptr().cast())) };
    let _mask_owner = GdiObject::new(mask.into())?;
    // The icon copies both bitmaps.
    unsafe {
        CreateIconIndirect(&ICONINFO {
            fIcon: true.into(),
            hbmMask: mask,
            hbmColor: color,
            ..Default::default()
        })
    }
}

#[cfg(test)]
#[path = "language_bar_tests.rs"]
mod tests;
