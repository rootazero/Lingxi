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
            assert!(ink.clone().count() > 16, "{label} is almost invisible");
            assert!(theme_matches(&pixels, light));
            unsafe {
                let _ = DeleteObject(parts.hbmColor.into());
                let _ = DeleteObject(parts.hbmMask.into());
                DestroyIcon(icon).unwrap();
            }
        }
    }
}

fn menu() -> MenuState {
    MenuState {
        activation: 9,
        epoch: Some(4),
        owner: HWND(1usize as _),
        english: false,
        can_switch: true,
    }
}

#[test]
fn missing_owner_cancellation_and_unknown_commands_never_start_settings() {
    let state = menu();
    assert!(menu_owner(HWND::default(), HWND::default()).is_err());
    for id in [0, 99] {
        assert_eq!(choose(id, state, Some(state)), None);
    }
    assert_eq!(
        choose(COMMAND_SETTINGS, state, Some(state)),
        Some(Command::Settings)
    );
    let no_dictionary = MenuState {
        epoch: None,
        can_switch: false,
        ..state
    };
    assert_eq!(
        choose(COMMAND_SETTINGS, no_dictionary, Some(no_dictionary)),
        Some(Command::Settings)
    );
    assert_eq!(
        choose(COMMAND_SWITCH, no_dictionary, Some(no_dictionary)),
        None
    );
}

#[test]
fn settings_survive_lost_focus_without_dictionary_only_until_deactivation() {
    let mode = Rc::new(Mode::default());
    let button = ModeButton::new(mode.clone(), Weak::new());
    mode.activate();
    let mut before = button.menu_state().unwrap();
    before.owner = HWND(1usize as _);
    let mut after = button.menu_state().unwrap();
    after.owner = HWND::default();
    assert_eq!(
        choose(COMMAND_SETTINGS, before, Some(after)),
        Some(Command::Settings)
    );
    assert_eq!(choose(COMMAND_SWITCH, before, Some(after)), None);
    mode.active.set(false);
    assert_eq!(
        choose(COMMAND_SETTINGS, before, button.menu_state().ok()),
        None
    );
}

#[test]
fn dismissed_activation_changed_focus_and_pending_composition_reject_stale_commands() {
    let state = menu();
    for current in [
        None,
        Some(MenuState {
            activation: 10,
            ..state
        }),
    ] {
        assert_eq!(choose(COMMAND_SETTINGS, state, current), None);
        assert_eq!(choose(COMMAND_SWITCH, state, current), None);
    }
    for current in [
        MenuState {
            epoch: Some(5),
            ..state
        },
        MenuState {
            owner: HWND(2usize as _),
            ..state
        },
        MenuState {
            owner: HWND::default(),
            ..state
        },
    ] {
        assert_eq!(choose(COMMAND_SWITCH, state, Some(current)), None);
        let opened = Cell::new(false);
        execute(
            choose(COMMAND_SETTINGS, state, Some(current)),
            || panic!(),
            || {
                opened.set(true);
                Ok(())
            },
        )
        .unwrap();
        assert!(opened.get());
    }
    let busy = MenuState {
        can_switch: false,
        ..state
    };
    assert_eq!(choose(COMMAND_SWITCH, busy, Some(state)), None);
    assert_eq!(choose(COMMAND_SWITCH, state, Some(busy)), None);
    assert_eq!(
        choose(
            COMMAND_SWITCH,
            state,
            Some(MenuState {
                english: true,
                ..state
            })
        ),
        None
    );
    assert_eq!(
        choose(COMMAND_SWITCH, state, Some(state)),
        Some(Command::Switch)
    );
}

#[test]
fn settings_launch_requires_normal_privileges_and_the_installed_image() {
    for flags in [[1, 0, 0], [0, 1, 0], [0, 0, 1]] {
        assert!(check_privileges(flags).is_err());
    }
    assert!(check_privileges([0; 3]).is_ok());
    let installed = std::env::current_exe().unwrap();
    let other = PathBuf::from(std::env::var_os("SystemRoot").unwrap()).join("System32\\cmd.exe");
    assert!(!same_image(&installed, &other).unwrap());
    assert!(same_image(&installed, &installed).unwrap());
    let uppercase = PathBuf::from(installed.to_string_lossy().to_uppercase());
    assert!(same_image(&installed, &uppercase).unwrap());
    assert!(execute(Some(Command::Settings), || panic!(), || Err(E_FAIL.into())).is_err());
    execute(Some(Command::Switch), || (), || panic!()).unwrap();
    execute(None, || panic!(), || panic!()).unwrap();
}

#[implement(ITfLangBarItemSink)]
struct Unsubscribe(ITfSource, Rc<Cell<u32>>);
impl ITfLangBarItemSink_Impl for Unsubscribe_Impl {
    fn OnUpdate(&self, _: u32) -> Result<()> {
        unsafe { self.0.UnadviseSink(self.1.get()) }
    }
}
#[test]
fn reentrant_unsubscribe_skips_the_removed_sink() {
    let mode = Rc::new(Mode::default());
    let button: ITfLangBarItemButton = ModeButton::new(mode.clone(), Weak::new()).into();
    let source: ITfSource = button.cast().unwrap();
    let cookie = Rc::new(Cell::new(0));
    let first: ITfLangBarItemSink = Unsubscribe(source.clone(), cookie.clone()).into();
    let calls = Rc::new(Cell::new(0));
    let second: ITfLangBarItemSink = Updates(calls.clone()).into();
    unsafe {
        let id = source.AdviseSink(&ITfLangBarItemSink::IID, &first).unwrap();
        cookie.set(
            source
                .AdviseSink(&ITfLangBarItemSink::IID, &second)
                .unwrap(),
        );
        mode.toggle();
        source.UnadviseSink(id).unwrap();
    }
    assert_eq!(calls.get(), 0);
}

#[test]
fn settings_error_only_suggests_normal_privileges_for_restricted_hosts() {
    for flags in [[1, 0, 0], [0, 1, 0], [0, 0, 1]] {
        let message = unsafe { settings_error_message(Some(flags)).to_string() }.unwrap();
        assert!(message.contains("请从普通权限的桌面启动灵犀"));
    }
    for flags in [Some([0; 3]), None] {
        let message = unsafe { settings_error_message(flags).to_string() }.unwrap();
        assert!(message.contains("开始菜单"));
        assert!(!message.contains("权限"));
    }
}

#[test]
fn process_token_flags_are_readable_without_a_desktop() {
    if let Err(error) = host_flags().and_then(check_privileges) {
        assert_eq!(error.code(), E_ACCESSDENIED);
    }
}

fn theme_matches(pixels: &[u32], light: bool) -> bool {
    pixels.contains(&0)
        && pixels.iter().all(|pixel| {
            let [blue, green, red, alpha] = pixel.to_le_bytes();
            let expected = if light { 0 } else { alpha };
            [blue, green, red] == [expected; 3]
        })
}

#[test]
fn incorrect_ink_alpha_and_dirty_transparent_pixels_are_rejected() {
    assert!(!theme_matches(&[0, 0xffffffff], true));
    assert!(!theme_matches(&[0, 0xffffffff, 0x80ffffff], false));
    assert!(!theme_matches(&[0x00ff0000, 0xff000000], true));
    assert!(theme_matches(&[0, 0x80808080, 0xffffffff], false));
    assert!(theme_matches(&[0, 0x80000000, 0xff000000], true));
}

#[cfg(feature = "local-diagnostic")]
#[test]
fn menu_diagnostic_records_actions_and_refusals_without_window_identity() {
    crate::EVENTS.with_borrow_mut(Vec::clear);
    let state = menu();
    choose(COMMAND_SETTINGS, state, None);
    choose(
        COMMAND_SWITCH,
        state,
        Some(MenuState {
            epoch: Some(5),
            ..state
        }),
    );
    execute(
        choose(COMMAND_SETTINGS, state, Some(state)),
        || panic!(),
        || Ok(()),
    )
    .unwrap();
    crate::EVENTS.with_borrow(|events| {
        assert_eq!(
            events,
            &[
                "Menu returned=settings",
                "Menu rejected reason=inactive",
                "Menu returned=switch",
                "Menu rejected reason=epoch",
                "Menu returned=settings",
                "Menu action=settings",
                "Settings opened",
            ]
        );
    });
}

#[test]
fn same_image_accepts_short_paths_and_rejects_a_different_file_with_the_same_name() {
    use std::os::windows::ffi::OsStrExt;
    use windows::Win32::Storage::FileSystem::GetShortPathNameW;
    let app = std::env::current_exe().unwrap();
    let long: Vec<_> = app.as_os_str().encode_wide().chain([0]).collect();
    let mut short = vec![0; 32_768];
    let len = unsafe { GetShortPathNameW(PCWSTR(long.as_ptr()), Some(&mut short)) } as usize;
    assert!((1..short.len()).contains(&len));
    let alias = PathBuf::from(std::ffi::OsString::from_wide(&short[..len]));
    assert!(same_image(&app, &alias).unwrap());
    let dir = app
        .parent()
        .unwrap()
        .join(format!("image-test-{}", std::process::id()));
    std::fs::create_dir(&dir).unwrap();
    let other = dir.join(app.file_name().unwrap());
    std::fs::write(&other, b"other").unwrap();
    let result = same_image(&app, &other);
    std::fs::remove_file(&other).unwrap();
    std::fs::remove_dir(dir).unwrap();
    assert!(!result.unwrap());
    assert!(same_image(&app, &other).is_err());
}

#[test]
fn settings_search_continues_after_unrelated_and_inaccessible_windows() {
    let [unknown, unrelated, installed] = [1usize, 2, 3].map(|id| HWND(id as _));
    let check = |window| {
        if window == unknown {
            return Err(E_ACCESSDENIED.into());
        }
        Ok(window == installed)
    };
    assert_eq!(
        find_settings([unknown, unrelated, installed], check).unwrap(),
        Some(installed)
    );
    assert_eq!(find_settings([unrelated], check).unwrap(), None);
    assert_eq!(
        find_settings([unknown, unrelated], check)
            .unwrap_err()
            .code(),
        E_ACCESSDENIED
    );
}

#[test]
fn settings_enumeration_failure_must_not_launch() {
    let mut launched = false;
    let result =
        show_or_launch_settings(Path::new("lingxi.exe"), Err(E_ACCESSDENIED.into()), || {
            launched = true;
            Ok(())
        });
    assert!(!launched);
    assert_eq!(result.unwrap_err().code(), E_ACCESSDENIED);
}

#[test]
fn settings_empty_snapshot_allows_launch() {
    let mut launched = false;
    show_or_launch_settings(Path::new("lingxi.exe"), Ok(Vec::new()), || {
        launched = true;
        Ok(())
    })
    .unwrap();
    assert!(launched);
}

fn test_window(title: PCWSTR, parent: Option<HWND>) -> HWND {
    unsafe {
        CreateWindowExW(
            WINDOW_EX_STYLE(0),
            w!("STATIC"),
            title,
            WS_POPUP,
            0,
            0,
            0,
            0,
            parent,
            None,
            None,
            None,
        )
    }
    .unwrap()
}

fn with_unresponsive_window<T>(minimized: bool, check: impl FnOnce(HWND) -> T) -> T {
    use std::sync::mpsc;
    use std::time::Duration;

    let (ready, handle) = mpsc::channel();
    let (release, wait) = mpsc::channel();
    let owner = std::thread::spawn(move || {
        let window = test_window(w!("unrelated"), None);
        if minimized {
            let _ = unsafe { ShowWindow(window, SW_SHOWMINNOACTIVE) };
        }
        ready.send(window.0 as usize).unwrap();
        // Do not pump messages. Always exit to release a blocked caller on timeout.
        let completed = wait.recv_timeout(Duration::from_secs(2));
        unsafe { DestroyWindow(window) }.unwrap();
        completed
    });
    let window = HWND(handle.recv().unwrap() as _);
    let result = check(window);
    let _ = release.send(());
    owner
        .join()
        .unwrap()
        .expect("caller waited for the window thread");
    result
}

#[test]
fn settings_window_does_not_wait_for_an_unresponsive_host_thread() {
    let result = with_unresponsive_window(false, |window| {
        settings_window(window, Path::new("lingxi.exe"))
    });
    assert!(!result.unwrap());
}

#[test]
fn settings_restore_does_not_wait_for_an_unresponsive_window() {
    let _foreground = crate::TEST_FOREGROUND.write().unwrap_or_else(|e| e.into_inner());
    let (minimized, result) = with_unresponsive_window(true, |window| {
        (
            unsafe { IsIconic(window) }.as_bool(),
            restore_settings_window(window),
        )
    });
    assert!(minimized);
    result.unwrap();
}

#[test]
fn settings_restore_leaves_the_minimized_state() {
    let _foreground = crate::TEST_FOREGROUND.write().unwrap_or_else(|e| e.into_inner());
    let window = test_window(w!("unrelated"), None);
    let _ = unsafe { ShowWindow(window, SW_SHOWMINNOACTIVE) };
    let minimized = unsafe { IsIconic(window) }.as_bool();
    let result = restore_settings_window(window);
    // Retrieving messages also delivers the posted show request.
    let mut message = MSG::default();
    while unsafe { PeekMessageW(&mut message, Some(window), 0, 0, PM_REMOVE) }.as_bool() {
        unsafe { DispatchMessageW(&message) };
    }
    let restored = !unsafe { IsIconic(window) }.as_bool();
    unsafe { DestroyWindow(window) }.unwrap();
    assert!(minimized);
    result.unwrap();
    assert!(restored);
}

#[test]
fn settings_snapshot_with_a_destroyed_window_launches_once() {
    let window = test_window(w!("unrelated"), None);
    let snapshot = vec![window];
    unsafe { DestroyWindow(window) }.unwrap();
    let mut launches = 0;
    let result = show_or_launch_settings(Path::new("lingxi.exe"), Ok(snapshot), || {
        launches += 1;
        Ok(())
    });
    assert_eq!(launches, 1);
    result.unwrap();
}

#[test]
fn settings_window_disappearing_after_title_match_is_ignored() {
    let window = test_window(SETTINGS_TITLE, None);
    let result = check_settings_window(window, || {
        unsafe { DestroyWindow(window) }.unwrap();
        matches_settings_image(window, Path::new("lingxi.exe"))
    });
    assert!(!unsafe { IsWindow(Some(window)) }.as_bool());
    assert!(!result.unwrap());
}

#[test]
fn settings_live_window_with_unverifiable_image_prevents_launch() {
    let window = test_window(SETTINGS_TITLE, None);
    let mut launched = false;
    let result = show_or_launch_settings(Path::new(""), Ok(vec![window]), || {
        launched = true;
        Ok(())
    });
    unsafe { DestroyWindow(window) }.unwrap();
    assert!(result.is_err());
    assert!(!launched);
}

#[test]
fn settings_window_keeps_process_open_through_pid_recheck() {
    let app = std::env::current_exe().unwrap();
    let window = test_window(SETTINGS_TITLE, Some(HWND_MESSAGE));
    let result = settings_window(window, &app);
    unsafe { DestroyWindow(window) }.unwrap();
    assert!(result.unwrap());
}
