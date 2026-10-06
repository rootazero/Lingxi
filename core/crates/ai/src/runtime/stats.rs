//! 语音运行时统计与饱和记账。

use crate::{FinalOrigin, ProviderStatus, Source, VoiceState, VoiceStats};

fn increment(counter: &mut u64) {
    *counter = counter.saturating_add(1);
}

pub(crate) fn record_session_started(stats: &mut VoiceStats) {
    increment(&mut stats.sessions_started);
}

pub(crate) fn record_session_terminal(stats: &mut VoiceStats, state: &VoiceState) {
    match state {
        VoiceState::Completed => increment(&mut stats.sessions_completed),
        VoiceState::Cancelled => increment(&mut stats.sessions_cancelled),
        VoiceState::Failed(_) => increment(&mut stats.sessions_failed),
        VoiceState::Idle
        | VoiceState::Preparing
        | VoiceState::Capturing
        | VoiceState::Finalizing => {}
    }
}

pub(crate) fn record_hypothesis(stats: &mut VoiceStats, diverged: bool) {
    if diverged {
        increment(&mut stats.hypotheses_diverged);
    } else {
        increment(&mut stats.hypotheses_applied);
    }
}

pub(crate) fn record_final(stats: &mut VoiceStats, origin: FinalOrigin) {
    match origin {
        FinalOrigin::Recognized => increment(&mut stats.finals_recognized),
        FinalOrigin::PreviewFallback => increment(&mut stats.finals_preview_fallback),
        FinalOrigin::Refined => increment(&mut stats.finals_refined),
        FinalOrigin::RefineFallback => increment(&mut stats.refine_fallbacks),
    }
}

pub(crate) fn record_provider_request(stats: &mut VoiceStats, source: Source) {
    if source == Source::Voice {
        increment(&mut stats.provider_requests);
    }
}

pub(crate) fn record_provider_cancel(stats: &mut VoiceStats, source: Source) {
    if source == Source::Voice {
        increment(&mut stats.provider_cancels);
    }
}

pub(crate) fn record_provider_result(
    stats: &mut VoiceStats,
    source: Source,
    status: &ProviderStatus,
) {
    if source != Source::Voice {
        return;
    }
    match status {
        ProviderStatus::Failed(_) => increment(&mut stats.provider_failures),
        ProviderStatus::TimedOut => increment(&mut stats.provider_timeouts),
        ProviderStatus::Succeeded(_) => {}
    }
}

pub(crate) fn record_audio_frames(stats: &mut VoiceStats, frames: u32, dropped: u32) {
    stats.audio_frames = stats.audio_frames.saturating_add(u64::from(frames));
    stats.audio_frames_dropped = stats
        .audio_frames_dropped
        .saturating_add(u64::from(dropped));
}

pub(crate) fn record_stale_drop(stats: &mut VoiceStats) {
    increment(&mut stats.stale_dropped);
}

pub(crate) fn record_backpressure(stats: &mut VoiceStats) {
    increment(&mut stats.backpressure_rejections);
}

pub(crate) fn record_duplicate(stats: &mut VoiceStats) {
    increment(&mut stats.duplicates_dropped);
}

pub(crate) fn record_privacy_blocked(stats: &mut VoiceStats) {
    increment(&mut stats.privacy_blocked);
}

pub(crate) fn update_peak_requests(stats: &mut VoiceStats, current: usize) {
    let current = u64::try_from(current).unwrap_or(u64::MAX);
    stats.peak_active_requests = stats.peak_active_requests.max(current);
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{FailureCode, VoiceFailure, VoiceStage};

    fn max_stats() -> VoiceStats {
        VoiceStats {
            sessions_started: u64::MAX,
            sessions_completed: u64::MAX,
            sessions_cancelled: u64::MAX,
            sessions_failed: u64::MAX,
            hypotheses_applied: u64::MAX,
            hypotheses_diverged: u64::MAX,
            duplicates_dropped: u64::MAX,
            stale_dropped: u64::MAX,
            backpressure_rejections: u64::MAX,
            provider_requests: u64::MAX,
            provider_cancels: u64::MAX,
            provider_failures: u64::MAX,
            provider_timeouts: u64::MAX,
            privacy_blocked: u64::MAX,
            finals_recognized: u64::MAX,
            finals_preview_fallback: u64::MAX,
            finals_refined: u64::MAX,
            refine_fallbacks: u64::MAX,
            audio_frames: u64::MAX,
            audio_frames_dropped: u64::MAX,
            peak_active_requests: u64::MAX,
        }
    }

    #[test]
    fn every_counter_update_saturates() {
        let expected = max_stats();
        let mut stats = expected;
        let failed = VoiceState::Failed(VoiceFailure::new(
            VoiceStage::Provider,
            FailureCode::new("failed"),
            true,
        ));

        record_session_started(&mut stats);
        record_session_terminal(&mut stats, &VoiceState::Completed);
        record_session_terminal(&mut stats, &VoiceState::Cancelled);
        record_session_terminal(&mut stats, &failed);
        record_hypothesis(&mut stats, false);
        record_hypothesis(&mut stats, true);
        record_duplicate(&mut stats);
        record_stale_drop(&mut stats);
        record_backpressure(&mut stats);
        record_provider_request(&mut stats, Source::Voice);
        record_provider_cancel(&mut stats, Source::Voice);
        record_provider_result(
            &mut stats,
            Source::Voice,
            &ProviderStatus::Failed(FailureCode::new("failed")),
        );
        record_provider_result(&mut stats, Source::Voice, &ProviderStatus::TimedOut);
        record_privacy_blocked(&mut stats);
        record_final(&mut stats, FinalOrigin::Recognized);
        record_final(&mut stats, FinalOrigin::PreviewFallback);
        record_final(&mut stats, FinalOrigin::Refined);
        record_final(&mut stats, FinalOrigin::RefineFallback);
        record_audio_frames(&mut stats, u32::MAX, u32::MAX);
        update_peak_requests(&mut stats, usize::MAX);

        assert_eq!(stats, expected);
    }
}
