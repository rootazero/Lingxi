use super::*;
use crate::edit_session_tests::with_document;
use crate::keys_tests::{candidate_draft, measured_view};
use engine::Base;
use lingxi_windows_offline_settings::{OfflineResources, OfflineSettingsSnapshot, VERSION};
use windows::Win32::UI::{TextServices::ITfDocumentMgr, WindowsAndMessaging::GetForegroundWindow};

fn write(context: &ITfContext, client: u32, edit: impl FnOnce(u32) -> Result<()> + 'static) {
    let result = Rc::new(Cell::new(None));
    let capture = result.clone();
    request_write(context, client, 0, move |cookie, _| {
        capture.set(Some(edit(cookie)));
        Ok(())
    });
    result.take().expect("real TSF write callback").unwrap();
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
    let candidates = Rc::new(Candidates::begin_for_test(&manager, doc, owner).unwrap());
    let runtime = Runtime::new(manager, client, engine, offline);
    let view = unsafe { context.GetActiveView() }.unwrap();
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
    let draft = Rc::new(candidate_draft());
    let selected = Selection::default();
    candidates.set_test_view(Rc::new(measured_view(10, &draft, selected, 96, 800, 600)));
    let edit = context.clone();
    let init = runtime.clone();
    let draft_copy = draft.clone();
    let candidates_copy = candidates.clone();
    let view_copy = view.clone();
    write(context, client, move |cookie| {
        let start = unsafe { edit.GetStart(cookie)? };
        unsafe { start.SetText(cookie, 0, &[0x58])? };
        set_caret(&edit, cookie, &start)?;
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
fn matching_view_destroy_retires_current_and_recovers_exact_raw_in_same_context() {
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
        // The same original context can acquire a new write lock. Cleanup must
        // remove only the retired composition, leaving the host's prefix intact.
        runtime.try_retired_cleanup();
        assert!(runtime.retired.borrow().is_none());
        let edit = context.clone();
        write(&context, client, move |cookie| unsafe {
            let range = edit.GetStart(cookie)?;
            let mut moved = 0;
            range.ShiftEnd(cookie, 8, &mut moved, std::ptr::null())?;
            let mut text = [0; 8];
            let mut len = 0;
            range.GetText(cookie, 0, &mut text, &mut len)?;
            if text.get(..len as usize) != Some(&[0x58]) {
                return Err(E_FAIL.into());
            }
            let next = Inline::start(&edit, cookie, &selection(&edit, cookie)?)?;
            next.replace(cookie, &[u16::from(b'n')])?;
            if !next.matches_raw(cookie, b"n")? {
                return Err(E_FAIL.into());
            }
            next.end(cookie)
        });
        runtime.stop();
    });
}
