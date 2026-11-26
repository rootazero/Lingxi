//! Development-only inventory of direct word-bigram evidence on known input cases.
//! This does not run or calibrate a promotion policy and does not accept host text.

use std::path::PathBuf;

use engine::{
    Base, CandidateKind, Engine, EngineConfig, InputScheme, KeyEvent, SelectionIntent, TextRef,
};

struct Case {
    previous_word: &'static str,
    keys: &'static str,
    intended: &'static str,
}

const CASES: &[Case] = &[
    Case {
        previous_word: "起床",
        keys: "la",
        intended: "啦",
    },
    Case {
        previous_word: "参考",
        keys: "shili",
        intended: "示例",
    },
    Case {
        previous_word: "历史",
        keys: "shili",
        intended: "史例",
    },
    Case {
        previous_word: "经济",
        keys: "xingwei",
        intended: "行为",
    },
    Case {
        previous_word: "温度",
        keys: "sheshidu",
        intended: "摄氏度",
    },
];

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let path = std::env::args_os()
        .nth(1)
        .map(PathBuf::from)
        .ok_or("usage: windows_lx_l2_probe PATH_TO_BASE_LX")?;
    // Re-open the same immutable resource for the independent baseline engine.
    let base = Base::open(&path)?;
    let model = base.lm.as_ref().ok_or("base has no word-bigram model")?;
    println!(
        "model word_count={} pair_count={}",
        model.word_count(),
        model.pair_count()
    );
    let mut config = EngineConfig::new(InputScheme::QuanPin);
    config.max_candidates = 12;
    let mut engine = Engine::new(Base::open(&path)?, config);

    for case in CASES {
        let previous: Vec<_> = base
            .dict
            .entries()
            .filter(|entry| entry.text == case.previous_word)
            .map(|entry| entry.id)
            .collect();
        let mut frame = engine.handle(KeyEvent::Escape);
        for key in case.keys.bytes() {
            frame =
                engine.handle_with_all_candidates(KeyEvent::Char(key), SelectionIntent::Passive);
        }
        println!(
            "case {} + {} → {}; previous_word_ids={}",
            case.previous_word,
            case.keys,
            case.intended,
            previous.len()
        );
        for (index, candidate) in frame.candidates.iter().take(12).enumerate() {
            let text = engine.resolve(&candidate.text);
            let (unigram, context, start) = match candidate.text {
                TextRef::Static { word_id }
                    if matches!(candidate.kind, CandidateKind::Word | CandidateKind::Char) =>
                {
                    (
                        base.dict.logp(word_id),
                        previous
                            .iter()
                            .map(|prev| model.bigram(*prev, word_id))
                            .collect::<Vec<_>>(),
                        model.start_bigram(word_id),
                    )
                }
                _ => (None, Vec::new(), None),
            };
            println!(
                "  {:>2} {text} {:?} span={} unigram={unigram:?} context={context:?} start={start:?}",
                index + 1,
                candidate.kind,
                candidate.key_span
            );
        }
    }
    Ok(())
}
