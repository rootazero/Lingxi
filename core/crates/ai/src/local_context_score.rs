use crate::constants::{
    LOCAL_CONTEXT_MAX_CONTEXT_SCALARS, LOCAL_CONTEXT_MAX_TEXT_SCALARS, LOCAL_CONTEXT_MIN_MARGIN,
    LOCAL_CONTEXT_MIN_TEXT_SCALARS, LOCAL_CONTEXT_PREVIEW_ITEMS,
};
use crate::types::ContextRecord;

/// Freezes the model window shared by the production FFI path and the offline replay harness.
///
/// The input is the request-window record (already bounded by the host) plus the selected prefix;
/// the frozen model input is their concatenation truncated to the last 64 Unicode scalars.
/// Returns `None` when the frozen window carries no usable context, so callers never score an
/// empty window and never disagree about where the window starts.
pub fn local_context_model_input(context: &ContextRecord, selected_prefix: &str) -> Option<String> {
    let joined: String = context
        .segments
        .iter()
        .map(|segment| segment.text.as_str())
        .chain([selected_prefix])
        .collect();
    let start = joined
        .char_indices()
        .rev()
        .nth(LOCAL_CONTEXT_MAX_CONTEXT_SCALARS - 1)
        .map_or(0, |(index, _)| index);
    let window = joined.get(start..)?.to_owned();
    if window.trim().is_empty() {
        return None;
    }
    Some(window)
}

/// Scores for one candidate in the already-bounded local preview.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct LocalContextScore<'a> {
    pub text: &'a str,
    pub with_context: f32,
    pub without_context: f32,
}

/// Returns the winning index in the supplied preview, without establishing candidate identity or
/// permission. Callers must align scores, cap context to 64 scalars, and skip previews with OOVs.
pub fn local_context_winner(context: &str, scores: &[LocalContextScore<'_>]) -> Option<usize> {
    if context.trim().is_empty()
        || scores.len() < 2
        || scores.len() > LOCAL_CONTEXT_PREVIEW_ITEMS
        || scores
            .iter()
            .any(|score| !score.with_context.is_finite() || !score.without_context.is_finite())
        || scores.iter().enumerate().any(|(index, score)| {
            scores
                .iter()
                .take(index)
                .any(|previous| previous.text == score.text)
        })
    {
        return None;
    }

    let original = scores.first()?;
    let text_len = original.text.chars().count();
    if !(LOCAL_CONTEXT_MIN_TEXT_SCALARS..=LOCAL_CONTEXT_MAX_TEXT_SCALARS).contains(&text_len) {
        return None;
    }

    let mut winner_index = 0;
    let mut winner_score = original.with_context;
    for (index, candidate) in scores.iter().enumerate().skip(1) {
        if candidate.text.chars().count() == text_len && candidate.with_context > winner_score {
            winner_index = index;
            winner_score = candidate.with_context;
        }
    }
    if winner_index == 0 {
        return None;
    }

    let best_rival = scores
        .iter()
        .enumerate()
        .filter(|(index, candidate)| {
            *index != winner_index && candidate.text.chars().count() == text_len
        })
        .map(|(_, candidate)| f64::from(candidate.with_context))
        .max_by(f64::total_cmp)?;
    let margin = f64::from(winner_score) - best_rival;
    let context_delta = f64::from(winner_score) - f64::from(original.with_context);
    let empty_delta =
        f64::from(scores[winner_index].without_context) - f64::from(original.without_context);
    let context_gain = context_delta - empty_delta;
    let max_f32 = f64::from(f32::MAX);

    if !margin.is_finite()
        || margin > max_f32
        || margin < LOCAL_CONTEXT_MIN_MARGIN
        || !context_delta.is_finite()
        || context_delta.abs() > max_f32
        || !empty_delta.is_finite()
        || empty_delta.abs() > max_f32
        || !context_gain.is_finite()
        || context_gain.abs() > max_f32
        || context_gain <= 0.0
    {
        return None;
    }

    Some(winner_index)
}

#[cfg(test)]
mod tests {
    use super::{LocalContextScore, local_context_model_input, local_context_winner};
    use crate::types::{ContextRecord, ContextSegment};

    fn record(texts: &[&str]) -> ContextRecord {
        ContextRecord {
            segments: texts
                .iter()
                .enumerate()
                .map(|(index, text)| ContextSegment {
                    segment_id: index as u64 + 1,
                    text: (*text).to_owned(),
                })
                .collect(),
        }
    }

    fn score(text: &str, with_context: f32, without_context: f32) -> LocalContextScore<'_> {
        LocalContextScore {
            text,
            with_context,
            without_context,
        }
    }

    #[test]
    fn promotes_clear_contextual_winner() {
        let scores = [
            score("原词", -4.0, -2.0),
            score("新词", -1.0, -2.0),
            score("他词", -5.0, -4.0),
        ];
        assert_eq!(local_context_winner("前文", &scores), Some(1));

        let tied = [score("原词", -1.0, -2.0), score("新词", -1.0, -2.0)];
        assert_eq!(local_context_winner("前文", &tied), None);

        let original_wins = [score("原词", -1.0, -2.0), score("新词", -2.0, -2.0)];
        assert_eq!(local_context_winner("前文", &original_wins), None);
    }

    #[test]
    fn compares_every_same_length_rival() {
        let close_rival = [
            score("原词", -8.0, -5.0),
            score("新词", -1.0, -1.0),
            score("他词", -1.1, -5.0),
        ];
        assert_eq!(local_context_winner("前文", &close_rival), None);

        let different_length_high_score = [
            score("原词", -4.0, -4.0),
            score("新词", -1.0, -2.0),
            score("长词候选", 100.0, 100.0),
        ];
        assert_eq!(
            local_context_winner("前文", &different_length_high_score),
            Some(1)
        );

        // Only the supplied 12-item window participates; an omitted rival is not added.
        let window = [
            score("原词", -5.0, -3.0),
            score("新词", -1.0, -3.0),
            score("甲词", -4.0, -3.0),
            score("乙词", -4.0, -3.0),
            score("丙词", -4.0, -3.0),
            score("丁词", -4.0, -3.0),
            score("戊词", -4.0, -3.0),
            score("己词", -4.0, -3.0),
            score("庚词", -4.0, -3.0),
            score("辛词", -4.0, -3.0),
            score("壬词", -4.0, -3.0),
            score("癸词", -4.0, -3.0),
            score("窗外", -0.5, -3.0),
        ];
        assert_eq!(local_context_winner("前文", &window[..12]), Some(1));
        assert_eq!(local_context_winner("前文", &window), None);
    }

    #[test]
    fn requires_positive_context_gain() {
        let negative_gain = [score("原词", -4.0, -5.0), score("新词", -1.0, -1.0)];
        assert_eq!(local_context_winner("前文", &negative_gain), None);

        let zero_gain = [score("原词", -4.0, -4.0), score("新词", -1.0, -1.0)];
        assert_eq!(local_context_winner("前文", &zero_gain), None);

        let exact_margin = [score("原词", -3.0, -4.0), score("新词", -1.0, -3.5)];
        assert_eq!(local_context_winner("前文", &exact_margin), Some(1));
    }

    #[test]
    fn rejects_empty_context_and_invalid_window_sizes() {
        let valid = [score("原词", -4.0, -3.0), score("新词", -1.0, -3.0)];
        assert_eq!(local_context_winner("", &valid), None);
        assert_eq!(local_context_winner(" \n\u{3000}", &valid), None);
        assert_eq!(local_context_winner("前文", &[]), None);
        assert_eq!(local_context_winner("前文", &valid[..1]), None);

        let texts = [
            "甲词", "乙词", "丙词", "丁词", "戊词", "己词", "庚词", "辛词", "壬词", "癸词", "子词",
            "丑词", "寅词",
        ];
        let too_many: Vec<_> = texts.iter().map(|text| score(text, -2.0, -3.0)).collect();
        assert_eq!(local_context_winner("前文", &too_many), None);
    }

    #[test]
    fn accepts_only_one_to_four_scalar_candidate_texts() {
        let one_scalar = [score("甲", -4.0, -3.0), score("乙", -1.0, -3.0)];
        assert_eq!(local_context_winner("前文", &one_scalar), Some(1));

        let four_scalars = [score("甲乙丙丁", -4.0, -3.0), score("戊己庚辛", -1.0, -3.0)];
        assert_eq!(local_context_winner("前文", &four_scalars), Some(1));

        let empty_original = [score("", -4.0, -3.0), score("甲", -1.0, -3.0)];
        assert_eq!(local_context_winner("前文", &empty_original), None);

        let five_scalars = [
            score("甲乙丙丁戊", -4.0, -3.0),
            score("己庚辛壬癸", -1.0, -3.0),
        ];
        assert_eq!(local_context_winner("前文", &five_scalars), None);
    }

    #[test]
    fn rejects_non_finite_scores_and_extreme_arithmetic() {
        for invalid in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY] {
            let non_finite_with_context = [score("原词", -4.0, -3.0), score("新词", invalid, -3.0)];
            assert_eq!(local_context_winner("前文", &non_finite_with_context), None);

            let non_finite_without_context =
                [score("原词", -4.0, -3.0), score("新词", -1.0, invalid)];
            assert_eq!(
                local_context_winner("前文", &non_finite_without_context),
                None
            );
        }

        let extreme = [score("原词", -f32::MAX, 0.0), score("新词", f32::MAX, 0.0)];
        assert_eq!(local_context_winner("前文", &extreme), None);
    }

    #[test]
    fn model_input_joins_segments_and_prefix_without_separator() {
        assert_eq!(
            local_context_model_input(&record(&["前文", "，乙"]), "丙"),
            Some("前文，乙丙".to_owned())
        );
        assert_eq!(
            local_context_model_input(&record(&[]), "前缀"),
            Some("前缀".to_owned())
        );
    }

    #[test]
    fn model_input_keeps_the_last_sixty_four_unicode_scalars() {
        let long = format!("{}，😀！", "甲".repeat(70));
        let window = local_context_model_input(&record(&[&long]), "").unwrap();
        assert_eq!(window, format!("{}，😀！", "甲".repeat(61)));
        // The cut lands on a scalar boundary, never inside a surrogate pair.
        assert_eq!(window.chars().count(), 64);
        assert!(window.is_char_boundary(window.len()));
    }

    #[test]
    fn model_input_counts_scalars_not_bytes_or_graphemes() {
        // A combining mark and a non-BMP scalar each count as one scalar.
        let window = local_context_model_input(&record(&["é", "😀"]), "").unwrap();
        assert_eq!(window, "é😀");
        assert_eq!(window.chars().count(), 2);
    }

    #[test]
    fn model_input_rejects_empty_and_blank_windows() {
        assert_eq!(local_context_model_input(&record(&[]), ""), None);
        assert_eq!(
            local_context_model_input(&record(&["  \n\u{3000}"]), ""),
            None
        );
        assert_eq!(local_context_model_input(&record(&[""]), ""), None);
    }

    #[test]
    fn rejects_duplicate_candidate_text() {
        let duplicate = [score("同词", -4.0, -3.0), score("同词", -1.0, -3.0)];
        assert_eq!(local_context_winner("前文", &duplicate), None);
    }
}
