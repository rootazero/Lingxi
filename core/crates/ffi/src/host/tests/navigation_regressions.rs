//! T3 最终修复：捕获绕过 FFI cache 的真实候选评分，以及 exact tail 被回拉。
use super::*;
use crate::abi::{LX_EV_ESCAPE, LX_EV_RESET, LX_EV_SPACE};
use std::cell::Cell;
use std::rc::Rc;

unsafe fn assert_display_metadata(host: *mut LxHost, frame: *const LxFrame) {
    let inner = unsafe { &*host.cast::<LxHostInner>() };
    // 仅测试 oracle 调用 frame；生产 nav 不得以此构造展示字段。
    let expected = inner.engine.frame();
    let frame = unsafe { &*frame };
    let actual = if frame.preedit_count == 0 {
        Vec::new()
    } else {
        unsafe { slice::from_raw_parts(frame.preedit_ptr, frame.preedit_count as usize) }
            .iter()
            .map(|segment| {
                let bytes =
                    unsafe { slice::from_raw_parts(segment.text.ptr, segment.text.len as usize) };
                (String::from_utf8(bytes.to_vec()).unwrap(), segment.kind)
            })
            .collect::<Vec<_>>()
    };
    let expected_preedit = expected
        .preedit
        .iter()
        .map(|segment| {
            let kind = match segment.kind {
                engine::PreeditKind::Committed => crate::abi::LX_PREEDIT_KIND_COMMITTED,
                engine::PreeditKind::Pending => crate::abi::LX_PREEDIT_KIND_PENDING,
                engine::PreeditKind::Raw => crate::abi::LX_PREEDIT_KIND_RAW,
            };
            (segment.text.clone(), kind)
        })
        .collect::<Vec<_>>();
    assert_eq!(actual, expected_preedit);
    assert_eq!(frame.truncated, u32::from(expected.truncated));
    assert_eq!(frame.persist_hint, u32::from(expected.persist_hint));
    assert_eq!(frame.commit.len, 0);
}

#[test]
fn display_metadata_survives_navigation_maintenance_and_reset() {
    let (_dir, dict) = sample_dict();
    let host = unsafe { create_host(&config(&dict, None)) };
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let mut cfg = EngineConfig::new(InputScheme::QuanPin);
    cfg.max_keys = 3;
    inner.engine =
        Engine::new(Base::open(&dict).unwrap(), cfg).with_learner(Box::new(engine::NoLearner));
    unsafe { feed(host, "hao") };
    let committed = unsafe { process(host, &event(LX_EV_SPACE, 0)) };
    assert!(unsafe { (*committed).commit.len } > 0);
    let remembered = unsafe { (*host.cast::<LxHostInner>()).engine.last_commit().cloned() };
    assert!(remembered.is_some());
    for keys in ["", "haoa", "z"] {
        if !keys.is_empty() {
            unsafe { feed(host, keys) };
        }
        let refresh = unsafe { process(host, &event(LX_EV_MOVE_SELECTION, 0)) };
        unsafe { assert_display_metadata(host, refresh) };
        if keys == "haoa" {
            assert_eq!(unsafe { (*refresh).truncated }, 1);
        }
        let maintained = unsafe { maintain_impl(host, 0) }.unwrap();
        unsafe { assert_display_metadata(host, maintained) };
        assert_eq!(unsafe { lx_host_persist(host) }, LxStatus::Ok);
        let refreshed = unsafe { process(host, &event(LX_EV_MOVE_SELECTION, 0)) };
        unsafe { assert_display_metadata(host, refreshed) };
        let escaped = unsafe { process(host, &event(LX_EV_ESCAPE, 0)) };
        unsafe { assert_display_metadata(host, escaped) };
        assert_eq!(
            unsafe { (*host.cast::<LxHostInner>()).engine.last_commit() },
            remembered.as_ref()
        );
    }
    // Reset 清组成与 last_commit，refresh 不能复活旧 preedit/truncated/commit。
    unsafe { feed(host, "hao") };
    unsafe { process(host, &event(LX_EV_SPACE, 0)) };
    unsafe { process(host, &event(LX_EV_RESET, 0)) };
    let refreshed = unsafe { process(host, &event(LX_EV_MOVE_SELECTION, 0)) };
    unsafe { assert_display_metadata(host, refreshed) };
    assert!(unsafe { (*host.cast::<LxHostInner>()).engine.last_commit().is_none() });
    assert_eq!(unsafe { (*refreshed).persist_hint }, 1);
    assert_eq!(unsafe { lx_host_persist(host) }, LxStatus::Ok);
    let refreshed = unsafe { process(host, &event(LX_EV_MOVE_SELECTION, 0)) };
    unsafe { assert_display_metadata(host, refreshed) };
    assert_eq!(unsafe { (*refreshed).persist_hint }, 0);
    unsafe { lx_host_destroy(host) };
}

struct RecallProbe(Rc<Cell<usize>>);

impl engine::Learner for RecallProbe {
    fn user_words(&self) -> Option<&dyn engine::UserLexicon> {
        None
    }
    fn user_words_epoch(&self) -> u32 {
        0
    }
    fn weight(&self, _text: &str) -> f32 {
        0.0
    }
    fn personal_expressions(&self, _syllables: &[u16]) -> Vec<engine::learner::PersonalExpression> {
        self.0.set(self.0.get() + 1);
        Vec::new()
    }
    fn personal_log_prob(&self, _context: &[&str], _word: &str) -> Option<(f32, f32)> {
        None
    }
    fn on_commit(&mut self, _commit: &engine::Commit) {}
    fn persist_hint(&self) -> bool {
        false
    }
}

#[test]
fn warm_navigation_and_refresh_never_rematerialize_engine_candidates() {
    for (kind, delta) in [
        (LX_EV_MOVE_SELECTION, 0),
        (LX_EV_MOVE_SELECTION, 1),
        (LX_EV_MOVE_PAGE, 1),
    ] {
        let (_dir, dict) = sample_dict();
        let host = unsafe { create_host(&config(&dict, None)) };
        let recalls = Rc::new(Cell::new(0));
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        inner.engine = Engine::new(
            Base::open(&dict).unwrap(),
            EngineConfig::new(InputScheme::QuanPin),
        )
        .with_learner(Box::new(RecallProbe(recalls.clone())));
        inner.page_size = 1;
        unsafe { feed(host, "hao") };
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        // 正向校验探针确实能看到全表物化，而不是只检查 ensure_candidates 的计数。
        recalls.set(0);
        assert!(inner.engine.candidates(0, usize::MAX).len() > 1);
        assert!(recalls.get() > 0);
        recalls.set(0);
        let count = inner.candidate_materialization_count;
        let generation = inner.generation;
        let frame = unsafe {
            process(
                host,
                &LxEvent {
                    arg1: delta,
                    ..event(kind, 0)
                },
            )
        };
        assert_eq!(unsafe { (*frame).commit.len }, 0);
        assert_eq!(
            unsafe { (*frame).generation },
            generation + u64::from(delta != 0)
        );
        let inner = unsafe { &*host.cast::<LxHostInner>() };
        assert_eq!(inner.candidate_materialization_count, count);
        assert_eq!(
            recalls.get(),
            0,
            "warm kind={kind}, delta={delta} 不得绕过 cache 重算候选"
        );
        unsafe { lx_host_destroy(host) };
    }
}

#[test]
fn move_selection_preserves_exact_tail_start() {
    let (_dir, dict) = sample_dict();
    let host = unsafe { create_host(&config(&dict, None)) };
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    inner.page_size = 45;
    inner.candidate_override = Some(owned_candidates(100));
    inner.window_start = 90;
    inner.highlight = 95;
    inner.publish().unwrap();
    let generation = inner.generation;
    let frame = unsafe {
        process(
            host,
            &LxEvent {
                arg1: 1,
                ..event(LX_EV_MOVE_SELECTION, 0)
            },
        )
    };
    let frame = unsafe { &*frame };
    assert_eq!(
        (frame.window_start, frame.highlight, frame.candidate_count),
        (90, 96, 10)
    );
    assert_eq!(frame.generation, generation + 1);
    assert_eq!(frame.has_more, 0);
    // 窗内反向/边界 no-op 不重排；非页对齐的合法 start 同样保持。
    for (start, high, delta, want_start, want_high) in [
        (90, 96, -1i16, 90, 95),
        (90, 99, 1, 90, 99),
        (57, 60, 1, 57, 61),
        (90, 90, -1, 89, 89),
        (10, 54, 1, 11, 55),
    ] {
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        inner.window_start = start;
        inner.highlight = high;
        let generation = inner.generation;
        let frame = unsafe {
            process(
                host,
                &LxEvent {
                    arg1: i64::from(delta) as u64,
                    ..event(LX_EV_MOVE_SELECTION, 0)
                },
            )
        };
        let frame = unsafe { &*frame };
        assert_eq!(
            (frame.window_start, frame.highlight),
            (want_start, want_high)
        );
        assert_eq!(frame.generation, generation + u64::from(high != want_high));
        assert!(
            frame.highlight >= frame.window_start
                && frame.highlight < frame.window_start + frame.candidate_count
        );
    }
    unsafe { lx_host_destroy(host) };
}

#[test]
fn move_page_preserves_exact_tail_and_configured_step() {
    let (_dir, dict) = sample_dict();
    let host = unsafe { create_host(&config(&dict, None)) };
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    inner.page_size = 45;
    inner.candidate_override = Some(owned_candidates(100));
    inner.window_start = 90;
    inner.highlight = 96;
    inner.publish().unwrap();
    let generation = inner.generation;
    let same = unsafe { process(host, &event(LX_EV_MOVE_PAGE, 0)) };
    assert_eq!(
        unsafe { ((*same).window_start, (*same).highlight, (*same).generation) },
        (90, 96, generation)
    );
    for (delta, start, highlight, count) in [
        (-1i16, 45, 45, 45),
        (1, 90, 90, 10),
        (1, 99, 99, 1),
        (1, 99, 99, 1),
        (i16::MIN, 0, 0, 45),
    ] {
        let frame = unsafe {
            process(
                host,
                &LxEvent {
                    arg1: i64::from(delta) as u64,
                    ..event(LX_EV_MOVE_PAGE, 0)
                },
            )
        };
        let frame = unsafe { &*frame };
        assert_eq!(
            (frame.window_start, frame.highlight, frame.candidate_count),
            (start, highlight, count)
        );
    }
    unsafe { lx_host_destroy(host) };
}
