//! `lingxi query`：把按键逐个喂给引擎，打印最后一帧；`--explain` 再打印分数拆解。
use std::path::Path;

#[cfg(test)]
use engine::Base;
use engine::{Engine, EngineConfig, Explain, Frame, InputScheme, KeyEvent};

use super::CommandResult;
use crate::tune;

/// Resources `lingxi query` loads: base dictionary, optional domain and English resource.
pub struct Resources<'a> {
    pub dict: &'a Path,
    pub domain: Option<&'a Path>,
    /// `english-words.tsv`; its sibling `levels-en.tsv` loads too, as in the host.
    pub english: Option<&'a Path>,
}

pub fn run(
    keys: &str,
    resources: Resources<'_>,
    scheme: &str,
    limit: usize,
    tunes: &[String],
    explain: bool,
) -> CommandResult {
    let scheme = InputScheme::by_name(scheme)
        .ok_or_else(|| format!("unknown scheme `{scheme}`; use quanpin or xiaohe"))?;
    let config = tune::apply(EngineConfig::new(scheme), tunes)?;
    let mut base = super::base::open(resources.dict, resources.domain)?;
    if let Some(path) = resources.english {
        base = base.with_english_path(path);
    }
    let mut engine = Engine::new(base, config);
    let mut frame = Frame::default();
    for &key in keys.as_bytes() {
        frame = engine.handle(KeyEvent::Char(key));
    }
    print!("{}", render(&engine, &frame, limit));
    if explain {
        print!("{}", render_explain(&engine.explain()));
    }
    Ok(())
}

pub fn render(engine: &Engine, frame: &Frame, limit: usize) -> String {
    let preedit: Vec<&str> = frame.preedit.iter().map(|s| s.text.as_str()).collect();
    let mut out = format!("preedit: {}\n", preedit.join(" "));
    if frame.candidates.is_empty() {
        out.push_str("(no candidates)\n");
    }
    for (index, candidate) in frame.candidates.iter().take(limit).enumerate() {
        out.push_str(&format!(
            "{}. {}  [{} keys]\n",
            index + 1,
            engine.resolve(&candidate.text),
            candidate.key_span
        ));
    }
    if frame.candidates.len() > limit || frame.has_more {
        out.push_str("...\n");
    }
    out
}

pub fn render_explain(explain: &Explain) -> String {
    let mut out = String::from("explain:\n");
    for arc in &explain.chosen {
        out.push_str(&format!(
            "  {}  [{}..{}]  unigram {:.2}  spelling {:.2}  transition {:.2}  total {:.2}\n",
            arc.text,
            arc.key_range.0,
            arc.key_range.1,
            arc.unigram,
            arc.spelling,
            arc.transition,
            arc.total
        ));
    }
    if explain.losers.is_empty() {
        out.push_str("losers: (none)\n");
    } else {
        out.push_str("losers:\n");
        for (text, score) in &explain.losers {
            out.push_str(&format!("  {text}  {score:.2}\n"));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = include_str!("../../../../assets/sample/sample.tsv");

    #[test]
    fn renders_numbered_candidates() {
        let mut engine = Engine::new(
            Base::from_tsv(SAMPLE).unwrap(),
            EngineConfig::new(InputScheme::by_name("xiaohe").unwrap()),
        );
        let mut frame = Frame::default();
        for key in b"hcde" {
            frame = engine.handle(KeyEvent::Char(*key));
        }
        let text = render(&engine, &frame, 2);
        assert_eq!(
            text,
            "preedit: hc de\n1. 好的  [4 keys]\n2. 好得  [4 keys]\n...\n"
        );
    }

    #[test]
    fn renders_empty_frame() {
        let engine = Engine::new(Base::from_tsv(SAMPLE).unwrap(), EngineConfig::default());
        assert_eq!(
            render(&engine, &Frame::default(), 5),
            "preedit: \n(no candidates)\n"
        );
    }

    #[test]
    fn renders_explain_with_and_without_losers() {
        let explain = Explain {
            chosen: vec![engine::ArcTrace {
                text: "我".into(),
                key_range: (0, 2),
                unigram: -2.8,
                transition: -1.0,
                spelling: 0.0,
                total: -1.0,
            }],
            losers: vec![],
        };
        assert_eq!(
            render_explain(&explain),
            "explain:\n  我  [0..2]  unigram -2.80  spelling 0.00  transition -1.00  total -1.00\nlosers: (none)\n"
        );
    }

    #[test]
    fn exact_arcs_render_spelling_as_zero_not_negative_zero() {
        let mut engine = Engine::new(Base::from_tsv(SAMPLE).unwrap(), EngineConfig::default());
        for key in b"woshi" {
            engine.handle(KeyEvent::Char(*key));
        }
        let text = render_explain(&engine.explain());
        assert_eq!(text.matches("spelling 0.00").count(), 2, "{text}");
        assert!(!text.contains("-0.00"), "{text}");
    }
}
