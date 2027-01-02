//! Only copied jobs cross workers; completion borrows the same NSH Instance.
use super::{AiSettingsResultObject, DesktopHost, NativeHost};
use lingxi_windows::ai::{
    cloud_completion_endpoint, cloud_origin, AdmissionRequest, AiPreferencesView, AiSettingsUpdate, CloudConsentRecord,
    PrivacyFact, ProviderPreference, SecretUpdate, CLOUD_L2_FIELD_SCOPE, CLOUD_L3_AUTO_SCOPE,
    CLOUD_REWRITE_SCOPE,
};
use lingxi_windows::provider::{CloudL3Error, CloudL3Outcome};
use lingxi_windows::rewrite::{RewriteCancellation, RewriteIntent, RewriteOutcome, RewritePreview};
use nsh_core::prelude::*;
use std::time::{Duration, Instant};
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct AiWordObject {
    pub text: String,
    pub token: String,
    pub generation: u64,
}
#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct RewritePreviewObject {
    pub original: String,
    pub replacement: String,
    pub field: String,
    pub request: String,
}
#[derive(Clone, PartialEq, JsObject)]
pub struct AiStateObject {
    pub availability: String,
    pub cloud_target: String,
    pub l2_status: String,
    pub lookup_available: bool,
    pub lookup_request: String,
    pub lookup_outcome: String,
    pub l3_status: String,
    pub rewrite_status: String,
    pub marked_indices: Vec<u32>,
    pub promoted: bool,
    pub promotion_index: Option<u32>,
    pub promotion_token: Option<String>,
    pub added_first: bool,
    pub words: Vec<AiWordObject>,
    pub preview: Option<RewritePreviewObject>,
}

impl std::fmt::Debug for AiStateObject {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AiStateObject")
            .field("cloud_origin", &cloud_origin(&self.cloud_target))
            .finish_non_exhaustive()
    }
}
struct Lookup {
    request: u64,
    identity: (u64, u64, u64),
    outcome: &'static str,
}

impl Lookup {
    // Request numbers restart with each native engine. The UI only echoes this key.
    fn key(&self) -> String {
        format!("{}:{}", self.identity.1, self.request)
    }
}

#[derive(Default)]
pub struct AiBridge {
    l2_status: String,
    l3_status: String,
    rewrite_status: String,
    l2_identity: Option<(u64, u64, u64)>,
    lookup: Option<Lookup>,
    l3_identity: Option<(u64, u64, u64)>,
    last_wake: Option<((u64, u64, u64), (u64, u64, u64))>,
    check: Option<(u64, lingxi_windows::transport::AsyncCancellation)>,
    rewrite_cancel: Option<RewriteCancellation>,
    preview: Option<RewritePreview>,
    preview_identity: Option<(u64, u64, u64)>,
    ticket: u64,
}
fn identity(host: &NativeHost) -> (u64, u64, u64) {
    let id = host.ai_admission_identity();
    (id.config_revision, id.host_epoch, id.output_epoch)
}
impl AiBridge {
    pub fn begin_manual_l2(&mut self, host: &mut NativeHost, generation: u64) -> Option<u32> {
        if host.snapshot().generation != generation {
            return Some(0);
        }
        self.lookup = None;
        let action = host.manual_l2().ok()?;
        if matches!(action, 1 | 2) {
            self.lookup = Some(Lookup {
                request: host.pending_l2_request()?.request_id,
                identity: identity(host),
                outcome: "pending",
            });
        }
        Some(action)
    }

    fn finish_lookup(&mut self, epoch: u64, request: u64, outcome: &'static str) -> bool {
        let Some(lookup) = &mut self.lookup else { return false };
        if lookup.identity.1 != epoch || lookup.request != request || lookup.outcome != "pending" { return false; }
        lookup.outcome = outcome;
        true
    }

    pub fn snapshot(&mut self, host: &NativeHost) -> AiStateObject {
        if self.preview_identity.is_some_and(|id| id != identity(host))
            || self
                .preview
                .as_ref()
                .is_some_and(|p| p.output_revision != host.output_snapshot().revision)
        {
            self.preview = None;
            self.preview_identity = None;
            self.rewrite_status = "预览已失效；请重新请求".into();
        }
        if self.l2_identity.is_some_and(|id| id != identity(host)) {
            self.l2_identity = None;
            self.l2_status = "L2：输入或配置已变化，旧请求已取消".into();
        }
        if let Some(lookup) = &mut self.lookup {
            if lookup.outcome == "pending" {
                let pending = host.pending_l2_request();
                if lookup.identity != identity(host) || pending.as_ref().map(|r| r.request_id) != Some(lookup.request) {
                    lookup.outcome = "unavailable";
                } else if pending.is_some_and(|r| host.ai_now_ms() >= r.deadline_ms) {
                    lookup.outcome = "failed";
                }
            }
        }
        if self.l3_identity.is_some_and(|id| id != identity(host)) {
            self.l3_identity = None;
            self.l3_status = "L3：证明已失效，旧请求已取消".into();
        }
        let p = host.ai_preferences();
        let availability =
            if !p.master_enabled {
                "AI 已关闭；L1 输入不受影响"
            } else if p.provider == ProviderPreference::Local {
                if p.local_endpoint.is_empty() || p.local_model.is_empty() {
                    "本地服务未配置；不会自动上云"
                } else {
                    "本地协议已配置；服务可达性与模型质量尚未验证"
                }
            } else if !p.has_cloud_key {
                "云端 API key 未配置；不会发送"
            } else if !p.cloud_consent.as_ref().is_some_and(|g| {
                g.granted && g.policy_revision != 0 && g.matches_endpoint(&p.cloud_endpoint)
            }) {
                "云端目的地址与字段范围尚未授权；不会发送"
            } else {
                "云端协议已配置；仅当前精确授权用途可发送，连通性与模型质量尚未验证"
            };
        let words = host
            .l2_overlay()
            .map(|o| {
                o.result
                    .replacement_candidates
                    .into_iter()
                    .zip(o.token_ids)
                    .map(|(c, t)| AiWordObject {
                        text: c.text.clone(),
                        token: view_token(host, t),
                        generation: o.frame_generation,
                    })
                    .collect()
            })
            .unwrap_or_default();
        AiStateObject {
            availability: availability.into(),
            cloud_target: cloud_completion_endpoint(&p.cloud_endpoint).unwrap_or_default(),
            l2_status: self.l2_status.clone(),
            lookup_available: host.manual_l2_available(),
            lookup_request: self.lookup.as_ref().map(Lookup::key).unwrap_or_default(),
            lookup_outcome: self.lookup.as_ref().map_or("", |l| l.outcome).into(),
            l3_status: self.l3_status.clone(),
            rewrite_status: self.rewrite_status.clone(),
            marked_indices: host.l2_marked_indices(),
            promoted: host.promoted_candidate_token().is_some(),
            promotion_index: host.promoted_candidate_index(),
            promotion_token: host.promoted_candidate_token(),
            added_first: host.l2_added_first(),
            words,
            preview: self.preview.as_ref().map(|p| RewritePreviewObject {
                original: p.expected_text.clone(),
                replacement: p.replacement_text.clone(),
                field: p.token.field_scope.to_string(),
                request: p.token.request_id.to_string(),
            }),
        }
    }
}
pub fn set_candidate_slots(host: &mut NativeHost, slots: u32) -> AiSettingsResultObject {
    let Ok(slots @ 1..=2) = u8::try_from(slots) else {
        return super::ai_settings_failure(host, "AI 补充候选数只能为 1 或 2");
    };
    match host.set_candidate_slots(slots) {
        Ok(error) => AiSettingsResultObject {
            preferences: host.ai_preferences().into(),
            saved: true,
            error: error.unwrap_or_default(),
        },
        Err(error) => super::ai_settings_failure(host, &error),
    }
}

fn update_from(v: AiPreferencesView) -> AiSettingsUpdate {
    AiSettingsUpdate {
        master_enabled: v.master_enabled,
        l2_enabled: v.l2_enabled,
        l3_auto_consent: v.l3_auto_consent,
        provider: v.provider,
        replacement_slots: v.replacement_slots,
        local_endpoint: v.local_endpoint,
        local_model: v.local_model,
        cloud_endpoint: v.cloud_endpoint,
        cloud_model: v.cloud_model,
        response_speed: v.response_speed,
        cloud_consent: v.cloud_consent,
        cloud_key: SecretUpdate::Keep,
    }
}
pub fn consent(host: &mut NativeHost, scope: &str, granted: bool, confirmed_target: &str) -> AiSettingsResultObject {
    if ![
        CLOUD_L2_FIELD_SCOPE,
        CLOUD_L3_AUTO_SCOPE,
        CLOUD_REWRITE_SCOPE,
    ]
    .contains(&scope)
    {
        return super::ai_settings_failure(host, "不支持的云端字段范围");
    }
    let v = host.ai_preferences();
    let Some(origin) = cloud_origin(&v.cloud_endpoint) else {
        return super::ai_settings_failure(host, "请先保存有效的云端地址");
    };
    let target = cloud_completion_endpoint(&v.cloud_endpoint);
    if granted && target.as_deref() != Some(confirmed_target) {
        return super::ai_settings_failure(host, "云端地址已更改，请重新确认");
    }
    let Some(revision) = v
        .cloud_consent
        .as_ref()
        .map_or(Some(1), |g| g.policy_revision.checked_add(1))
    else {
        return super::ai_settings_failure(host, "授权修订已耗尽");
    };
    let mut update = update_from(v);
    update.cloud_consent = Some(CloudConsentRecord {
        origin,
        target,
        field_scope: scope.into(),
        policy_revision: revision,
        granted,
    });
    match host.configure_ai(update) {
        Ok(p) => AiSettingsResultObject {
            preferences: p.into(),
            saved: true,
            error: String::new(),
        },
        Err(e) => super::ai_settings_failure(host, &e),
    }
}
fn admission(host: &NativeHost, scope: &str) -> AdmissionRequest {
    let v = host.ai_preferences();
    let id = host.ai_admission_identity();
    AdmissionRequest {
        origin: if v.provider == ProviderPreference::Local {
            // Preferences already own endpoint validation; preserve its exact
            // scheme and authority for the native Local admission comparison.
            v.local_endpoint
                .split('/')
                .take(3)
                .collect::<Vec<_>>()
                .join("/")
        } else {
            cloud_origin(&v.cloud_endpoint).unwrap_or_default()
        },
        field_scope: scope.into(),
        privacy: PrivacyFact::KnownNonSensitive,
        config_revision: id.config_revision,
        host_epoch: id.host_epoch,
        output_epoch: id.output_epoch,
        deadline: Instant::now() + Duration::from_millis(8300),
    }
}
fn view_token(host: &NativeHost, id: u64) -> String {
    format!("{}:{}:{id}", host.engine_epoch(), host.candidate_view_epoch())
}

pub fn current_token(host: &NativeHost, token: &str) -> Option<u64> {
    let prefix = format!("{}:{}:", host.engine_epoch(), host.candidate_view_epoch());
    token.strip_prefix(&prefix)?.parse().ok()
}

fn disposed() -> AiStateObject {
    AiStateObject {
        availability: "已关闭".into(),
        cloud_target: String::new(),
        l2_status: String::new(),
        lookup_available: false,
        lookup_request: String::new(),
        lookup_outcome: String::new(),
        l3_status: String::new(),
        rewrite_status: String::new(),
        marked_indices: Vec::new(),
        promoted: false,
        promotion_index: None,
        promotion_token: None,
        added_first: false,
        words: Vec::new(),
        preview: None,
    }
}

fn has_visible_l2(host: &NativeHost) -> bool {
    host.l2_promotion_installed() || host.l2_overlay().is_some_and(|o| !o.token_ids.is_empty())
}

/// Follow one canonical Scheduler wake, never a second debounce/polling loop.
async fn advance_l2(this: &Instance<DesktopHost>, start: Option<(u64, &str)>) -> bool {
    let manual = start.is_some();
    let wake = if manual {
        None
    } else {
        this.with_mut(|s| {
            s.revalidate_workbench_target();
            let wake = s
                .host
                .pending_l2_wake()
                .map(|wake| (identity(&s.host), wake));
            if wake.is_none() || wake == s.ai.last_wake {
                return None;
            }
            s.ai.last_wake = wake;
            s.ai.l2_identity = Some(identity(&s.host));
            s.ai.l2_status = "L2：等待原生 Scheduler".into();
            wake.map(|(id, w)| (id, w, w.1.saturating_sub(s.host.ai_now_ms())))
        })
    };
    if let Some((_, _, delay)) = wake {
        timer(Duration::from_millis(delay)).await;
        if this.is_disposed() {
            return false;
        }
    }
    if manual || wake.is_some() {
        let job = this.with_mut(|s| {
            s.revalidate_workbench_target();
            let now = s.host.ai_now_ms();
            if let Some((id, wake, _)) = wake {
                if identity(&s.host) != id || s.host.pending_l2_wake() != Some(wake) {
                    // A reused request temporarily hides its follow-up until delivery.
                    if s.ai.last_wake == Some((id, wake)) { s.ai.last_wake = None; }
                    return None;
                }
                // A result can arrive while the timer is pending. Firing would revoke its selection.
                if has_visible_l2(&s.host) || s.host.fire_l2_wake(now).is_err() {
                    return None;
                }
            } else if let Some((generation, key)) = start {
                let lookup = s.ai.lookup.as_ref().filter(|l| l.key() == key)?;
                let request = lookup.request;
                let epoch = lookup.identity.1;
                if s.host.snapshot().generation != generation
                    || lookup.identity != identity(&s.host) || lookup.outcome != "pending"
                    || s.host.pending_l2_request().map(|r| r.request_id) != Some(request)
                {
                    if epoch == identity(&s.host).1 {
                        s.host.release_unstarted_l2_request(request);
                    }
                    s.ai.finish_lookup(epoch, request, "unavailable");
                    return None;
                }
            }
            let pending = s.host.pending_l2_request()?;
            let request = admission(&s.host, CLOUD_L2_FIELD_SCOPE);
            let id = identity(&s.host);
            let result = if s.host.ai_preferences().provider == ProviderPreference::Local {
                s.host.start_local_l2_request(request, now)
            } else {
                s.host.start_cloud_l2_request(request, now)
            };
            match result {
                Ok(job) => {
                    s.ai.l2_identity = Some(id);
                    s.ai.l2_status = "L2：请求中".into();
                    Some((job, id, pending))
                }
                Err(e) => {
                    if e == lingxi_windows::provider::LocalL2Error::AlreadyStarted {
                        return None;
                    }
                    let _ = s.host.fail_l2_request(&pending, now);
                    s.ai.finish_lookup(id.1, pending.request_id, "unavailable");
                    s.ai.l2_status = format!("L2：未发送（{e:?}）");
                    None
                }
            }
        });
        if let Some((job, id, pending)) = job {
            let completion = blocking(move || job.wait()).await;
            if this.is_disposed() {
                return false;
            }
            return this.with_mut(|s| {
                s.revalidate_workbench_target();
                let now = s.host.ai_now_ms();
                let current = identity(&s.host) == id && s.host.pending_l2_request().as_ref() == Some(&pending);
                let result = match completion {
                    Ok(c) => s.host.complete_local_l2_request(c, now).map_err(|e| format!("L2：结果未应用（{e:?}）")),
                    Err(_) => Err("L2：服务任务失败".to_owned()),
                };
                if !current {
                    s.ai.finish_lookup(id.1, pending.request_id, "unavailable");
                    return false;
                }
                if let Err(status) = result {
                    let _ = s.host.fail_l2_request(&pending, now);
                    s.ai.finish_lookup(id.1, pending.request_id, "failed");
                    s.ai.l2_status = status;
                    return false;
                }
                s.ai.l2_status = "L2：原生结果已校验".into();
                let displayed = has_visible_l2(&s.host);
                s.ai.finish_lookup(id.1, pending.request_id, if displayed { "displayed" } else { "unchanged" })
                    && s.host.pending_l2_wake().is_some()
            });
        }
    }
    false
}

pub async fn advance(this: Instance<DesktopHost>, start: Option<(u64, &str)>) -> AiStateObject {
    let deferred = advance_l2(&this, start).await;
    if this.is_disposed() { return disposed(); }
    // Publish manual feedback before other work. Only empty results resume the wake.
    if start.is_some() || deferred {
        return this.with_mut(|s| s.ai.snapshot(&s.host));
    }
    let job = this.with_mut(|s| {
        s.revalidate_workbench_target();
        match s.host.start_sentence_l3_request() {
        Ok(Some(job)) => {
            s.ai.l3_identity = Some(identity(&s.host));
            s.ai.l3_status = "L3：已证明句界，请求中".into();
            Some((job, identity(&s.host)))
        }
        Ok(None) | Err(CloudL3Error::AlreadyStarted) => None,
        Err(e) => {
            s.ai.l3_status = format!("L3：未发送（{e:?}）");
            None
        }
        }
    });
    if let Some((job, id)) = job {
        let completion = blocking(move || job.wait()).await;
        if this.is_disposed() {
            return disposed();
        }
        this.with_mut(|s| {
            let Ok(c) = completion else {
                s.ai.l3_status = "L3：服务任务失败".into();
                return;
            };
            s.revalidate_workbench_target();
            let result = s
                .host
                .complete_cloud_l3_request(c, PrivacyFact::KnownNonSensitive);
            if identity(&s.host) != id && !matches!(result, Ok(CloudL3Outcome::Applied(_))) {
                return;
            }
            s.ai.l3_identity = None;
            s.ai.l3_status = match result {
                Ok(CloudL3Outcome::Applied(_)) => "L3：已纠错；可撤销原生输出".into(),
                Ok(_) => "L3：无需纠错".into(),
                Err(e) => format!("L3：结果未应用（{e:?}）"),
            };
        });
    }
    this.with_mut(|s| s.ai.snapshot(&s.host))
}
#[derive(Clone, PartialEq, JsObject)]
pub struct CloudCheckInput {
    pub endpoint: String,
    pub model: String,
    pub models: bool,
    pub key_action: String,
    pub key: String,
}

#[derive(Clone, PartialEq, JsObject)]
pub struct CloudCheckResult {
    pub auto_fill: bool,
    pub models: Vec<String>,
    pub message: String,
}

pub fn cancel_check(s: &mut DesktopHost) {
    if let Some((id, handle)) = s.ai.check.take() {
        let _ = handle.cancel();
        s.host.finish_ai_request(id);
    }
}

pub async fn check_cloud(this: Instance<DesktopHost>, input: CloudCheckInput) -> CloudCheckResult {
    let failure = |message: &str| CloudCheckResult { auto_fill: false, models: Vec::new(), message: message.into() };
    let pending = this.with_mut(|s| {
        cancel_check(s);
        let key = match input.key_action.as_str() {
            "keep" => SecretUpdate::Keep,
            "replace" => SecretUpdate::Replace(input.key),
            _ => return Err("请填写当前地址的密钥。"),
        };
        let (id, job) = s.host.start_cloud_check(&input.endpoint, &input.model, key, input.models)?;
        s.ai.check = Some((id, job.cancellation_handle()));
        Ok((id, job))
    });
    let (id, job) = match pending {
        Ok(pair) => pair,
        Err(message) => return failure(message),
    };
    let result = blocking(move || job.wait()).await;
    if this.is_disposed() { return failure(""); }
    this.with_mut(|s| {
        if s.ai.check.as_ref().map(|pair| pair.0) != Some(id) { return failure(""); }
        s.ai.check = None;
        if let Err(message) = s.host.finish_cloud_check(id) { return failure(message); }
        match result {
            Ok(Ok((models, auto_fill))) => CloudCheckResult {
                auto_fill,
                message: match models.len() {
                    0 => "已收到聊天内容，尚未验证候选质量。",
                    1 if auto_fill => "已填入唯一模型，请核对后保存。",
                    _ => "请选择模型或手填模型 ID。",
                }.into(),
                models,
            },
            Ok(Err(message)) => failure(message),
            Err(_) => failure("检查失败，请稍后重试。"),
        }
    })
}

pub async fn rewrite(this: Instance<DesktopHost>) -> AiStateObject {
    let pending = this.with_mut(|s| {
        s.revalidate_workbench_target();
        cancel(s);
        let request = admission(&s.host, CLOUD_REWRITE_SCOPE);
        match s.host.start_rewrite_request(RewriteIntent::Polish, request) {
            Ok(job) => {
                s.ai.rewrite_status = "改写：请求中；不会自动替换".into();
                s.ai.rewrite_cancel = Some(job.cancellation_handle());
                s.ai.preview_identity = Some(identity(&s.host));
                Some((job, s.ai.ticket, identity(&s.host)))
            }
            Err(e) => {
                s.ai.rewrite_status = format!("改写：未发送（{e:?}）");
                None
            }
        }
    });
    if let Some((job, ticket, id)) = pending {
        let completion = blocking(move || job.wait()).await;
        if this.is_disposed() {
            return disposed();
        }
        this.with_mut(|s| {
            let Ok(c) = completion else {
                s.ai.rewrite_status = "改写：服务任务失败".into();
                return;
            };
            s.revalidate_workbench_target();
            let result = s
                .host
                .complete_rewrite_request(c, PrivacyFact::KnownNonSensitive);
            if ticket != s.ai.ticket || id != identity(&s.host) {
                return;
            }
            s.ai.rewrite_cancel = None;
            match result {
                Ok(RewriteOutcome::Preview(p)) => {
                    s.ai.preview = Some(p);
                    s.ai.preview_identity = Some(id);
                    s.ai.rewrite_status = "改写预览：请核对完整替换文本后明确确认".into();
                }
                Ok(_) => s.ai.rewrite_status = "改写：无更改".into(),
                Err(e) => s.ai.rewrite_status = format!("改写：结果未应用（{e:?}）"),
            }
        });
    }
    this.with_mut(|s| s.ai.snapshot(&s.host))
}
pub fn cancel(s: &mut DesktopHost) {
    s.ai.ticket = s.ai.ticket.saturating_add(1);
    if let Some(c) = s.ai.rewrite_cancel.take() {
        let _ = c.cancel();
    }
    if let Some(p) = s.ai.preview.take() {
        let _ = s.host.cancel_rewrite(p.token);
    }
    s.ai.preview_identity = None;
    s.ai.rewrite_status = "改写已取消；输出未变".into();
}
pub fn confirm(s: &mut DesktopHost, field: &str, request: &str) {
    let _ = s.ai.snapshot(&s.host);
    let Some(p) = s.ai.preview.as_ref() else {
        s.ai.rewrite_status = "改写预览已失效".into();
        return;
    };
    if p.token.field_scope.to_string() != field || p.token.request_id.to_string() != request {
        s.ai.rewrite_status = "改写预览已失效".into();
        return;
    }
    let token = p.token;
    s.ai.preview = None;
    s.ai.preview_identity = None;
    s.ai.rewrite_status = match s
        .host
        .confirm_rewrite(token, PrivacyFact::KnownNonSensitive)
    {
        Ok(_) => "改写已确认；可撤销原生输出".into(),
        Err(e) => format!("改写未应用（{e:?}）"),
    };
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn press_expand_collapse_release_never_resolves_the_retired_token() {
        let mut host = NativeHost::failed(Default::default(), None, "unavailable", String::new());
        let generation = host.snapshot().generation;
        let pressed = view_token(&host, 42);
        assert_eq!(current_token(&host, &pressed), Some(42));
        host.set_candidates_expanded(generation, true);
        assert_eq!(current_token(&host, &pressed), None);
        host.set_candidates_expanded(generation, false);
        assert_eq!(current_token(&host, &pressed), None);
        assert_eq!(current_token(&host, &view_token(&host, 42)), Some(42));
        assert_eq!(current_token(&host, "42"), None);
        assert!(host.output_snapshot().text.is_empty());
    }

    #[test]
    fn lookup_completion_belongs_to_the_engine_that_issued_the_request() {
        let mut bridge = AiBridge::default();
        let mut lookup = Lookup { request: 1, identity: (2, 7, 3), outcome: "pending" };
        let old_key = lookup.key();
        lookup.identity.1 = 8;
        assert_ne!(lookup.key(), old_key);
        bridge.lookup = Some(lookup);
        assert!(!bridge.finish_lookup(7, 1, "unavailable"));
        assert_eq!(bridge.lookup.as_ref().unwrap().outcome, "pending");
        assert!(bridge.finish_lookup(8, 1, "displayed"));
        assert_eq!(bridge.lookup.as_ref().unwrap().outcome, "displayed");
    }
}
