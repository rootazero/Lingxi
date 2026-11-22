use crate::candidate::candidate_line;
use crate::keys::Draft;

#[test]
fn candidate_strip_uses_one_based_labels_and_marks_the_exact_highlight() {
    let draft = Draft {
        raw: b"nihao".to_vec(),
        candidates: vec!["你好".into(), "拟好".into()],
        highlighted: 1,
    };
    assert_eq!(candidate_line(&draft), "1. 你好     ›2. 拟好");
}
