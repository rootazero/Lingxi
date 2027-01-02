use super::*;
use crate::edit_session_tests::with_document;
use crate::keys_tests::{candidate_draft, measured_view};
use engine::Base;
use lingxi_windows_offline_settings::{OfflineResources, OfflineSettingsSnapshot, VERSION};
use windows::Win32::UI::{
    TextServices::{ITfDocumentMgr, TF_ANCHOR_END},
    WindowsAndMessaging::GetForegroundWindow,
};

fn write(context: &ITfContext, client: u32, edit: impl FnOnce(u32) -> Result<()> + 'static) {
    let result = Rc::new(Cell::new(None));
    let capture = result.clone();
    request_write(context, client, 0, move |cookie, _| {
        capture.set(Some(edit(cookie)));
        Ok(())
    });
    result.take().expect("real TSF write callback").unwrap();
}

/// Gives the bare test context a window, as a real edit control has. It reports no text layout.
#[implement(windows::Win32::UI::TextServices::ITfContextOwner)]
struct ContextWindow(windows::Win32::Foundation::HWND);

impl windows::Win32::UI::TextServices::ITfContextOwner_Impl for ContextWindow_Impl {
    fn GetACPFromPoint(&self, _: *const windows::Win32::Foundation::POINT, _: u32) -> Result<i32> {
        Err(windows::Win32::Foundation::E_NOTIMPL.into())
    }
    fn GetTextExt(
        &self,
        _: i32,
        _: i32,
        bounds: *mut windows::Win32::Foundation::RECT,
        clipped: *mut windows_core::BOOL,
    ) -> Result<()> {
        unsafe {
            *bounds = RECT {
                left: 60,
                top: 50,
                right: 61,
                bottom: 80,
            };
            *clipped = BOOL(0);
        }
        Ok(())
    }
    fn GetScreenExt(&self) -> Result<windows::Win32::Foundation::RECT> {
        Err(windows::Win32::Foundation::E_NOTIMPL.into())
    }
    fn GetStatus(&self) -> Result<windows::Win32::UI::TextServices::TS_STATUS> {
        Ok(Default::default())
    }
    fn GetWnd(&self) -> Result<windows::Win32::Foundation::HWND> {
        Ok(self.0)
    }
    fn GetAttribute(
        &self,
        _: *const windows_core::GUID,
    ) -> Result<windows::Win32::System::Variant::VARIANT> {
        Ok(Default::default())
    }
}

struct Active {
    runtime: Rc<Runtime>,
    sink: ITfTextLayoutSink,
    view: ITfContextView,
    draft: Rc<Draft>,
    candidates: Rc<Candidates>,
    id: u64,
}

fn active(manager: ITfThreadMgr, doc: ITfDocumentMgr, context: &ITfContext, client: u32) -> Active {
    let active = active_with(manager, doc, context, client, candidate_draft());
    let view = measured_view(10, &active.draft, Selection::default(), 96, 800, 600);
    active.candidates.set_test_view(Rc::new(view));
    active
}

/// A composition of `draft` between the two characters `XY`, without a candidate window.
fn active_with(
    manager: ITfThreadMgr,
    doc: ITfDocumentMgr,
    context: &ITfContext,
    client: u32,
    draft: Draft,
) -> Active {
    let engine = LocalPinyin::new(Base::from_tsv("你\tni\t100").unwrap());
    let offline = Refresh::start(
        std::env::temp_dir().join(format!("lingxi-tsf-runtime-tests-{}", std::process::id())),
        OfflineSettingsSnapshot {
            version: VERSION,
            generation: 1,
            revoked_before: 0,
            options: OfflineOptions::default(),
            resources: OfflineResources::default(),
        },
    )
    .unwrap();
    let owner = unsafe { GetForegroundWindow() };
    let window: windows::Win32::UI::TextServices::ITfContextOwner = ContextWindow(owner).into();
    let source: ITfSource = context.cast().unwrap();
    unsafe {
        source.AdviseSink(
            &windows::Win32::UI::TextServices::ITfContextOwner::IID,
            &window,
        )
    }
    .unwrap();
    let candidates = Rc::new(Candidates::begin_for_test(&manager, doc, owner).unwrap());
    let runtime = Runtime::new(manager, client, engine, offline, Rc::default());
    let view = unsafe { context.GetActiveView() }.unwrap();
    assert_eq!(unsafe { view.GetWnd() }.unwrap(), owner);
    let id = runtime.next_id();
    let alive = Rc::new(Cell::new(true));
    let sink: ITfTextLayoutSink = Layout {
        runtime: Rc::downgrade(&runtime),
        id,
        context_identity: context.as_raw() as usize,
        view_identity: view.as_raw() as usize,
        alive: alive.clone(),
        _object: crate::com::Object::new(),
    }
    .into();
    let source: ITfSource = context.cast().unwrap();
    let listener = unsafe { source.AdviseSink(&ITfTextLayoutSink::IID, &sink) }.unwrap();
    let draft = Rc::new(draft);
    let selected = Selection::default();
    let edit = context.clone();
    let init = runtime.clone();
    let draft_copy = draft.clone();
    let candidates_copy = candidates.clone();
    let view_copy = view.clone();
    write(context, client, move |cookie| {
        let start = unsafe { edit.GetStart(cookie)? };
        unsafe { start.SetText(cookie, 0, &[0x58, 0x59])? };
        let between = unsafe { edit.GetStart(cookie)? };
        let mut moved = 0;
        unsafe { between.ShiftEnd(cookie, 1, &mut moved, std::ptr::null())? };
        assert_eq!(moved, 1);
        set_caret(&edit, cookie, &between)?;
        let inline = Inline::start(&edit, cookie, &selection(&edit, cookie)?)?;
        inline.replace(
            cookie,
            &draft_copy
                .raw
                .iter()
                .map(|&unit| u16::from(unit))
                .collect::<Vec<_>>(),
        )?;
        inline.move_caret_to_end(&edit, cookie)?;
        init.current.replace(Some(Current {
            context: edit,
            view: view_copy,
            owner,
            inline,
            draft: draft_copy,
            selection: selected,
            safe_selection: selected,
            id,
            layout_alive: alive,
            candidates: candidates_copy,
            _layout: LayoutSubscription(source, listener),
        }));
        Ok(())
    });
    Active {
        runtime,
        sink,
        view,
        draft,
        candidates,
        id,
    }
}

#[test]
fn matching_layout_change_during_admission_revokes_busy_geometry_and_refuses_write() {
    let _foreground = crate::TEST_FOREGROUND.read().unwrap_or_else(|e| e.into_inner());
    with_document(|manager, doc, context, client| {
        let Active {
            runtime,
            sink,
            view,
            draft,
            candidates,
            id,
        } = active(manager, doc, &context, client);
        let epoch = runtime.epoch.get();
        let ticket = runtime.layout_ticket.get();
        assert!(runtime.finish_is_current(id, epoch, Some(10), ticket));
        let inline = runtime.current.borrow().as_ref().unwrap().inline.clone();
        let edit = context.clone();
        let check = runtime.clone();
        let published = candidates.clone();
        runtime.layout_busy.set(true);
        write(&context, client, move |cookie| {
            let did_write = inline.replace_if(cookie, &[0x4f60], || {
                // Deliver the notification after Inline obtained its write range.
                unsafe { sink.OnLayoutChange(&edit, TF_LC_CHANGE, &view).unwrap() };
                check.finish_is_current(id, epoch, Some(10), ticket)
            })?;
            if did_write || published.view().is_some() || !inline.matches_raw(cookie, &draft.raw)? {
                return Err(E_FAIL.into());
            }
            Ok(())
        });
        assert!(runtime.layout_busy.replace(false));
        assert_ne!(runtime.layout_ticket.get(), ticket);
        assert_eq!(runtime.epoch.get(), epoch);
        assert!(runtime.current.borrow().is_some());
        runtime.stop();
    });
}

#[test]
fn matching_view_destroy_cleans_exact_raw_without_redirecting_moved_caret() {
    let _foreground = crate::TEST_FOREGROUND.read().unwrap_or_else(|e| e.into_inner());
    with_document(|manager, doc, context, client| {
        let Active {
            runtime,
            sink,
            view,
            draft,
            candidates,
            ..
        } = active(manager, doc, &context, client);
        let inline = runtime.current.borrow().as_ref().unwrap().inline.clone();
        runtime.busy.set(true);
        let edit = context.clone();
        let late_view = view.clone();
        let old_inline = inline.clone();
        write(&context, client, move |cookie| {
            unsafe { sink.OnLayoutChange(&edit, TF_LC_DESTROY, &late_view)? };
            if !old_inline.matches_raw(cookie, &draft.raw)? {
                return Err(E_FAIL.into());
            }
            Ok(())
        });
        runtime.busy.set(false);
        assert!(runtime.current.borrow().is_none());
        assert!(candidates.view().is_none());
        assert!(runtime.retired.borrow().is_some());
        let ticket = runtime.layout_ticket.get();
        assert!(runtime.test(&context, Key::Letter(b'n')));
        assert!(!runtime.test(&context, Key::Number(1)));
        assert!(runtime.retired.borrow().is_some());
        assert_eq!(runtime.layout_ticket.get(), ticket);
        assert!(inline.is_live());
        // The replacement view's caret is now after the host suffix, not at
        // the old inline range between the two host characters.
        let edit = context.clone();
        write(&context, client, move |cookie| {
            set_caret(&edit, cookie, &unsafe { edit.GetEnd(cookie)? })
        });
        runtime.try_retired_cleanup();
        assert!(runtime.retired.borrow().is_none());
        let edit = context.clone();
        write(&context, client, move |cookie| unsafe {
            let caret = selection(&edit, cookie)?;
            assert!(caret.IsEmpty(cookie)?.as_bool());
            assert_eq!(
                caret.CompareStart(cookie, &edit.GetEnd(cookie)?, TF_ANCHOR_END)?,
                0
            );
            let next = Inline::start(&edit, cookie, &caret)?;
            next.replace(cookie, &[u16::from(b'n')])?;
            assert!(next.matches_raw(cookie, b"n")?);
            next.end(cookie)?;
            let range = edit.GetStart(cookie)?;
            let mut moved = 0;
            range.ShiftEnd(cookie, 8, &mut moved, std::ptr::null())?;
            let mut text = [0; 8];
            let mut len = 0;
            range.GetText(cookie, 0, &mut text, &mut len)?;
            assert_eq!(text.get(..len as usize), Some(&[0x58, 0x59, 0x6e][..]));
            Ok(())
        });
        runtime.stop();
    });
}

#[test]
fn punctuation_inside_a_segment_replaces_it_with_the_unfiltered_word() {
    let _foreground = crate::TEST_FOREGROUND.read().unwrap_or_else(|e| e.into_inner());
    for filtered in [&["同"][..], &[]] {
        with_document(move |manager, doc, context, client| {
            let mut draft = candidate_draft();
            draft.raw = b"ni;c".to_vec();
            draft.candidates = filtered.iter().map(|word| (*word).to_owned()).collect();
            draft.segment = Some(crate::l1::Segment {
                pinyin: b"ni".to_vec(),
                first: Some("你".to_owned()),
            });
            let Active { runtime, .. } = active_with(manager, doc, &context, client, draft);
            assert!(
                runtime.test(&context, Key::Punctuation(b',')),
                "{filtered:?}"
            );
            assert!(
                runtime.key(&context, Key::Punctuation(b',')),
                "{filtered:?}"
            );
            assert!(runtime.current.borrow().is_none());
            let edit = context.clone();
            write(&context, client, move |cookie| unsafe {
                let range = edit.GetStart(cookie)?;
                let mut moved = 0;
                range.ShiftEnd(cookie, 8, &mut moved, std::ptr::null())?;
                let mut text = [0; 8];
                let mut len = 0;
                range.GetText(cookie, 0, &mut text, &mut len)?;
                assert_eq!(String::from_utf16_lossy(&text[..len as usize]), "X你，Y");
                Ok(())
            });
            runtime.stop();
        });
    }
}

#[test]
fn scaled_caret_authorizes_numbers_clicks_and_paging_only_at_the_published_position() {
    use crate::candidate_layout::{pack_l1_rows, CellMeasure, Presentation};
    use crate::candidate_view::CandidateView;
    let rect = |left, top, right, bottom| RECT {
        left,
        top,
        right,
        bottom,
    };
    let host = rect(0, 0, 800, 600);
    let draft = Rc::new(candidate_draft());
    for (dpi, work, physical) in [
        (96, rect(0, 0, 600, 450), rect(75, 75, 76, 90)),
        (144, rect(0, 0, 1200, 900), rect(150, 150, 152, 180)),
        (192, rect(0, 0, 1600, 1200), rect(200, 200, 202, 240)),
    ] {
        let read = |x| {
            caret_anchor(rect(x, 100, x, 120), false, |caret| {
                crate::dpi::map_rect(caret, host, work).ok_or_else(|| E_FAIL.into())
            })
            .unwrap()
        };
        let rows = pack_l1_rows(
            &[0; 6].map(|_| CellMeasure {
                word_width: 40,
                ordinal_width: 10,
                height: 20,
            }),
            work.right,
            dpi,
            Presentation {
                vertical: false,
                max_width_dip: Some(398),
                header_height: 0,
            },
            2,
            10,
        )
        .unwrap();
        let rows = Rc::new(rows);
        let published = read(100);
        assert_eq!(published, physical);
        let view = CandidateView::new(
            7,
            draft.clone(),
            rows.clone(),
            Selection::default(),
            published,
            work,
        )
        .unwrap();
        let cell = view.layout.popup.cells[1].bounds;
        let hit = view.hit_test(cell.left, cell.top).unwrap();
        let select = |x| view.at_anchor(read(x)).then_some(&view);
        assert_eq!(
            Key::Number(2).candidate_target(select(100), Selection::default()),
            Some(1)
        );
        assert_eq!(
            select(100).and_then(|v| v.validate_hit(hit)),
            Some(CandidateHitAction::Select(1))
        );
        assert_eq!(
            select(100)
                .and_then(|v| v.navigate(Key::PageForward))
                .unwrap()
                .index,
            2
        );
        assert!(view
            .validate_hit(CandidateHit { view_id: 6, ..hit })
            .is_none());
        assert!(select(101).is_none());
        let expanded = Selection {
            expanded: true,
            ..Selection::default()
        };
        let expanded_view =
            CandidateView::new(8, draft.clone(), rows, expanded, published, work).unwrap();
        for (current, key, expected) in [
            (&view, Key::Expand, expanded),
            (&expanded_view, Key::Collapse, Selection::default()),
        ] {
            let chevron = current.chevron().unwrap();
            let hit = current.hit_test(chevron.left, chevron.top).unwrap();
            let authorize = |x| current.at_anchor(read(x)).then_some(current);
            assert_eq!(authorize(100).and_then(|v| v.navigate(key)), Some(expected));
            assert_eq!(
                authorize(100).and_then(|v| v.validate_hit(hit)),
                Some(CandidateHitAction::ToggleExpanded)
            );
            assert_eq!(authorize(101).and_then(|v| v.navigate(key)), None);
            assert_eq!(authorize(101).and_then(|v| v.validate_hit(hit)), None);
        }
    }
}

#[cfg(feature = "local-diagnostic")]
#[test]
fn diagnostic_distinguishes_clipped_caret_invalid_bounds_and_conversion_error() {
    let rect = RECT {
        right: 2,
        bottom: 5,
        ..Default::default()
    };
    crate::EVENTS.with_borrow_mut(Vec::clear);
    assert!(caret_anchor(rect, true, Ok).is_err());
    assert!(caret_anchor(RECT::default(), false, Ok).is_err());
    assert!(caret_anchor(rect, false, |_| Err(
        windows::Win32::Foundation::E_INVALIDARG.into()
    ))
    .is_err());
    crate::EVENTS.with_borrow(|events| {
        assert_eq!(
            events,
            &[
                "Anchor failed reason=clipped hr=80004005",
                "Anchor failed reason=invalid-rect hr=80004005",
                "Anchor failed reason=physical-rect hr=80070057",
            ]
        )
    });
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum HostCase {
    Click,
    Space,
    Number,
    Zero,
    Unknown,
    WrongProcess,
    WrongContext,
    Partial,
    Revoked,
    RevokeDuring,
    RevokeAfter,
    IdleRevoke,
    NarrowBeforeSend,
    Timeout,
    LostFocus,
}

#[test]
fn authorized_commit_once() {
    candidate_host(HostCase::Click);
}

#[test]
fn unknown_field_never_sends() {
    for case in [
        HostCase::Unknown,
        HostCase::WrongProcess,
        HostCase::WrongContext,
        HostCase::Partial,
        HostCase::Revoked,
    ] {
        candidate_host(case);
    }
}

#[test]
fn idle_revocation_retires_visible_supplements() {
    candidate_host(HostCase::IdleRevoke);
}

#[test]
fn changed_first_row_before_dispatch_never_sends() {
    candidate_host(HostCase::NarrowBeforeSend);
}

#[test]
fn revoked_publication_cannot_commit() {
    candidate_host(HostCase::RevokeAfter);
}

#[test]
fn late_reply_after_timeout_focus_loss_or_revocation_is_discarded() {
    for case in [
        HostCase::Timeout,
        HostCase::LostFocus,
        HostCase::RevokeDuring,
    ] {
        candidate_host(case);
    }
}

struct NativeHost(windows::Win32::Foundation::HMODULE);
impl Drop for NativeHost {
    fn drop(&mut self) {
        unsafe {
            windows::Win32::Foundation::FreeLibrary(self.0).unwrap();
        }
    }
}
impl NativeHost {
    fn load() -> Option<Self> {
        let path = std::env::var_os("LINGXI_TEST_CANDIDATE_HOST")?;
        Some(Self(unsafe {
            windows::Win32::System::LibraryLoader::LoadLibraryW(&windows_core::HSTRING::from(path))
                .unwrap()
        }))
    }
    fn symbol(&self, name: windows_core::PCSTR) -> unsafe extern "system" fn() -> isize {
        unsafe { windows::Win32::System::LibraryLoader::GetProcAddress(self.0, name).unwrap() }
    }
    fn document(&self, manager: &ITfThreadMgr, client: u32) -> (ITfDocumentMgr, ITfContext) {
        unsafe {
            use std::ffi::c_void;
            let make: unsafe extern "C" fn(
                *mut c_void,
                u32,
                *mut *mut c_void,
                *mut *mut c_void,
            ) -> windows_core::HRESULT =
                std::mem::transmute(self.symbol(windows_core::s!("make_document")));
            let (mut doc, mut context) = (std::ptr::null_mut(), std::ptr::null_mut());
            make(manager.as_raw(), client, &mut doc, &mut context)
                .ok()
                .unwrap();
            (ITfDocumentMgr::from_raw(doc), ITfContext::from_raw(context))
        }
    }
}
fn pump_candidate(hwnd: HWND) {
    use windows::Win32::UI::WindowsAndMessaging::*;
    let mut msg = MSG::default();
    unsafe {
        if PeekMessageW(&mut msg, Some(hwnd), 0, 0, PM_REMOVE).as_bool() {
            DispatchMessageW(&msg);
        }
    }
    std::thread::sleep(std::time::Duration::from_millis(3));
}
#[test]
fn supplement_keyboard_commit_once() {
    candidate_host(HostCase::Space);
    candidate_host(HostCase::Number);
    candidate_host(HostCase::Zero);
}
fn candidate_host(case: HostCase) {
    let _foreground = crate::TEST_FOREGROUND.read().unwrap_or_else(|e| e.into_inner());
    let denied = matches!(
        case,
        HostCase::Unknown
            | HostCase::Partial
            | HostCase::WrongContext
            | HostCase::WrongProcess
            | HostCase::Revoked
    );
    let revoke_after = case == HostCase::RevokeAfter;
    let during = matches!(
        case,
        HostCase::Timeout | HostCase::RevokeDuring | HostCase::LostFocus
    );
    use std::sync::{
        atomic::{AtomicUsize, Ordering},
        Arc,
    };
    let host = NativeHost::load();
    with_document(|manager, doc, context, client| {
        let (_doc, context) = host
            .as_ref()
            .map(|host| host.document(&manager, client))
            .unwrap_or((doc, context));
        let engine=LocalPinyin::new(Base::from_tsv(
            "你\tni\t999\n尼\tni\t100\n拟\tni\t90\n泥\tni\t80\n妮\tni\t70\n倪\tni\t60\n腻\tni\t50\n逆\tni\t40\n匿\tni\t30\n昵\tni\t20",
        ).unwrap());
        let mut offline = Refresh::start(
            std::env::temp_dir().join(format!("candidate-{}", std::process::id())),
            OfflineSettingsSnapshot {
                version: VERSION,
                generation: 1,
                revoked_before: 0,
                options: OfflineOptions {
                    l2_replacement_slots: if case == HostCase::Number { 1 } else { 2 },
                    ..Default::default()
                },
                resources: OfflineResources::default(),
            },
        )
        .unwrap();
        // This fixture has a single immutable snapshot. The live refresher's
        // try_lock can otherwise race the first key before its first wait.
        offline.stop();
        let runtime = Runtime::new(manager, client, engine, offline, Rc::default());
        let sink = crate::com::candidate_test_sink(runtime.clone());
        unsafe {
            sink.OnSetFocus(true).unwrap();
        }
        let owner = unsafe { GetForegroundWindow() };
        let _host_dpi = crate::dpi::ThreadDpi::of_window(owner).unwrap();
        let window: windows::Win32::UI::TextServices::ITfContextOwner = ContextWindow(owner).into();
        let source: ITfSource = context.cast().unwrap();
        unsafe {
            source.AdviseSink(
                &windows::Win32::UI::TextServices::ITfContextOwner::IID,
                &window,
            )
        }
        .unwrap();
        let sends = Arc::new(AtomicUsize::new(0));
        let counter = sends.clone();
        let revocation = Arc::new(system_l2::Revocation::default());
        if case == HostCase::Revoked {
            revocation.revoke();
        }
        let granted = if case == HostCase::WrongContext {
            let mut other = None;
            unsafe {
                _doc.CreateContext(
                    client,
                    0,
                    None::<&windows_core::IUnknown>,
                    &mut other,
                    &mut 0,
                )
                .unwrap();
            }
            other.unwrap()
        } else {
            context.clone()
        };
        let (release, wait) = std::sync::mpsc::channel::<()>();
        let wait = std::sync::Mutex::new(wait);
        if case != HostCase::Unknown {
            runtime.permit.replace(Some(Rc::new(system_l2::Permit {
                context: granted,
                owner,
                process: if case == HostCase::WrongProcess {
                    0
                } else {
                    std::process::id()
                },
                revision: 1,
                field: 0..if case == HostCase::Partial { 1 } else { 2 },
                revocation: revocation.clone(),
                provider: Arc::new(move |payload| {
                    counter.fetch_add(1, Ordering::SeqCst);
                    if during {
                        wait.lock()
                            .unwrap()
                            .recv_timeout(std::time::Duration::from_secs(5))
                            .ok()?;
                    }
                    assert_eq!(payload.normalized_pinyin, "ni");
                    assert!(payload.context.is_none());
                    Some(ai::l2_contract::L2ProviderResponse {
                        words: ["匿", "昵"]
                            .into_iter()
                            .enumerate()
                            .map(|(index, text)| ai::l2_contract::L2ProviderWord {
                                text: text.into(),
                                pinyin: "ni".into(),
                                model_confidence_bps: 9700 - index as u16 * 100,
                                evidence: None,
                            })
                            .collect(),
                        associations: vec![],
                        sentence_candidate: None,
                        decision: None,
                    })
                }),
            })));
        }
        let mut commits = 0;
        let press = |code| unsafe {
            let key = WPARAM(code);
            let flags = windows::Win32::Foundation::LPARAM(0);
            assert!(
                sink.OnTestKeyDown(&context, key, flags).unwrap().as_bool(),
                "test key {code}"
            );
            let accepted = sink.OnKeyDown(&context, key, flags).unwrap().as_bool();
            assert!(
                accepted,
                "key {code}, owner still foreground: {}",
                GetForegroundWindow() == owner
            );
        };
        for key in b"NI" {
            press(*key as usize);
        }
        let current = || {
            runtime
                .current
                .borrow()
                .as_ref()
                .unwrap()
                .candidates
                .view()
                .expect("visible TSF candidates")
        };
        assert!(current().supplements.is_none());
        assert!(!current().draft.candidates.is_empty());
        let start = std::time::Instant::now();
        let hwnd = runtime
            .current
            .borrow()
            .as_ref()
            .unwrap()
            .candidates
            .window();
        if case == HostCase::NarrowBeforeSend {
            let original = current().active_numbers.len();
            assert!(original > 2);
            let candidates = runtime
                .current
                .borrow()
                .as_ref()
                .unwrap()
                .candidates
                .clone();
            candidates.test_work_width.set(Some(180));
            std::thread::sleep(std::time::Duration::from_millis(
                ai::SchedulerConfig::default().l2_cloud_debounce_ms() + 30,
            ));
            for _ in 0..50 {
                pump_candidate(hwnd);
            }
            let narrow = current();
            eprintln!(
                "first row {original} -> {}, sends={}",
                narrow.active_numbers.len(),
                sends.load(Ordering::SeqCst)
            );
            assert!(narrow.active_numbers.len() < original);
            assert!(narrow.supplements.is_none());
            assert_eq!(sends.load(Ordering::SeqCst), 0);
            runtime.stop();
            return;
        }
        while start.elapsed().as_millis() < if denied { 250 } else { 2000 }
            && current().supplements.is_none()
        {
            pump_candidate(hwnd);
            if during && sends.load(Ordering::SeqCst) > 0 {
                break;
            }
        }
        eprintln!("{case:?} sends={}", sends.load(Ordering::SeqCst));
        if denied {
            assert_eq!(sends.load(Ordering::SeqCst), 0);
            assert!(current().supplements.is_none());
            assert_eq!(current().draft.candidates[0], "你");
            press(0x20);
            assert!(runtime.current.borrow().is_none());
            runtime.stop();
            return;
        }
        assert_eq!(sends.load(Ordering::SeqCst), 1);
        if during {
            match case {
                HostCase::Timeout => runtime
                    .request
                    .borrow_mut()
                    .as_mut()
                    .unwrap()
                    .expire_for_test(),
                HostCase::LostFocus => unsafe { sink.OnSetFocus(false).unwrap() },
                _ => revocation.revoke(),
            }
            release.send(()).unwrap();
            if case == HostCase::LostFocus {
                assert!(runtime.current.borrow().is_none());
            } else {
                for _ in 0..20 {
                    pump_candidate(hwnd);
                }
                assert!(current().supplements.is_none());
                assert_eq!(current().draft.candidates[0], "你");
            }
            runtime.stop();
            return;
        }
        let view = current();
        let cell = view
            .supplements
            .as_ref()
            .expect("authorized Scheduler publication")
            .layout
            .cells[0]
            .bounds;
        let hit = view.hit_test(cell.left, cell.top).unwrap();
        let id = runtime.current.borrow().as_ref().unwrap().id;
        if case == HostCase::IdleRevoke {
            let title = || {
                let mut name = [0; 512];
                let len = unsafe {
                    windows::Win32::UI::WindowsAndMessaging::GetWindowTextW(hwnd, &mut name)
                };
                String::from_utf16_lossy(&name[..len as usize])
            };
            let idle_ticket = runtime.layout_ticket.get();
            for _ in 0..20 {
                pump_candidate(hwnd);
            }
            assert_eq!(runtime.layout_ticket.get(), idle_ticket, "idle reflow loop");
            assert!(title().contains('✦'));
            let revoke = revocation.clone();
            std::thread::spawn(move || revoke.revoke()).join().unwrap();
            for _ in 0..100 {
                pump_candidate(hwnd);
            }
            let retired = current();
            assert!(retired.supplements.is_none(), "idle grant still published");
            assert!(retired.validate_hit(hit).is_none());
            assert!(!title().contains('✦') && title().contains('你'));
            assert_ne!(runtime.layout_ticket.get(), idle_ticket);
            assert_eq!(sends.load(Ordering::SeqCst), 1);
            runtime.stop();
            return;
        }
        if revoke_after {
            revocation.revoke();
        }
        if case == HostCase::Space {
            for _ in 0..view.active_numbers.len() {
                press(0x27);
            }
            let selected = current();
            assert_eq!(selected.selected_index(), view.active_numbers.len());
            assert_eq!(
                selected.selection.supplement,
                view.supplement_number(view.active_numbers.len() + 1)
            );
            press(0x28);
            assert!(current().selection.expanded && current().supplements.is_none());
            assert_eq!(current().selection.index, view.active_numbers.end - 1);
            press(0x26);
            assert!(!current().selection.expanded);
            assert!(current().validate_hit(hit).is_none());
            assert_ne!(
                current().supplement_number(view.active_numbers.len() + 1),
                selected.selection.supplement
            );
            press(0x27);
            assert_eq!(current().selected_index(), view.active_numbers.len());
            assert_eq!(sends.load(Ordering::SeqCst), 1);
            press(0x20);
        } else if case == HostCase::Number {
            assert!(view
                .supplement_number(view.active_numbers.len() + 2)
                .is_none());
            press(0x30 + view.active_numbers.len() + 1);
        } else if case == HostCase::Zero {
            assert_eq!(
                view.active_numbers.len(),
                8,
                "native zero key requires eight visible L1 cells"
            );
            assert!(
                view.supplement_number(10).is_some(),
                "native tenth candidate unavailable"
            );
            eprintln!("native zero key 0x30 selects item 10");
            press(0x30);
        } else if let Some(host) = host.as_ref() {
            unsafe {
                let select: unsafe extern "C" fn(HWND, i32, i32) -> BOOL =
                    std::mem::transmute(host.symbol(windows_core::s!("select_cell")));
                assert!(select(hwnd, cell.left + 1, cell.top + 1).as_bool());
            }
        } else {
            unsafe {
                use windows::Win32::UI::WindowsAndMessaging::*;
                let point = windows::Win32::Foundation::LPARAM(
                    ((cell.top + 1) << 16 | (cell.left + 1)) as isize,
                );
                SendMessageW(hwnd, WM_LBUTTONDOWN, None, Some(point));
                SendMessageW(hwnd, WM_LBUTTONUP, None, Some(point));
            }
        }
        let start = std::time::Instant::now();
        while runtime.current.borrow().is_some() && start.elapsed().as_millis() < 500 {
            pump_candidate(hwnd);
        }
        if runtime.current.borrow().is_none() {
            commits += 1;
        }
        runtime.popup_command(id, PopupCommand::Hit(hit));
        if revoke_after {
            assert_eq!(commits, 0);
            runtime.refresh_layout(&context, runtime.epoch.get());
            assert!(current().supplements.is_none());
            assert!(!current().draft.candidates.is_empty());
            runtime.stop();
            return;
        }
        assert_eq!(commits, 1);
        let edit = context.clone();
        let verify = host
            .as_ref()
            .map(|h| h.symbol(windows_core::s!("verify_buffer")));
        let expected = if case == HostCase::Zero { "昵" } else { "匿" };
        let buffer = Rc::new(RefCell::new(String::new()));
        let captured = buffer.clone();
        write(&context, client, move |cookie| unsafe {
            if let Some(verify) = verify {
                let check: unsafe extern "C" fn(*mut std::ffi::c_void, u32, u16) -> BOOL =
                    std::mem::transmute(verify);
                check(
                    edit.as_raw(),
                    cookie,
                    expected.encode_utf16().next().unwrap(),
                )
                .ok()?;
            }
            let range = edit.GetStart(cookie)?;
            let mut moved = 0;
            range.ShiftEnd(cookie, 32, &mut moved, std::ptr::null())?;
            let mut text = [0; 32];
            let mut len = 0;
            range.GetText(cookie, 0, &mut text, &mut len)?;
            captured.replace(String::from_utf16_lossy(&text[..len as usize]));
            Ok(())
        });
        assert_eq!(buffer.borrow().as_str(), expected);
        eprintln!("{case:?} commits={commits} UTF-16 units=1");
    });
    if host.is_some() {
        eprintln!("native host verified {case:?}");
    }
}
