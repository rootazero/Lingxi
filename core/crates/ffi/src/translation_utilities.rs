//! Utilities wire adapter for the handle's existing AiRuntime. No provider execution here.
use ai::{Generation, ProviderOperation, SchedulerEffect, TranslationLanguage as Language};
use engine::utilities::translation::{DraftEdit, TranslationSourceMode};
use engine::utilities::{TranslationCommand as Command, UtilityEvent};
use serde_json::{Value, json};

#[derive(Default)]
pub(crate) struct State {
    enabled: bool,
    configured: bool,
    provider_revision: u64,
    cloud: bool,
    full_access: bool,
    request: Option<ai::TranslationRequest>,
}
fn string<'a>(v: &'a Value, key: &str) -> Result<&'a str, ()> {
    v.get(key).and_then(Value::as_str).ok_or(())
}
fn number(v: &Value, key: &str) -> Result<u64, ()> {
    v.get(key).and_then(Value::as_u64).ok_or(())
}
fn language(code: &str) -> Result<Language, ()> {
    Ok(match code {
        "en" => Language::En,
        "ja" => Language::Ja,
        "ko" => Language::Ko,
        "fr" => Language::Fr,
        "de" => Language::De,
        "es" => Language::Es,
        "pt" => Language::Pt,
        "ru" => Language::Ru,
        "it" => Language::It,
        "ar" => Language::Ar,
        "hi" => Language::Hi,
        "th" => Language::Th,
        "vi" => Language::Vi,
        "zh" => Language::Zh,
        _ => return Err(()),
    })
}
pub(crate) fn decode(command: &str, v: &Value) -> Result<UtilityEvent, ()> {
    let command = match command {
        "translation_enter" => Command::Enter,
        "translation_confirm_pinyin" => Command::ConfirmPinyin(
            crate::utilities_abi::key_event(v.as_object())?,
            engine::SelectionIntent::Explicit,
        ),
        "translation_edit" => Command::Edit(DraftEdit {
            expected_source_revision: number(v, "expected_source_revision")?,
            start_scalar: number(v, "start_scalar")?.try_into().map_err(|_| ())?,
            end_scalar: number(v, "end_scalar")?.try_into().map_err(|_| ())?,
            replacement: {
                let text = string(v, "replacement")?;
                if text.chars().count() > 4096 {
                    return Err(());
                }
                text.into()
            },
        }),
        "translation_change_source" => Command::ChangeSource(match string(v, "source_mode")? {
            "chinese_pinyin" => TranslationSourceMode::ChinesePinyin,
            "direct_foreign" => TranslationSourceMode::DirectForeign,
            _ => return Err(()),
        }),
        "translation_language" => {
            let code = string(v, "target_language")?;
            language(code)?;
            if code == "zh" {
                return Err(());
            }
            Command::Language(code.into())
        }
        "translation_dismiss" => Command::Dismiss,
        "translation_resume" => Command::Resume,
        "translation_discard" => Command::Discard,
        "translation_commit" => Command::Commit(false),
        "translation_commit_source" => Command::Commit(true),
        "translation_configure" => {
            v.get("enabled").and_then(Value::as_bool).ok_or(())?;
            v.get("configured").and_then(Value::as_bool).ok_or(())?;
            number(v, "provider_revision")?;
            if let Some(full_access) = v.get("full_access") {
                full_access.as_bool().ok_or(())?;
            }
            match string(v, "provider_kind")? {
                "local" | "cloud" => {}
                _ => return Err(()),
            }
            Command::ConfigurationChanged
        }
        "translation_cancel" => {
            number(v, "request_id")?;
            number(v, "generation")?;
            Command::Wake
        }
        "translation_wake" => {
            number(v, "generation")?;
            Command::Wake
        }
        "translation_phase" => {
            number(v, "request_id")?;
            number(v, "generation")?;
            match string(v, "phase")? {
                "loading" | "ready" => {}
                _ => return Err(()),
            };
            Command::Wake
        }
        "translation_result" => {
            parse_request(v.get("request").ok_or(())?)?;
            let text = string(v, "text")?;
            if text.chars().count() > 16384 {
                return Err(());
            }
            Command::Wake
        }
        _ => return Err(()),
    };
    Ok(UtilityEvent::Translation(command))
}
pub(crate) fn snapshot(s: &engine::utilities::TranslationSnapshot) -> Value {
    json!({"draft": s.draft.text, "cursor_scalar": s.draft.cursor_scalar, "pending_pinyin": s.draft.pending_pinyin, "source_revision": s.draft.source_revision,
        "source_mode": match s.draft.source_mode { TranslationSourceMode::ChinesePinyin => "chinese_pinyin", TranslationSourceMode::DirectForeign => "direct_foreign" },
        "target_language": if s.draft.source_mode == TranslationSourceMode::DirectForeign { "zh" } else { &s.target_language }, "status":s.status,"result":s.result,"can_commit":s.can_commit})
}
fn request_json(r: &ai::TranslationRequest) -> Value {
    json!({"request_id":r.request_id.get(),"generation":r.generation.get(),"source":r.input.source,"source_revision":r.input.source_revision,"target_token":r.input.target_token,"target_language":r.input.target_language.code(),"provider_revision":r.input.provider_revision,"provider_kind":if r.input.provider_kind == ai::TranslationProviderKind::Cloud {"cloud"}else{"local"}})
}
fn parse_request(v: &Value) -> Result<ai::TranslationRequest, ()> {
    let source = string(v, "source")?;
    if source.chars().count() > 4096 {
        return Err(());
    }
    Ok(ai::TranslationRequest {
        request_id: ai::RequestId::new(number(v, "request_id")?),
        generation: Generation::new(number(v, "generation")?),
        input: ai::TranslationInput {
            source: source.into(),
            source_revision: number(v, "source_revision")?,
            target_token: number(v, "target_token")?,
            target_language: language(string(v, "target_language")?)?,
            provider_revision: number(v, "provider_revision")?,
            provider_kind: match string(v, "provider_kind")? {
                "cloud" => ai::TranslationProviderKind::Cloud,
                "local" => ai::TranslationProviderKind::Local,
                _ => return Err(()),
            },
        },
    })
}
type Update = (
    engine::utilities::UtilityFrame,
    Option<engine::utilities::CommitPlan>,
    Vec<Value>,
);
pub(crate) fn run(
    inner: &mut crate::host::LxHostInner,
    mut decoded: crate::utilities_abi::DecodedUtilityCommand,
) -> Result<Option<Update>, crate::LxStatus> {
    let relevant =
        decoded.command.starts_with("translation_") || inner.utilities.translation_active();
    if !relevant {
        return Ok(None);
    }
    match &decoded.event {
        UtilityEvent::TargetChanged(target) => decoded.target_token = *target,
        UtilityEvent::PrivacyChanged(secure) => decoded.secure = *secure,
        _ => {}
    }
    let before = inner.utilities.translation_snapshot().cloned();
    let context = engine::utilities::UtilityContext {
        now_ms: decoded.now_ms,
        target_token: decoded.target_token,
        secure: decoded.secure,
    };
    let event = match decoded.event {
        UtilityEvent::Input {
            event: engine::KeyEvent::Enter,
            ..
        } if inner.utilities.translation_active() => {
            UtilityEvent::Translation(Command::Commit(false))
        }
        UtilityEvent::Input {
            event: engine::KeyEvent::Escape,
            ..
        } if inner.utilities.translation_active() => UtilityEvent::Translation(Command::Dismiss),
        UtilityEvent::Input {
            event,
            selection_intent,
        } if inner.utilities.translation_active() => {
            let mode = inner
                .utilities
                .translation_snapshot()
                .map(|s| s.draft.source_mode);
            if mode == Some(TranslationSourceMode::DirectForeign) {
                let draft = &before
                    .as_ref()
                    .ok_or(crate::LxStatus::InvalidArgument)?
                    .draft;
                let at = draft.cursor_scalar;
                let (start, replacement) = match event {
                    engine::KeyEvent::Char(byte) => (at, char::from(byte).to_string()),
                    engine::KeyEvent::Space => (at, " ".into()),
                    engine::KeyEvent::Backspace if at > 0 => (at - 1, String::new()),
                    engine::KeyEvent::Enter => {
                        return run(
                            inner,
                            crate::utilities_abi::DecodedUtilityCommand {
                                event: UtilityEvent::Translation(Command::Commit(false)),
                                command: "translation_commit".into(),
                                payload: Value::Null,
                                now_ms: decoded.now_ms,
                                target_token: decoded.target_token,
                                secure: decoded.secure,
                            },
                        );
                    }
                    _ => (at, String::new()),
                };
                UtilityEvent::Translation(Command::Edit(DraftEdit {
                    expected_source_revision: draft.source_revision,
                    start_scalar: start,
                    end_scalar: at,
                    replacement,
                }))
            } else {
                UtilityEvent::Translation(Command::ConfirmPinyin(event, selection_intent))
            }
        }
        event => event,
    };
    let update = inner.utilities.process(&mut inner.engine, event, context);
    let mut effects = vec![];
    if decoded.command == "translation_configure" {
        let state = &mut inner.ai.translation;
        state.enabled = decoded.payload["enabled"].as_bool().unwrap_or(false);
        state.configured = decoded.payload["configured"].as_bool().unwrap_or(false);
        state.provider_revision = decoded.payload["provider_revision"].as_u64().unwrap_or(0);
        state.cloud = decoded.payload["provider_kind"].as_str() == Some("cloud");
        state.full_access = decoded.payload["full_access"].as_bool().unwrap_or(false);
    }
    let state = &inner.ai.translation;
    effects.extend(inner.ai.runtime.configure_translation_cloud(
        state.enabled && state.configured && state.cloud && !decoded.secure,
        state.full_access,
    ));
    let after = inner.utilities.translation_snapshot().cloned();
    let changed = before != after || decoded.command == "translation_configure";
    if changed
        || decoded.secure
        || decoded.target_token
            != before.as_ref().map_or(decoded.target_token, |_| {
                inner
                    .ai
                    .translation
                    .request
                    .as_ref()
                    .map_or(decoded.target_token, |r| r.input.target_token)
            })
    {
        if let Some(old) = inner.ai.translation.request.take() {
            effects.extend(
                inner
                    .ai
                    .runtime
                    .cancel_translation(old.request_id, old.generation),
            );
        }
        inner.generation = next_translation_generation(inner);
        // Advance the same Runtime even when an edit leaves no requestable source.
        // This clears a pending debounce slot before its request ID has been dispatched.
        effects.extend(inner.ai.runtime.schedule_translation(
            ai::TranslationInput {
                source: String::new(),
                source_revision: 0,
                target_token: decoded.target_token,
                target_language: Language::En,
                provider_revision: inner.ai.translation.provider_revision,
                provider_kind: ai::TranslationProviderKind::Local,
            },
            Generation::new(inner.generation),
            decoded.now_ms,
        ));
        if let Some(s) = after
            .as_ref()
            .filter(|s| !s.draft.suspended && !decoded.secure)
        {
            if !inner.ai.translation.enabled || !inner.ai.translation.configured {
                inner
                    .utilities
                    .set_translation_state("needs_configuration", None);
            } else {
                let preview = inner.engine.complete_draft_preview();
                if let Some(source) = s.draft.request_text(preview.as_deref()) {
                    let input = ai::TranslationInput {
                        source,
                        source_revision: s.draft.source_revision,
                        target_token: decoded.target_token,
                        target_language: if s.draft.source_mode
                            == TranslationSourceMode::DirectForeign
                        {
                            Language::Zh
                        } else {
                            language(&s.target_language)
                                .map_err(|_| crate::LxStatus::InvalidArgument)?
                        },
                        provider_revision: inner.ai.translation.provider_revision,
                        provider_kind: if inner.ai.translation.cloud {
                            ai::TranslationProviderKind::Cloud
                        } else {
                            ai::TranslationProviderKind::Local
                        },
                    };
                    let scheduled = inner.ai.runtime.schedule_translation(
                        input,
                        Generation::new(inner.generation),
                        decoded.now_ms,
                    );
                    let admitted = scheduled
                        .iter()
                        .any(|effect| matches!(effect, SchedulerEffect::WakeAt { .. }));
                    effects.extend(scheduled);
                    inner.utilities.set_translation_state(
                        if admitted {
                            "waiting"
                        } else {
                            "needs_configuration"
                        },
                        None,
                    );
                }
            }
        }
    }
    if decoded.command == "translation_cancel" {
        effects.extend(
            inner.ai.runtime.cancel_translation(
                ai::RequestId::new(
                    number(&decoded.payload, "request_id")
                        .map_err(|_| crate::LxStatus::InvalidArgument)?,
                ),
                Generation::new(
                    number(&decoded.payload, "generation")
                        .map_err(|_| crate::LxStatus::InvalidArgument)?,
                ),
            ),
        );
    } else if decoded.command == "translation_wake" {
        effects.extend(inner.ai.runtime.timer_fired(
            Generation::new(decoded.payload["generation"].as_u64().unwrap_or(0)),
            decoded.now_ms,
        ));
    } else if decoded.command == "translation_phase" {
        effects.extend(inner.ai.runtime.translation_provider_phase(
            ai::TranslationProviderPhase {
                request_id: ai::RequestId::new(decoded.payload["request_id"].as_u64().unwrap_or(0)),
                generation: Generation::new(decoded.payload["generation"].as_u64().unwrap_or(0)),
                phase: if decoded.payload["phase"].as_str() == Some("ready") {
                    ai::TranslationPhase::Ready
                } else {
                    ai::TranslationPhase::Loading
                },
            },
            decoded.now_ms,
        ));
    } else if decoded.command == "translation_result" {
        let request = parse_request(&decoded.payload["request"])
            .map_err(|_| crate::LxStatus::InvalidArgument)?;
        let output = ai::TranslationOutput {
            text: string(&decoded.payload, "text")
                .map_err(|_| crate::LxStatus::InvalidArgument)?
                .into(),
        };
        let result = ai::ProviderResult::new(
            request.request_id,
            request.generation,
            ai::Track::C,
            ai::ProviderStatus::Succeeded,
            Some(ai::ProviderOutput::Translation(ai::TranslationResult {
                request,
                output,
            })),
            ai::ProviderUsage::default(),
        );
        if let Ok(delivery) = inner.ai.runtime.deliver(result) {
            effects.extend(delivery.effects);
        }
    }
    if decoded.command == "translation_phase"
        && decoded.payload["phase"].as_str() == Some("ready")
        && effects
            .iter()
            .any(|effect| matches!(effect, SchedulerEffect::WakeAt { .. }))
    {
        inner.utilities.set_translation_state("requesting", None);
    }
    let wire = project(inner, effects);
    Ok(Some((
        inner.utilities.frame_snapshot(),
        update.commit,
        wire,
    )))
}
fn project(inner: &mut crate::host::LxHostInner, effects: Vec<SchedulerEffect>) -> Vec<Value> {
    let mut wire = vec![];
    for effect in effects {
        match effect {
            SchedulerEffect::WakeAt {generation,deadline_ms} => wire.push(json!({"type":"wake_at","generation":generation.get(),"deadline_ms":deadline_ms})),
            SchedulerEffect::Cancel {request_id,generation} => wire.push(json!({"type":"cancel","request_id":request_id.get(),"generation":generation.get()})),
            SchedulerEffect::ProviderRequest(request) => if let ProviderOperation::Translation(r)=request.operation() {
                inner.ai.translation.request=Some(r.clone());
                inner.utilities.set_translation_state("requesting",None);
                wire.push(json!({"type":"translation_request","request":request_json(r)}));
            },
            SchedulerEffect::TranslationLoading(_) => inner.utilities.set_translation_state("loading",None),
            SchedulerEffect::TranslationReady(result) => inner.utilities.set_translation_state("ready",Some(result.output.text)),
            SchedulerEffect::TranslationFailed {..} => inner.utilities.set_translation_state("failed",None),
            _ => {},
        }
    }
    wire
}

fn next_translation_generation(inner: &crate::host::LxHostInner) -> u64 {
    inner
        .generation
        .max(inner.ai.runtime.translation_generation_floor().get())
        .wrapping_add(1)
}

/// Revoke pending translation work without changing provider configuration.
pub(crate) fn invalidate_mode(inner: &mut crate::host::LxHostInner, now_ms: u64) {
    // Empty source also revokes a debounce slot that has not emitted a request yet.
    let _ = inner.ai.runtime.schedule_translation(
        ai::TranslationInput {
            source: String::new(),
            source_revision: 0,
            target_token: 0,
            target_language: Language::En,
            provider_revision: inner.ai.translation.provider_revision,
            provider_kind: ai::TranslationProviderKind::Local,
        },
        Generation::new(next_translation_generation(inner)),
        now_ms,
    );
    if let Some(request) = inner.ai.translation.request.take() {
        let _ = inner
            .ai
            .runtime
            .cancel_translation(request.request_id, request.generation);
    }
}
