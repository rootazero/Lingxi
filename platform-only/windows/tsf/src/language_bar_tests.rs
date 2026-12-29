use super::*;

#[implement(ITfLangBarItemSink)]
struct Updates(Rc<Cell<u32>>);
impl ITfLangBarItemSink_Impl for Updates_Impl {
    fn OnUpdate(&self, flags: u32) -> Result<()> {
        assert_ne!(flags & TF_LBI_ICON, 0);
        self.0.set(self.0.get() + 1);
        Ok(())
    }
}

#[test]
fn settings_app_is_found_from_both_installed_dll_layouts() {
    let app = Some(PathBuf::from(r"C:\Program Files\lingxi\lingxi.exe"));
    for dll in [
        r"C:\Program Files\lingxi\tsf\lingxi_windows_tsf.dll",
        r"C:\Program Files\lingxi\tsf\versions\0123456789abcdef0123456789abcdef\lingxi_windows_tsf.dll",
    ] {
        assert_eq!(settings_app(Path::new(dll)), app);
    }
    let elsewhere = Path::new(r"C:\build\release\lingxi_windows_tsf.dll");
    assert_eq!(settings_app(elsewhere), None);
}

#[test]
fn module_path_names_the_binary_that_contains_this_code() {
    assert_eq!(module_path(), std::env::current_exe().ok());
}

#[test]
fn button_is_the_taskbar_mode_icon_and_follows_mode_changes() {
    let mode = Rc::new(Mode::default());
    let button: ITfLangBarItemButton = ModeButton::new(mode.clone(), Weak::new()).into();
    let mut info = TF_LANGBARITEMINFO::default();
    unsafe { button.GetInfo(&mut info) }.unwrap();
    assert_eq!(info.guidItem, GUID_LBI_INPUTMODE);
    assert_ne!(info.dwStyle & TF_LBI_STYLE_SHOWNINTRAY, 0);

    let updates = Rc::new(Cell::new(0));
    let sink: ITfLangBarItemSink = Updates(updates.clone()).into();
    let source: ITfSource = button.cast().unwrap();
    let cookie = unsafe { source.AdviseSink(&ITfLangBarItemSink::IID, &sink) }.unwrap();
    assert_eq!(unsafe { button.GetText() }.unwrap().to_string(), "中");
    mode.toggle();
    assert_eq!(updates.get(), 1);
    assert_eq!(unsafe { button.GetText() }.unwrap().to_string(), "英");

    unsafe { source.UnadviseSink(cookie) }.unwrap();
    assert!(unsafe { source.UnadviseSink(cookie) }.is_err());
    mode.toggle();
    assert_eq!(updates.get(), 1);
}

#[test]
fn left_click_without_a_dictionary_does_not_pretend_to_switch() {
    let mode = Rc::new(Mode::default());
    let button: ITfLangBarItemButton = ModeButton::new(mode.clone(), Weak::new()).into();
    unsafe { button.OnClick(TF_LBI_CLK_LEFT, POINT::default(), &RECT::default()) }.unwrap();
    assert!(!mode.is_english());
}

#[test]
fn mode_icons_have_visible_ink_in_both_taskbar_themes() {
    for label in ["中", "英"] {
        for light in [true, false] {
            let icon = mode_icon(label, light).unwrap();
            let mut parts = ICONINFO::default();
            unsafe { GetIconInfo(icon, &mut parts) }.unwrap();
            let mut bitmap = BITMAP::default();
            let length = std::mem::size_of::<BITMAP>() as i32;
            unsafe {
                GetObjectW(
                    parts.hbmColor.into(),
                    length,
                    Some((&mut bitmap as *mut BITMAP).cast()),
                )
            };
            let mut pixels = vec![0u32; (bitmap.bmWidth * bitmap.bmHeight) as usize];
            let bytes = (pixels.len() * 4) as i32;
            let read = unsafe { GetBitmapBits(parts.hbmColor, bytes, pixels.as_mut_ptr().cast()) };
            assert_eq!(read, bytes);
            let ink = pixels.iter().filter(|pixel| **pixel >> 24 > 0x80);
            let expected = if light { 0 } else { 0xff };
            assert!(ink.clone().count() > 16, "{label} is almost invisible");
            assert!(ink.clone().any(|pixel| pixel & 0xff >= expected));
            assert!(pixels.iter().any(|pixel| pixel >> 24 == 0));
            unsafe {
                let _ = DeleteObject(parts.hbmColor.into());
                let _ = DeleteObject(parts.hbmMask.into());
                DestroyIcon(icon).unwrap();
            }
        }
    }
}
