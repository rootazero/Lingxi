//! Apartment-local system authorization. There is no trusted production issuer yet.
use super::*;
use crate::candidate_view::SupplementCandidate;
use ai::l2_contract::{
    context_digest, AssociationMode, BoundedLocalCandidate, L2ProviderRequest, L2ProviderResponse,
    L2RequestStamp,
};
use ai::{AiRuntime, Generation, L2Privacy, L2RankingInput, PrivacyContext, SchedulerEffect};
use sha2::{Digest, Sha256};
use std::{
    sync::{
        atomic::{AtomicBool, AtomicPtr, Ordering},
        mpsc, Arc,
    },
    time::Instant,
};

// Only the notification destination crosses apartments, never a TSF interface.
#[derive(Default)]
pub(super) struct Revocation {
    revoked: AtomicBool,
    window: AtomicPtr<std::ffi::c_void>,
}

impl Revocation {
    pub fn watch(&self, window: HWND) {
        self.window.store(window.0, Ordering::Release);
    }

    pub fn is_active(&self) -> bool {
        !self.revoked.load(Ordering::Acquire)
    }

    pub fn revoke(&self) {
        if self.revoked.swap(true, Ordering::AcqRel) {
            return;
        }
        let hwnd = HWND(self.window.swap(std::ptr::null_mut(), Ordering::AcqRel));
        if !hwnd.is_invalid() {
            unsafe {
                let _ = windows::Win32::UI::WindowsAndMessaging::PostMessageW(
                    Some(hwnd),
                    crate::candidate_popup::WM_L2_REVOKED,
                    WPARAM(0),
                    windows::Win32::Foundation::LPARAM(0),
                );
            }
        }
    }
}

pub(super) struct Permit {
    pub context: ITfContext,
    pub owner: HWND,
    pub process: u32,
    pub revision: u64,
    pub field: std::ops::Range<i32>,
    pub revocation: Arc<Revocation>,
    pub provider: Arc<dyn Fn(L2ProviderRequest) -> Option<L2ProviderResponse> + Send + Sync>,
}

impl Permit {
    pub fn admits(&self, context: &ITfContext, owner: HWND, inline: &Inline, cookie: u32) -> bool {
        if self.context != *context
            || self.owner != owner
            || self.process != std::process::id()
            || self.revision == 0
            || !self.revocation.is_active()
        {
            return false;
        }
        inline
            .range()
            .and_then(|range| {
                crate::field::covers_composition(context, cookie, &range, &self.field)
            })
            .unwrap_or(false)
            && self.revocation.is_active()
    }
}

struct Pending {
    id: ai::RequestId,
    deadline: u64,
    response: mpsc::Receiver<Option<L2ProviderResponse>>,
    live: Arc<AtomicBool>,
}

impl Drop for Pending {
    fn drop(&mut self) {
        self.live.store(false, Ordering::Release);
    }
}

pub(super) struct Request {
    clock: Instant,
    scheduler: AiRuntime,
    stamp: L2RequestStamp,
    pub first: Vec<String>,
    pending: Option<Pending>,
    waiting: bool,
    pub words: Vec<SupplementCandidate>,
}

impl Request {
    #[cfg(test)]
    pub fn expire_for_test(&mut self) {
        self.clock -= std::time::Duration::from_secs(10);
    }

    pub fn start(
        engine: &engine::Engine,
        permit: &Permit,
        id: u64,
        first: &[String],
    ) -> Option<Self> {
        let reg = engine.l2_registration_stamp();
        let pinyin = engine.l2_request_pinyin()?;
        let mode = AssociationMode::DisabledWithoutContext;
        let stamp = L2RequestStamp {
            schema_version: 1,
            request_id: id,
            session_id: id,
            activation_id: id,
            generation: reg.generation,
            config_revision: permit.revision,
            privacy_revision: permit.revision,
            composition_revision: reg.composition_revision,
            raw_key_digest: reg.raw_key_digest,
            normalized_key_digest: reg.normalized_key_digest,
            remaining_key_span: reg.remaining_key_span,
            selected_prefix_digest: Sha256::digest([]).into(),
            l1_revision: id,
            l1_candidate_digest: Sha256::digest(first.join("\0")).into(),
            engine_instance: reg.engine_instance,
            dictionary_epoch: reg.dictionary_epoch,
            scheme: reg.scheme,
            association_mode: mode,
            context_revision: reg.context_revision,
            context_digest: context_digest(None).ok()?,
        };
        let l1_preview = first
            .iter()
            .filter(|text| {
                !text.is_empty()
                    && text.chars().all(|c| ('\u{4e00}'..='\u{9fff}').contains(&c))
                    && text.chars().count() == pinyin.split_whitespace().count()
            })
            .take(5)
            .map(|text| BoundedLocalCandidate {
                text: text.clone(),
                normalized_syllables: pinyin.split_whitespace().map(str::to_owned).collect(),
                key_span: stamp.remaining_key_span,
                source_digest: Sha256::digest(text.as_bytes()).into(),
            })
            .collect();
        let payload = L2ProviderRequest {
            schema_version: 1,
            scheme: stamp.scheme.clone(),
            normalized_pinyin: pinyin,
            selected_prefix: String::new(),
            remaining_key_digest: stamp.normalized_key_digest,
            association_mode: mode,
            context: None,
            l1_preview,
            timing_eligible: false,
        };
        let mut scheduler = AiRuntime::default().with_privacy_context(PrivacyContext {
            allow_cloud: true,
            full_access: true,
            secure_input: false,
        });
        let effects = scheduler.dispatch_l2(
            Generation::new(stamp.generation),
            0,
            L2RankingInput::new(stamp.clone(), payload),
            L2Privacy::Cloud,
        );
        if !effects
            .iter()
            .any(|e| matches!(e, SchedulerEffect::WakeAt { .. }))
        {
            return None;
        }
        Some(Self {
            clock: Instant::now(),
            scheduler,
            stamp,
            first: first.to_vec(),
            pending: None,
            waiting: true,
            words: vec![],
        })
    }
    pub fn matches(&self, engine: &engine::Engine, permit: &Permit, first: &[String]) -> bool {
        self.stamp.registration_stamp() == engine.l2_registration_stamp()
            && self.stamp.privacy_revision == permit.revision
            && self.first == first
            && permit.revocation.is_active()
    }
    pub fn is_pending(&self) -> bool {
        self.waiting || self.pending.is_some()
    }

    pub fn poll(
        &mut self,
        engine: &engine::Engine,
        permit: &Permit,
        slots: u8,
        next: impl Fn() -> u64,
    ) -> bool {
        let now = self.clock.elapsed().as_millis() as u64;
        let generation = Generation::new(self.stamp.generation);
        if self.waiting {
            let budget = ai::SchedulerConfig::default();
            if now >= budget.l2_cloud_debounce_ms() + budget.l2_cloud_request_deadline_ms() {
                self.waiting = false;
                let _ = self.scheduler.cancel_l2();
                return false;
            }
            for effect in self.scheduler.timer_fired(generation, now) {
                if let SchedulerEffect::L2Request {
                    request_id,
                    deadline_ms,
                    payload,
                    ..
                } = effect
                {
                    self.waiting = false;
                    self.stamp = payload.request().clone();
                    if now >= deadline_ms {
                        return false;
                    }
                    let (tx, response) = mpsc::channel();
                    let send = permit.provider.clone();
                    let revocation = permit.revocation.clone();
                    let live = Arc::new(AtomicBool::new(true));
                    let current = live.clone();
                    let clock = self.clock;
                    // Acquire the COM server lease before handing work to another thread.
                    let lease = crate::com::Object::new();
                    if std::thread::Builder::new()
                        .spawn(move || {
                            let _lease = lease;
                            if revocation.is_active()
                                && current.load(Ordering::Acquire)
                                && clock.elapsed().as_millis() < u128::from(deadline_ms)
                            {
                                let _ = tx.send(send(payload.payload().clone()));
                            }
                        })
                        .is_err()
                    {
                        return false;
                    }
                    self.pending = Some(Pending {
                        id: request_id,
                        deadline: deadline_ms,
                        response,
                        live,
                    });
                }
            }
            if self.waiting {
                return true;
            }
        }
        let Some(pending) = self.pending.take() else {
            return false;
        };
        if now >= pending.deadline {
            let _ = self.scheduler.cancel_l2();
            return false;
        }
        let response = match pending.response.try_recv() {
            Ok(Some(response)) => response,
            Err(mpsc::TryRecvError::Empty) => {
                self.pending = Some(pending);
                return true;
            }
            _ => return false,
        };
        let validated = response.validate_locally(
            &self.stamp,
            &self.stamp,
            None,
            &self.first,
            |claim, stamp| engine.prove_l2_candidate_strict(claim, stamp).ok(),
        );
        let Ok(valid) = validated else {
            return false;
        };
        if let Ok(effects) =
            self.scheduler
                .deliver_l2(pending.id, generation, valid.as_result().clone())
        {
            for effect in effects {
                if let SchedulerEffect::L2Result { result, .. } = effect {
                    self.words = result
                        .replacement_candidates
                        .into_iter()
                        .filter(|word| !self.first.contains(&word.text))
                        .take(usize::from(slots.min(2)))
                        .map(|word| SupplementCandidate {
                            token: next(),
                            local_count: self.first.len(),
                            text: word.text.clone(),
                        })
                        .collect();
                }
            }
        }
        false
    }
}
