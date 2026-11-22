use crate::transaction::{Admission, Attempt, Completion, Receipt};

#[test]
fn readwrite_rejection_releases_current_key_only_without_write() {
    let mut attempt = Attempt::new(4);
    assert_eq!(attempt.enter_write(5), Admission::Stale);
    assert_eq!(attempt.finish(), Completion::Forward);
}

#[test]
fn successful_write_is_never_reissued_even_if_closing_fails() {
    let mut attempt = Attempt::new(4);
    assert_eq!(attempt.enter_write(4), Admission::Write);
    assert_eq!(attempt.enter_write(4), Admission::AlreadyEntered);
    attempt.record(Receipt::Applied);
    assert_eq!(attempt.finish(), Completion::Consume);
}

#[test]
fn explicit_no_write_forwards_but_uncertain_result_does_not() {
    let mut confirmed = Attempt::new(4);
    assert_eq!(confirmed.enter_write(4), Admission::Write);
    confirmed.record(Receipt::Untouched);
    assert_eq!(confirmed.finish(), Completion::Forward);

    let mut uncertain = Attempt::new(4);
    assert_eq!(uncertain.enter_write(4), Admission::Write);
    assert_eq!(uncertain.finish(), Completion::ConsumeAndInvalidate);
}
