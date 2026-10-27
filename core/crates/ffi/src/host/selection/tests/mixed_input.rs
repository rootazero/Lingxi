//! Freshness for the real English L1 target, through the versioned C selection ABI.
use super::*;

fn english_host() -> *mut LxHost {
    let (host, _) = setup();
    let resource = format!(
        "{}\napp\tapp\t9000\tmeasured\ttest\tenglish",
        engine::ENGLISH_RESOURCE_HEADER
    );
    let base = engine::Base::from_tsv(engine::testkit::SAMPLE_TSV)
        .unwrap()
        .with_english(engine::EnglishIndex::from_bytes(resource.as_bytes()).unwrap());
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    inner.engine = engine::Engine::new(base, engine::EngineConfig::default());
    inner.invalidate_candidates();
    for key in b"app" {
        inner
            .handle_key(engine::KeyEvent::Char(*key), false)
            .unwrap();
    }
    assert_eq!(
        inner.engine.candidates(0, 1)[0].kind,
        engine::CandidateKind::English
    );
    host
}

#[test]
fn trusted_english_selection_commits_current_text() {
    let host = english_host();
    let (id, payload) = install(host, false);
    let mut frame = core::mem::MaybeUninit::<LxFrame>::uninit();
    assert_eq!(
        unsafe { lx_host_select_candidate_v2(host, &event(id, &payload), frame.as_mut_ptr()) },
        LxStatus::Ok
    );
    let frame = unsafe { frame.assume_init() };
    let committed =
        unsafe { core::slice::from_raw_parts(frame.commit.ptr, frame.commit.len as usize) };
    assert_eq!(committed, b"app");
    unsafe { lx_host_destroy(host) };
}

#[test]
fn old_english_selection_is_rejected_after_input_or_scheme_change() {
    for scheme_change in [false, true] {
        let host = english_host();
        let (id, payload) = install(host, false);
        if scheme_change {
            assert_eq!(
                unsafe { crate::host::lx_host_set_scheme(host, 1) },
                LxStatus::Ok
            );
        } else {
            let inner = unsafe { &mut *host.cast::<LxHostInner>() };
            inner
                .handle_key(engine::KeyEvent::Char(b'a'), false)
                .unwrap();
        }
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        let before = inner.engine.candidates(0, usize::MAX);
        let mut frame = core::mem::MaybeUninit::<LxFrame>::uninit();
        assert_eq!(
            unsafe { lx_host_select_candidate_v2(host, &event(id, &payload), frame.as_mut_ptr()) },
            LxStatus::StaleResult
        );
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        assert_eq!(inner.engine.candidates(0, usize::MAX), before);
        unsafe { lx_host_destroy(host) };
    }
}
