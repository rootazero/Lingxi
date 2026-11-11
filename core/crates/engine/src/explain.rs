//! `query --explain`：中选路径逐弧分数拆解（词、键区间、一元、拼写惩罚、转移、累计）与 ≤ N 条落选整句。
//! 中选路径就是候选首位的整句（空格上屏的那条），由 `sentences` 的分层排序决定，不一定分数最高。
use crate::candidates::sentence::sentences;
use crate::lattice::{Lattice, Trace};
use crate::lexicon::Lexicon;
use crate::scorer::{Context, Scorer};

#[derive(Clone, Debug, PartialEq)]
pub struct ArcTrace {
    pub text: String,
    /// 在剩余键上的 [起, 止)。
    pub key_range: (u16, u16),
    pub unigram: f32,
    /// 含拼写惩罚的转移分。
    pub transition: f32,
    /// 该弧的拼写惩罚（已计入 `transition`）；占位弧为 0。
    pub spelling: f32,
    pub total: f32,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Explain {
    pub chosen: Vec<ArcTrace>,
    /// 落选的全覆盖整句（文本, 总分），按文本去重、分数降序；可能有分数高于中选的。
    pub losers: Vec<(String, f32)>,
}

pub(crate) fn explain(
    lattice: &Lattice,
    scorer: &Scorer<'_>,
    keys: &[u8],
    sentence_limit: usize,
    max_losers: usize,
) -> Explain {
    let lexicon = scorer.lexicon();
    // 与候选列表同一选法：`sentences` 按文本去重取前 K 条再分层排序，首条即中选
    let Some(chosen_text) = sentences(lattice, &lexicon, keys, sentence_limit)
        .into_iter()
        .next()
        .map(|s| s.text)
    else {
        return Explain::default();
    };
    let traces = lattice.best_traces(usize::MAX);
    // `sentences` 按文本去重时保留分数最高的那条 trace，这里同样取同文本的第一条
    let Some(chosen_trace) = traces
        .iter()
        .find(|t| trace_text(t, &lexicon, keys) == chosen_text)
    else {
        return Explain::default();
    };
    let chosen = trace_arcs(chosen_trace, lattice.context(), scorer, &lexicon, keys);
    let mut losers: Vec<(String, f32)> = Vec::new();
    for trace in &traces {
        let text = trace_text(trace, &lexicon, keys);
        if text == chosen_text || losers.iter().any(|(t, _)| *t == text) {
            continue;
        }
        losers.push((text, trace.score));
        if losers.len() >= max_losers {
            break;
        }
    }
    Explain { chosen, losers }
}

fn trace_arcs(
    trace: &Trace<'_>,
    initial: Context,
    scorer: &Scorer<'_>,
    lexicon: &Lexicon<'_>,
    keys: &[u8],
) -> Vec<ArcTrace> {
    let mut ctx = initial;
    let mut total = 0.0;
    let mut out = Vec::with_capacity(trace.arcs.len());
    for arc in &trace.arcs {
        let (text, unigram, transition, spelling) = match arc.word {
            Some(word) => {
                let t = scorer.breakdown(ctx, word, &arc.spelling);
                ctx = Context::Word(word);
                let text = lexicon.text(word).unwrap_or("").to_string();
                (text, t.unigram, t.score, t.spelling)
            }
            None => (
                raw(keys, arc.start, arc.end),
                0.0,
                scorer.transition(ctx, arc),
                0.0,
            ),
        };
        total += transition;
        out.push(ArcTrace {
            text,
            key_range: (clamp(arc.start), clamp(arc.end)),
            unigram,
            transition,
            spelling,
            total,
        });
    }
    out
}

fn trace_text(trace: &Trace<'_>, lexicon: &Lexicon<'_>, keys: &[u8]) -> String {
    trace
        .arcs
        .iter()
        .map(|arc| match arc.word {
            Some(word) => lexicon.text(word).unwrap_or("").to_string(),
            None => raw(keys, arc.start, arc.end),
        })
        .collect()
}

fn raw(keys: &[u8], start: usize, end: usize) -> String {
    String::from_utf8_lossy(keys.get(start..end).unwrap_or(&[])).into_owned()
}

fn clamp(n: usize) -> u16 {
    u16::try_from(n).unwrap_or(u16::MAX)
}

#[cfg(test)]
mod tests {
    use crate::config::EngineConfig;
    use crate::engine::Engine;
    use crate::testkit::sample_base_with_lm;
    use crate::types::KeyEvent;
    use pinyin::InputScheme;

    fn typed(keys: &str) -> Engine {
        let mut engine = Engine::new(
            sample_base_with_lm(),
            EngineConfig {
                correction_enabled: false,
                ..EngineConfig::default()
            },
        );
        for &k in keys.as_bytes() {
            engine.handle(KeyEvent::Char(k));
        }
        engine
    }

    #[test]
    fn chosen_path_breakdown_and_losers() {
        let engine = typed("woxian");
        let explain = engine.explain();
        let texts: Vec<&str> = explain.chosen.iter().map(|a| a.text.as_str()).collect();
        assert_eq!(texts, ["我", "线"]);
        assert_eq!(explain.chosen[0].key_range, (0, 2));
        assert_eq!(explain.chosen[1].key_range, (2, 6));
        assert!((explain.chosen[0].transition + 1.0).abs() < 0.01);
        assert!((explain.chosen[1].total + 1.2).abs() < 0.02);
        assert!(explain.chosen[1].unigram < 0.0);
        assert!(
            explain.losers.iter().any(|(t, _)| t == "我先"),
            "{:?}",
            explain.losers
        );
        assert!(explain.losers.len() <= 5);
        assert!(explain.losers.windows(2).all(|w| w[0].1 >= w[1].1));
    }

    #[test]
    fn placeholder_arc_shows_raw_letter() {
        let engine = typed("woiai");
        let explain = engine.explain();
        assert_eq!(explain.chosen[1].text, "i");
        assert_eq!(explain.chosen[1].transition, -30.0);
        assert_eq!(explain.chosen[1].unigram, 0.0);
        assert_eq!(explain.chosen[1].spelling, 0.0);
    }

    #[test]
    fn abbreviated_arc_reports_its_spelling_penalty() {
        let engine = typed("nih");
        let explain = engine.explain();
        assert_eq!(explain.chosen.len(), 1);
        assert_eq!(explain.chosen[0].text, "你好");
        let penalty = EngineConfig::default().abbrev_penalty;
        assert!((explain.chosen[0].spelling - penalty).abs() < 1e-5);
        assert!((explain.chosen[0].transition - (-1.2 + penalty)).abs() < 0.01);
    }

    #[test]
    fn empty_composition_explains_nothing() {
        let engine = Engine::new(sample_base_with_lm(), EngineConfig::default());
        assert_eq!(engine.explain(), super::Explain::default());
    }

    #[test]
    fn chosen_is_the_first_candidate_not_the_top_score() {
        // 简拼惩罚置 0：「大道安的」分最高但含简拼，候选首位是全精确的「大胆的」；
        // explain 的中选必须与候选首位（空格上屏的那条）一致，最高分那条进落选。
        let config = EngineConfig {
            abbrev_penalty: 0.0,
            ..EngineConfig::new(InputScheme::QuanPin)
        };
        let mut engine = Engine::new(sample_base_with_lm(), config);
        for &k in b"dadande" {
            engine.handle(KeyEvent::Char(k));
        }
        let frame = engine.frame();
        let first = engine.resolve(&frame.candidates[0].text);
        let explain = engine.explain();
        let chosen: String = explain.chosen.iter().map(|a| a.text.as_str()).collect();
        assert_eq!(chosen, first);
        assert_eq!(chosen, "大胆的");
        assert!(
            explain.losers.iter().any(|(t, _)| t == "大道安的"),
            "{:?}",
            explain.losers
        );
        assert!(explain.losers.iter().all(|(t, _)| *t != chosen));
    }
}
