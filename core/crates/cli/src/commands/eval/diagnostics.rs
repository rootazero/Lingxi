use super::{metrics, set::Case};
use engine::{Engine, Frame, KeyEvent, SelectionIntent};
use serde::Serialize;
use serde_json::{Value, json};

#[derive(Serialize)]
pub(super) struct CandidateObservation {
    target_rank: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    auxiliary: Option<AuxiliaryObservation>,
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum AuxiliaryStatus {
    Filtered,
    ZeroResults,
    MissingResource,
    NotEntered,
}

impl AuxiliaryStatus {
    fn evaluated(self) -> bool {
        matches!(self, Self::Filtered | Self::ZeroResults)
    }
}

#[derive(Serialize)]
struct AuxiliaryObservation {
    code: String,
    status: AuxiliaryStatus,
    target_rank: Option<usize>,
}

pub(super) fn observe(
    engine: &Engine,
    frame: &Frame,
    pinyin_len: usize,
    reference: &str,
) -> CandidateObservation {
    let target_rank = frame
        .candidates
        .iter()
        .position(|candidate| {
            usize::from(candidate.key_span) == pinyin_len
                && engine.resolve(&candidate.text) == reference
        })
        .map(|index| index + 1);
    CandidateObservation {
        target_rank,
        auxiliary: None,
    }
}

pub(super) fn apply_auxiliary(
    engine: &mut Engine,
    code: &str,
    mut handle: impl FnMut(&mut Engine, KeyEvent, bool) -> Frame,
) -> (AuxiliaryStatus, Option<Frame>) {
    let snapshot = engine.auxiliary_snapshot();
    if !snapshot.available {
        return (AuxiliaryStatus::MissingResource, None);
    }
    handle(engine, KeyEvent::Char(snapshot.trigger), false);
    if !engine.auxiliary_snapshot().active {
        return (AuxiliaryStatus::NotEntered, None);
    }
    let frame = code
        .bytes()
        .enumerate()
        .fold(Frame::default(), |_, (index, key)| {
            handle(engine, KeyEvent::Char(key), index + 1 == code.len())
        });
    let status = if frame.candidates.is_empty() {
        AuxiliaryStatus::ZeroResults
    } else {
        AuxiliaryStatus::Filtered
    };
    (status, Some(frame))
}

pub(super) fn replay(
    engine: &mut Engine,
    case: &Case,
    hypothesis: &str,
) -> Result<CandidateObservation, String> {
    engine.reset();
    let keys = &case.keys;
    let handle = |engine: &mut Engine, event, observed| {
        if observed {
            engine.handle_with_all_candidates(event, SelectionIntent::Passive)
        } else {
            engine.handle(event)
        }
    };
    let frame = keys
        .bytes()
        .enumerate()
        .fold(Frame::default(), |_, (index, key)| {
            handle(engine, KeyEvent::Char(key), index + 1 == keys.len())
        });
    if super::first_full_span(engine, &frame, keys.len()) != hypothesis {
        return Err(format!(
            "line {}: ordinary and diagnostic frames disagree at candidate index 0",
            case.line
        ));
    }
    let mut observation = observe(engine, &frame, keys.len(), &case.sentence);
    if let Some(code) = &case.auxiliary_code {
        let (status, filtered) = apply_auxiliary(engine, code, handle);
        observation.auxiliary = Some(AuxiliaryObservation {
            code: code.clone(),
            status,
            target_rank: filtered
                .as_ref()
                .and_then(|frame| observe(engine, frame, keys.len(), &case.sentence).target_rank),
        });
    }
    Ok(observation)
}

pub(super) fn totals(pass: &super::Pass) -> Value {
    let observations: Vec<_> = pass
        .cases
        .iter()
        .filter_map(|case| case.diagnostics.as_ref())
        .collect();
    let at_k = |k| {
        let mut evaluated = 0;
        let mut hits = 0;
        for row in observations.iter().filter(|row| row.auxiliary.is_none()) {
            evaluated += 1;
            hits += usize::from(row.target_rank.is_some_and(|rank| rank <= k));
        }
        json!({"hits":hits,"evaluated":evaluated})
    };
    let mut evaluated = 0;
    let mut selectable = 0;
    let mut visible_before = [0, 0];
    let mut absent_before = [0, 0];
    let mut missing_resource = 0;
    let mut not_entered = 0;
    let mut zero_results = 0;
    for row in &observations {
        let Some(auxiliary) = &row.auxiliary else {
            continue;
        };
        missing_resource += usize::from(auxiliary.status == AuxiliaryStatus::MissingResource);
        not_entered += usize::from(auxiliary.status == AuxiliaryStatus::NotEntered);
        zero_results += usize::from(auxiliary.status == AuxiliaryStatus::ZeroResults);
        if auxiliary.status.evaluated() {
            let hit = usize::from(auxiliary.target_rank.is_some());
            evaluated += 1;
            selectable += hit;
            let visibility = if row.target_rank.is_some() {
                &mut visible_before
            } else {
                &mut absent_before
            };
            visibility[0] += 1;
            visibility[1] += hit;
        }
    }
    let latency = |samples: &[u32]| {
        json!({
            "samples": samples.len(),
            "p50_us": metrics::percentile(samples, 50.0),
            "p95_us": metrics::percentile(samples, 95.0),
            "p99_us": metrics::percentile(samples, 99.0),
        })
    };
    json!({"top_3":at_k(3), "top_5":at_k(5), "top_10":at_k(10),
        "auxiliary":{"selectable":selectable,"evaluated":evaluated,"zero_results":zero_results,
            "missing_resource":missing_resource,"not_entered":not_entered,
            "visible_before":{"evaluated":visible_before[0],"selectable":visible_before[1]},
            "absent_before":{"evaluated":absent_before[0],"selectable":absent_before[1]}},
        "latency":{"typing":latency(&pass.stats.latencies_us),"auxiliary":latency(&pass.stats.auxiliary_latencies_us),
            "commit":latency(&pass.stats.commit_latencies_us)}})
}

#[cfg(test)]
mod tests {
    #[test]
    fn rank_does_not_compact_away_partial_spans() -> Result<(), engine::Error> {
        let mut engine = engine::Engine::new(
            engine::Base::from_tsv("星\txing\t100\n醒\txing\t50\n")?,
            engine::EngineConfig::default(),
        );
        let frame = b"xing"
            .iter()
            .copied()
            .fold(engine::Frame::default(), |_, key| {
                engine.handle(engine::KeyEvent::Char(key))
            });
        let mut frame = frame;
        assert_eq!(engine.resolve(&frame.candidates[0].text), "星");
        frame.candidates[0].key_span = 1;
        assert_eq!(super::observe(&engine, &frame, 4, "星").target_rank, None);
        assert_eq!(
            super::observe(&engine, &frame, 4, "醒").target_rank,
            Some(2)
        );
        Ok(())
    }
}
