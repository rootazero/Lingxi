//! Adding the first calendar date must not invent age for undated expression uses.
#![allow(clippy::unwrap_used)]
use engine::{PersonalExpression, syllable_id};
use learning::expressions::Expressions;

#[test]
fn first_calendar_day_preserves_undated_expression_order() {
    let reading = ["jia", "yi"].map(|name| syllable_id(name).unwrap());
    let mut expressions = Expressions::default();
    for (text, uses, last_tick) in [("甲乙", 4, 0), ("甲丙", 1, 1000)] {
        assert!(expressions.insert(PersonalExpression {
            text: text.into(),
            syllables: reading.to_vec(),
            uses,
            last_tick,
        }));
    }
    assert_eq!(expressions.query(&reading)[0].text, "甲乙");
    expressions.set_day(0, 1000);
    assert_eq!(expressions.query(&reading)[0].text, "甲乙");
}
