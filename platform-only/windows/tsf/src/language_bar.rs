//! The taskbar input-mode button: left click switches modes, right click opens the menu.
use crate::candidate_popup::{light_theme_disabled, GdiObject, SelectedObject};
use crate::com::{Object, SERVICE_CLASS};
use crate::runtime::Runtime;
use std::cell::{Cell, RefCell};
use std::os::windows::ffi::OsStringExt;
use std::path::{Path, PathBuf};
use std::rc::{Rc, Weak};
use windows::Win32::Foundation::{
    CloseHandle, COLORREF, E_ACCESSDENIED, E_FAIL, E_INVALIDARG, E_NOTIMPL, HANDLE, HMODULE, HWND,
    LPARAM, POINT, RECT,
};
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::Security::{
    GetTokenInformation, TokenElevation, TokenIsAppContainer, TokenIsRestricted, TOKEN_QUERY,
};
use windows::Win32::System::LibraryLoader::{
    GetModuleFileNameW, GetModuleHandleExW, GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS,
    GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
};
use windows::Win32::System::Threading::{
    GetCurrentProcess, OpenProcess, OpenProcessToken, QueryFullProcessImageNameW,
    PROCESS_NAME_WIN32, PROCESS_QUERY_LIMITED_INFORMATION,
};
use windows::Win32::UI::Input::KeyboardAndMouse::{GetActiveWindow, GetFocus};
use windows::Win32::UI::TextServices::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows_core::{
    implement, w, IUnknown, Interface, Owned, Ref, Result, BOOL, BSTR, GUID, PCWSTR, PWSTR,
};

/// Must match the window title in `nsh/desktop/nsh.json`.
const SETTINGS_TITLE: PCWSTR = w!("灵犀偏好设置");
const COMMAND_SWITCH: usize = 1;
const COMMAND_SETTINGS: usize = 2;

/// The Chinese/English mode of one activation, shared by the keyboard and the taskbar button.
#[derive(Default)]
pub(crate) struct Mode {
    active: Cell<bool>,
    english: Cell<bool>,
    sinks: RefCell<Vec<(u32, ITfLangBarItemSink)>>,
    next_cookie: Cell<u32>,
}

impl Mode {
    pub(crate) fn activate(&self) {
        self.active.set(true);
    }

    pub(crate) fn is_english(&self) -> bool {
        self.english.get()
    }

    pub(crate) fn toggle(&self) {
        self.english.set(!self.english.get());
        // A sink may call straight back into the button, so release the borrow first.
        let cookies: Vec<_> = self
            .sinks
            .borrow()
            .iter()
            .map(|(cookie, _)| *cookie)
            .collect();
        for cookie in cookies {
            let sink = self
                .sinks
                .borrow()
                .iter()
                .find(|(id, _)| *id == cookie)
                .map(|(_, sink)| sink.clone());
            let Some(sink) = sink else { continue };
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
    mode: Rc<Mode>,
    manager: ITfLangBarItemMgr,
    item: ITfLangBarItem,
}

impl Installed {
    pub(crate) fn invalidate(&self) {
        self.mode.active.set(false);
    }

    /// `runtime` is dangling while no dictionary is loaded; the settings entry still works then.
    pub(crate) fn new(
        manager: &ITfThreadMgr,
        mode: Rc<Mode>,
        runtime: Weak<Runtime>,
    ) -> Result<Self> {
        let manager: ITfLangBarItemMgr = manager.cast()?;
        let button: ITfLangBarItemButton = ModeButton::new(mode.clone(), runtime).into();
        let item: ITfLangBarItem = button.cast()?;
        unsafe { manager.AddItem(&item)? };
        Ok(Self {
            manager,
            item,
            mode,
        })
    }
}

impl Drop for Installed {
    fn drop(&mut self) {
        self.invalidate();
        let _ = unsafe { self.manager.RemoveItem(&self.item) };
    }
}

#[derive(Clone, Copy)]
struct MenuState {
    activation: usize,
    owner: HWND,
    epoch: Option<u64>,
    english: bool,
    can_switch: bool,
}

#[derive(Debug, Eq, PartialEq)]
enum Command {
    Switch,
    Settings,
}

fn menu_owner(focus: HWND, active: HWND) -> Result<HWND> {
    let owner = if focus.is_invalid() { active } else { focus };
    if owner.is_invalid() {
        return Err(E_FAIL.into());
    }
    Ok(owner)
}

#[cfg(feature = "local-diagnostic")]
fn trace_foreground(owner: HWND) {
    let foreground = unsafe { GetForegroundWindow() };
    let root = unsafe { GetAncestor(owner, GA_ROOT) };
    crate::trace(if foreground.is_invalid() {
        "Menu foreground=none"
    } else if !root.is_invalid() && root == unsafe { GetAncestor(foreground, GA_ROOT) } {
        "Menu foreground=same-root"
    } else {
        "Menu foreground=other"
    });
}

fn choose(id: usize, before: MenuState, after: Option<MenuState>) -> Option<Command> {
    #[cfg(feature = "local-diagnostic")]
    crate::trace(match id {
        COMMAND_SETTINGS => "Menu returned=settings",
        COMMAND_SWITCH => "Menu returned=switch",
        0 => "Menu returned=cancel",
        _ => "Menu returned=unknown",
    });
    #[cfg(feature = "local-diagnostic")]
    if after.is_none() {
        crate::trace("Menu rejected reason=inactive");
    }
    let after = after?;
    if before.activation != after.activation {
        diagnostic!("Menu rejected reason=activation");
        return None;
    }
    if id == COMMAND_SETTINGS {
        return Some(Command::Settings);
    }
    if id != COMMAND_SWITCH {
        diagnostic!("Menu rejected reason=no-command");
    } else if before.owner.is_invalid() || before.owner != after.owner {
        diagnostic!("Menu rejected reason=owner");
    } else if before.epoch != after.epoch {
        diagnostic!("Menu rejected reason=epoch");
    } else if before.english != after.english {
        diagnostic!("Menu rejected reason=mode");
    } else if !before.can_switch || !after.can_switch {
        diagnostic!("Menu rejected reason=unavailable");
    } else {
        return Some(Command::Switch);
    }
    None
}

fn execute(
    command: Option<Command>,
    switch: impl FnOnce(),
    settings: impl FnOnce() -> Result<()>,
) -> Result<()> {
    match command {
        Some(Command::Switch) => {
            diagnostic!("Menu action=switch");
            switch();
        }
        Some(Command::Settings) => {
            diagnostic!("Menu action=settings");
            diagnosed!("Settings failed", settings())?;
            diagnostic!("Settings opened");
        }
        None => (),
    }
    Ok(())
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
        if !self.mode.active.get() {
            return;
        }
        if let Some(runtime) = self.runtime.upgrade() {
            runtime.toggle_mode();
        }
    }

    fn menu_state(&self) -> Result<MenuState> {
        if !self.mode.active.get() {
            return Err(E_FAIL.into());
        }
        let runtime = self.runtime.upgrade();
        Ok(MenuState {
            activation: Rc::as_ptr(&self.mode) as usize,
            owner: unsafe { menu_owner(GetFocus(), GetActiveWindow()) }.unwrap_or_default(),
            epoch: runtime.as_ref().map(|r| r.menu_epoch()),
            english: self.mode.is_english(),
            can_switch: runtime.is_some_and(|r| r.can_toggle_mode()),
        })
    }

    fn show_menu(&self, at: &POINT) -> Result<()> {
        let before = diagnosed!("Menu rejected reason=inactive", self.menu_state())?;
        let owner = before.owner;
        if owner.is_invalid() {
            diagnostic!("Menu rejected reason=no-owner");
            return Err(E_FAIL.into());
        }
        diagnostic!("Menu owner=present");
        #[cfg(feature = "local-diagnostic")]
        trace_foreground(owner);
        let menu = Menu(unsafe { CreatePopupMenu()? });
        let switch = if before.english {
            w!("切换到中文")
        } else {
            w!("切换到英文")
        };
        let switch_state = if !before.can_switch {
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
        #[cfg(feature = "local-diagnostic")]
        trace_foreground(owner);
        let command = choose(command.0 as usize, before, self.menu_state().ok());
        execute(
            command,
            || self.switch(),
            || {
                let flags = host_flags();
                let known_flags = flags.as_ref().ok().copied();
                flags.and_then(open_settings).inspect_err(|_| unsafe {
                    let _ = MessageBoxW(
                        Some(owner),
                        settings_error_message(known_flags),
                        w!("灵犀"),
                        MB_OK | MB_ICONERROR,
                    );
                })
            },
        )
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
            diagnostic!("Menu right-click");
            return diagnosed!("Menu failed", self.show_menu(at));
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

fn check_privileges(flags: [u32; 3]) -> Result<()> {
    if flags != [0; 3] {
        return Err(E_ACCESSDENIED.into());
    }
    Ok(())
}

fn settings_error_message(flags: Option<[u32; 3]>) -> PCWSTR {
    if flags.is_some_and(|flags| check_privileges(flags).is_err()) {
        w!("无法安全打开或前置灵犀偏好设置。请从普通权限的桌面启动灵犀。")
    } else {
        w!("无法打开或前置灵犀偏好设置。请从开始菜单打开灵犀（lingxi）。")
    }
}

fn host_flags() -> Result<[u32; 3]> {
    let mut token = HANDLE::default();
    unsafe { OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token)? };
    let read = |class| -> Result<u32> {
        let mut flag = 0u32;
        let mut size = 0;
        unsafe {
            GetTokenInformation(
                token,
                class,
                Some((&mut flag as *mut u32).cast()),
                4,
                &mut size,
            )?
        };
        if size != 4 {
            return Err(E_FAIL.into());
        }
        Ok(flag)
    };
    let flags = [TokenElevation, TokenIsRestricted, TokenIsAppContainer].map(read);
    unsafe { CloseHandle(token)? };
    let [elevated, restricted, container] = flags;
    Ok([elevated?, restricted?, container?])
}

fn same_image(app: &Path, process: &Path) -> Result<bool> {
    use std::fs::File;
    use std::os::windows::io::AsRawHandle;
    use windows::Win32::Storage::FileSystem::{
        FileIdInfo, GetFileInformationByHandleEx, FILE_ID_INFO,
    };
    let identity = |file: &File| -> Result<FILE_ID_INFO> {
        let mut info = FILE_ID_INFO::default();
        unsafe {
            GetFileInformationByHandleEx(
                HANDLE(file.as_raw_handle()),
                FileIdInfo,
                (&mut info as *mut FILE_ID_INFO).cast(),
                std::mem::size_of::<FILE_ID_INFO>() as u32,
            )?;
        }
        Ok(info)
    };
    let app = File::open(app).map_err(|_| E_FAIL)?;
    let process = File::open(process).map_err(|_| E_FAIL)?;
    let (expected, actual) = (identity(&app)?, identity(&process)?);
    Ok(expected.VolumeSerialNumber == actual.VolumeSerialNumber
        && expected.FileId.Identifier == actual.FileId.Identifier)
}

fn find_settings(
    windows: impl IntoIterator<Item = HWND>,
    check: impl Fn(HWND) -> Result<bool>,
) -> Result<Option<HWND>> {
    let mut result = Ok(None);
    for window in windows {
        match check(window) {
            Ok(true) => return Ok(Some(window)),
            Ok(false) => (),
            Err(error) => result = Err(error),
        }
    }
    result
}

fn top_level_windows() -> Result<Vec<HWND>> {
    unsafe extern "system" fn collect(window: HWND, data: LPARAM) -> BOOL {
        // EnumWindows invokes the callback synchronously with the caller's vector.
        unsafe { &mut *(data.0 as *mut Vec<HWND>) }.push(window);
        BOOL(1)
    }
    let mut windows = Vec::new();
    unsafe {
        EnumWindows(
            Some(collect),
            LPARAM(std::ptr::from_mut(&mut windows) as isize),
        )?
    };
    Ok(windows)
}

fn settings_window(window: HWND, app: &Path) -> Result<bool> {
    check_settings_window(window, || matches_settings_image(window, app))
}

fn check_settings_window(window: HWND, verify: impl FnOnce() -> Result<bool>) -> Result<bool> {
    let mut title = [0u16; 64];
    // Read the stored caption directly. GetWindowTextW sends synchronous WM_GETTEXT
    // to same-process windows and can stall the host on an unresponsive thread.
    let len = unsafe { InternalGetWindowText(window, &mut title) };
    if &title[..len as usize] != unsafe { SETTINGS_TITLE.as_wide() } {
        return Ok(false);
    }
    match verify() {
        Err(_) if !unsafe { IsWindow(Some(window)) }.as_bool() => Ok(false),
        result => result,
    }
}

fn matches_settings_image(window: HWND, app: &Path) -> Result<bool> {
    let mut pid = 0;
    if unsafe { GetWindowThreadProcessId(window, Some(&mut pid)) } == 0 {
        return Err(E_FAIL.into());
    }
    // Keep the process handle alive through the second window PID check.
    let process =
        unsafe { Owned::new(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid)?) };
    let mut image = vec![0u16; 32_768];
    let mut size = image.len() as u32;
    unsafe {
        QueryFullProcessImageNameW(
            *process,
            PROCESS_NAME_WIN32,
            PWSTR(image.as_mut_ptr()),
            &mut size,
        )?;
    }
    let path = PathBuf::from(std::ffi::OsString::from_wide(&image[..size as usize]));
    let matches = same_image(app, &path)?;
    let mut current = 0;
    if unsafe { GetWindowThreadProcessId(window, Some(&mut current)) } == 0 || pid != current {
        return Err(E_FAIL.into());
    }
    #[cfg(test)]
    assert_eq!(
        unsafe { windows::Win32::System::Threading::GetProcessId(*process) },
        pid
    );
    Ok(matches)
}

/// Runs only on an explicit menu choice. Never inherit an elevated or restricted host token.
fn open_settings(flags: [u32; 3]) -> Result<()> {
    check_privileges(flags)?;
    let app = module_path()
        .as_deref()
        .and_then(settings_app)
        .filter(|app| app.is_absolute() && app.is_file())
        .ok_or(E_FAIL)?;
    show_or_launch_settings(&app, top_level_windows(), || launch_settings(&app))
}

fn show_or_launch_settings(
    app: &Path,
    windows: Result<Vec<HWND>>,
    launch: impl FnOnce() -> Result<()>,
) -> Result<()> {
    if let Some(window) = find_settings(windows?, |window| settings_window(window, app))? {
        restore_settings_window(window)?;
        unsafe {
            if !SetForegroundWindow(window).as_bool() {
                return Err(E_FAIL.into());
            }
        }
        return Ok(());
    }
    launch()
}

fn restore_settings_window(window: HWND) -> Result<()> {
    unsafe {
        if IsIconic(window).as_bool() && !ShowWindowAsync(window, SW_RESTORE).as_bool() {
            return Err(E_FAIL.into());
        }
    }
    Ok(())
}

fn launch_settings(app: &Path) -> Result<()> {
    use std::process::Stdio;
    std::process::Command::new(app)
        .current_dir(app.parent().ok_or(E_FAIL)?)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|_| E_FAIL)?;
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
