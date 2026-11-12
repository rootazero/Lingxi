#![allow(clippy::unwrap_used, clippy::expect_used)]

use engine::utilities::{
    DateTimeSnapshot, ToolKind, UtilityConfig, UtilityContext, UtilityEvent, UtilitySession,
    evaluate, numeral_candidates,
};
use engine::{Base, Engine, EngineConfig, InputScheme};

#[test]
fn calculation_result_respects_integer_digit_limit() {
    assert!(evaluate("v9999999999999999+1").is_err());
    assert!(evaluate("v-9999999999999999*2").is_err());
    assert_eq!(
        evaluate("v9999999999999999+0").unwrap().text,
        "9999999999999999"
    );
}

fn engine() -> Engine {
    Engine::new(
        Base::from_dictionary(engine::testkit::user_dictionary(&[("你", "ni")])),
        EngineConfig::new(InputScheme::QuanPin),
    )
}

fn context(target_token: u64) -> UtilityContext {
    UtilityContext {
        now_ms: 1,
        target_token,
        secure: false,
    }
}

fn dates(engine: &mut Engine, session: &mut UtilitySession) -> engine::utilities::UtilityUpdate {
    session.process(
        engine,
        UtilityEvent::Configure(UtilityConfig {
            dates_enabled: true,
            v_shortcuts_enabled: true,
        }),
        context(1),
    );
    session.process(engine, UtilityEvent::Open(ToolKind::DateTime), context(1));
    session.process(engine, UtilityEvent::DateTime(snapshot(10)), context(1));
    session.process(engine, UtilityEvent::Search("riqi".into()), context(1))
}

fn snapshot(day: u8) -> DateTimeSnapshot {
    DateTimeSnapshot {
        year: 2026,
        month: 11,
        day,
        weekday: day - 8,
        hour: 23,
        minute: 59,
        second: 59,
        timezone: "Asia/Shanghai".into(),
    }
}

#[test]
fn calculator_large_valid_operands_do_not_overflow_intermediate_products() {
    assert_eq!(
        evaluate("v9999999999999999/1").unwrap().text,
        "9999999999999999"
    );
    assert_eq!(
        evaluate("v1000000000000*1000").unwrap().text,
        "1000000000000000"
    );
    assert_eq!(
        evaluate("v0.000000000001*0.5").unwrap().text,
        "0.000000000001"
    );
    assert_eq!(
        evaluate("v-0.000000000001*0.5").unwrap().text,
        "-0.000000000001"
    );
}

#[test]
fn financial_forms_do_not_mislabel_precise_nonfinancial_numbers() {
    let value = evaluate("v1.234").unwrap();
    assert_eq!(value.financial, None);
    assert_eq!(value.chinese.as_deref(), Some("一点二三四"));
    assert_eq!(numeral_candidates("v10").unwrap()[1], "十");
    assert_eq!(numeral_candidates("v10010").unwrap()[1], "一万零一十");
    assert_eq!(numeral_candidates("v100000001").unwrap()[1], "一亿零一");
}

#[test]
fn navigation_freezes_date_tokens_and_selection_is_single_use() {
    let mut engine = engine();
    let mut session = UtilitySession::new();
    let first = dates(&mut engine, &mut session);
    let token = first.utility.items[0].token;
    session.process(&mut engine, UtilityEvent::Move(1), context(1));
    let moved = session.process(
        &mut engine,
        UtilityEvent::DateTime(snapshot(11)),
        context(1),
    );
    assert_eq!(moved.utility.items, first.utility.items);
    let selected = session.process(&mut engine, UtilityEvent::Select(token), context(1));
    assert_eq!(selected.commit.unwrap().text, "2026年11月10日");
    assert!(
        session
            .process(&mut engine, UtilityEvent::Select(token), context(1))
            .commit
            .is_none()
    );
}

#[test]
fn privacy_and_target_changes_revoke_existing_tokens_without_extra_notifications() {
    let mut engine = engine();
    let mut session = UtilitySession::new();
    let first = dates(&mut engine, &mut session);
    assert!(
        session
            .process(
                &mut engine,
                UtilityEvent::Select(first.utility.items[0].token),
                context(2)
            )
            .commit
            .is_none()
    );
    let first = dates(&mut engine, &mut session);
    let update = session.process(
        &mut engine,
        UtilityEvent::Select(first.utility.items[0].token),
        UtilityContext {
            secure: true,
            ..context(1)
        },
    );
    assert!(update.commit.is_none());
    assert!(update.utility.items.is_empty());
}
