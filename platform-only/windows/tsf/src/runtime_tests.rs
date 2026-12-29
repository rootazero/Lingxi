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
        _: *mut windows::Win32::Foundation::RECT,
        _: *mut windows_core::BOOL,
    ) -> Result<()> {
        Err(windows::Win32::Foundation::E_NOTIMPL.into())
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
