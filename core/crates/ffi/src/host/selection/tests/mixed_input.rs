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

fn emoji_host() -> (*mut LxHost, LearnLog) {
    let (host, _) = setup();
    let english = format!(
        "{}\nwo\two\t9000\tmeasured\ttest\tenglish",
        engine::ENGLISH_RESOURCE_HEADER
    );
    let emoji = format!("{}\n我\t📱", engine::EMOJI_RESOURCE_HEADER);
    let base = engine::Base::from_tsv(engine::testkit::SAMPLE_TSV)
        .unwrap()
        .with_english(engine::EnglishIndex::from_bytes(english.as_bytes()).unwrap())
        .with_emoji(engine::EmojiIndex::parse(&emoji).unwrap());
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let config = engine::EngineConfig {
        max_candidates: 3,
        ..engine::EngineConfig::default()
    };
    inner.engine = engine::Engine::new(base, config).with_learner(Box::new(learner));
    inner.invalidate_candidates();
    for key in b"wo" {
        inner
            .handle_key(engine::KeyEvent::Char(*key), false)
            .unwrap();
    }
    let all = inner.engine.candidates(0, usize::MAX);
    assert_eq!(all[0].kind, engine::CandidateKind::Char);
    let emoji_index = all
        .iter()
        .position(|candidate| candidate.kind == engine::CandidateKind::Emoji);
    assert_eq!(emoji_index, Some(all.len().min(2)));
    (host, log)
}

fn install_l1(host: *mut LxHost, base: u32) -> (LxAiIdentity, Vec<u8>) {
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let id = identity(inner);
    inner.ai.set_last_identity(id);
    let payload = wire();
    let selection = crate::ai_wire::decode_selection_event(&event(id, &payload), &payload).unwrap();
    inner.install_trusted_for_test(selection, TrustedTargetKind::L1(base));
    (id, payload)
}

#[test]
fn trusted_emoji_selection_commits_emoji_without_learning_words() {
    let (host, log) = emoji_host();
    let (id, payload) = install_l1(host, 2);
    let mut frame = core::mem::MaybeUninit::<LxFrame>::uninit();
    assert_eq!(
        unsafe { lx_host_select_candidate_v2(host, &event(id, &payload), frame.as_mut_ptr()) },
        LxStatus::Ok
    );
    let frame = unsafe { frame.assume_init() };
    let committed =
        unsafe { core::slice::from_raw_parts(frame.commit.ptr, frame.commit.len as usize) };
    assert_eq!(committed, "📱".as_bytes());
    // Emoji may reach the learner only as an unlearnable Raw segment: no syllables,
    // no Static/User/English word identity and no joined word.
    for commit in log.commits() {
        assert_eq!(commit.joined, None);
        assert!(commit.segments.iter().all(|segment| {
            segment.source == engine::SegmentSource::Raw && segment.syllables.is_empty()
        }));
    }
    unsafe { lx_host_destroy(host) };
}

#[test]
fn old_emoji_selection_is_rejected_after_input_change() {
    let (host, _) = emoji_host();
    let (id, payload) = install_l1(host, 2);
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    inner
        .handle_key(engine::KeyEvent::Char(b'l'), false)
        .unwrap();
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
