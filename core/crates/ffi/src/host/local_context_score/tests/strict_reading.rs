//! Strict local dictionary evidence is separate from model-vocabulary OOV handling.
use super::*;

const DICTIONARY: &str = "你\tni\t100\n泥\tni\t20\n尼\tni\t10\n好\thao\t100\n号\thao\t90\n豪\thao\t80\n浩\thao\t70\n耗\thao\t60\n";

fn mixed_reading_fixture() -> Fixture {
    let mut f = Fixture::with_dictionary(0, "nihao", DICTIONARY);
    let rows = [
        "你好", "好龘", "你号", "你豪", "你浩", "你耗", "泥好", "泥号", "泥豪", "泥浩", "泥耗",
        "尼好", "尼号",
    ]
    .map(|text| (text, 5, engine::CandidateKind::Sentence));
    f.candidates(&rows);
    f
}

#[test]
fn mixed_known_mismatch_and_unknown_reading_is_removed_before_top_twelve() {
    let mut f = mixed_reading_fixture();
    let scores = f.request();
    let local = f
        .inner()
        .l2_input
        .as_ref()
        .unwrap()
        .local_context
        .as_ref()
        .unwrap();
    assert_eq!(
        local
            .preview
            .iter()
            .map(|(index, _)| *index)
            .collect::<Vec<_>>(),
        vec![0, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]
    );
    assert_eq!(f.deliver(&scores).0, LxStatus::Ok);
    let inner = f.inner();
    assert_eq!(
        inner
            .l2_promotion_readiness(inner.generation)
            .unwrap()
            .target,
        Some(l2_promotion::SlotTarget::L1 { base_index: 2 })
    );
}

#[test]
fn mixed_unknown_original_first_refuses_the_entire_native_path() {
    let mut f = mixed_reading_fixture();
    f.candidates(&[
        ("好龘", 5, engine::CandidateKind::Sentence),
        ("你好", 5, engine::CandidateKind::Sentence),
        ("你号", 5, engine::CandidateKind::Sentence),
    ]);
    let scores = f.request();
    assert_eq!(f.deliver(&scores).0, LxStatus::StaleResult);
    assert!(!f.inner().promotion_pending());
}

#[test]
fn native_accepts_positive_whole_word_without_single_character_entries() {
    let mut f = Fixture::with_dictionary(0, "nihao", "你好\tni hao\t100\n泥好\tni hao\t10\n");
    f.candidates(&[
        ("你好", 5, engine::CandidateKind::Sentence),
        ("泥好", 5, engine::CandidateKind::Sentence),
    ]);
    let scores = f.request();
    assert_eq!(f.deliver(&scores).0, LxStatus::Ok);
    let inner = f.inner();
    assert_eq!(
        inner
            .l2_promotion_readiness(inner.generation)
            .unwrap()
            .target,
        Some(l2_promotion::SlotTarget::L1 { base_index: 1 })
    );
}
