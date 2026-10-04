//! Privacy policy tests：密码框/安全输入拒绝云端；显式云端操作必须先脱敏；AI 失败路径不离开设备。

#![allow(clippy::unwrap_used, clippy::expect_used)]

use lingxi_ai::{Intent, PrivacyContext, PrivacyPolicy, RejectReason, RouteDecision, Source};

fn text_entry(text: &str) -> Intent {
    Intent::TextEntry {
        source: Source::Keyboard,
        text: text.to_owned(),
    }
}

fn rewrite(text: &str) -> Intent {
    Intent::Rewrite {
        source: Source::Voice,
        text: text.to_owned(),
    }
}

fn action(command: &str) -> Intent {
    Intent::Action {
        source: Source::Keyboard,
        command: command.to_owned(),
    }
}

fn cloud_context() -> PrivacyContext {
    PrivacyContext {
        allow_cloud: true,
        secure_input: false,
        full_access: true,
    }
}

fn local_only_context() -> PrivacyContext {
    PrivacyContext {
        allow_cloud: false,
        secure_input: false,
        full_access: true,
    }
}

fn secure_cloud_context() -> PrivacyContext {
    PrivacyContext {
        allow_cloud: true,
        secure_input: true,
        full_access: true,
    }
}

#[test]
fn text_entry_is_a_local_l1_route_even_when_cloud_is_allowed() {
    let decision = PrivacyPolicy::route(&cloud_context(), &text_entry("普通键盘输入，13800138000"));
    match decision {
        RouteDecision::LocalEntry { sanitized_text } => {
            assert_eq!(sanitized_text, "普通键盘输入，13800138000");
        }
        other => panic!("text entry should route to local L1, got {other:?}"),
    }
}

#[test]
fn secure_input_rejects_cloud_route_for_explicit_intents() {
    for intent in [rewrite("纠错"), action("翻译")] {
        let decision = PrivacyPolicy::route(&secure_cloud_context(), &intent);
        assert_eq!(
            decision,
            RouteDecision::Rejected {
                reason: RejectReason::SecureInputForbidsCloud,
            }
        );
    }
}

#[test]
fn secure_input_falls_back_to_local_processing_when_cloud_was_not_enabled() {
    // secure_input only matters when cloud was a candidate; if cloud is already
    // disabled, explicit intents stay on-device.
    let decision = PrivacyPolicy::route(
        &PrivacyContext {
            allow_cloud: false,
            secure_input: true,
            full_access: true,
        },
        &rewrite("密码框附近仍可本地纠错"),
    );
    match decision {
        RouteDecision::LocalProcessing { sanitized_text } => {
            assert_eq!(sanitized_text, "密码框附近仍可本地纠错");
        }
        other => panic!("expected LocalProcessing fallback, got {other:?}"),
    }
}

#[test]
fn explicit_cloud_routes_redact_phone_id_card_and_email_before_transfer() {
    let raw = "联系 13800138000 / ID 11010519491231002X / me@example.com 确认";
    let decision = PrivacyPolicy::route(&cloud_context(), &rewrite(raw));
    let RouteDecision::CloudProcessing { sanitized_text } = decision else {
        panic!("cloud-eligible rewrite must produce CloudProcessing, got non-cloud");
    };

    assert!(
        !sanitized_text.contains("13800138000"),
        "phone leaked: {sanitized_text}"
    );
    assert!(
        !sanitized_text.contains("11010519491231002X"),
        "id card leaked: {sanitized_text}"
    );
    assert!(
        !sanitized_text.contains("me@example.com"),
        "email leaked: {sanitized_text}"
    );
    assert!(
        sanitized_text.contains("联系"),
        "surrounding text was dropped: {sanitized_text}"
    );
}

#[test]
fn explicit_local_routes_do_not_redact_pii_that_stays_on_device() {
    let raw = "联系 13800138000 / ID 11010519491231002X / me@example.com 确认";
    let decision = PrivacyPolicy::route(&local_only_context(), &rewrite(raw));
    let RouteDecision::LocalProcessing { sanitized_text } = decision else {
        panic!("cloud-disabled rewrite must produce LocalProcessing");
    };
    assert_eq!(sanitized_text, raw);
}

#[test]
fn full_access_required_for_cloud_even_when_allow_cloud_is_true() {
    let context = PrivacyContext {
        allow_cloud: true,
        secure_input: false,
        full_access: false,
    };
    let decision = PrivacyPolicy::route(&context, &action("summarize"));
    assert!(
        matches!(decision, RouteDecision::LocalProcessing { .. }),
        "missing Full Access must downgrade to local, got {decision:?}"
    );
}

#[test]
fn empty_text_round_trips_without_redaction_artifacts() {
    let decision = PrivacyPolicy::route(&cloud_context(), &rewrite(""));
    match decision {
        RouteDecision::CloudProcessing { sanitized_text } => assert_eq!(sanitized_text, ""),
        other => panic!("empty rewrite should still be classified, got {other:?}"),
    }
}
