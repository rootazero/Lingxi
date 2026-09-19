//! `lingxi query`：把按键逐个喂给引擎，打印最后一帧。
use std::path::Path;

use lingxi_engine::{Base, Engine, EngineConfig, Frame, InputScheme, KeyEvent};

use super::CommandResult;

pub fn run(keys: &str, dict: &Path, scheme: &str, limit: usize) -> CommandResult {
    let scheme = InputScheme::by_name(scheme)
        .ok_or_else(|| format!("unknown scheme `{scheme}`; use quanpin or xiaohe"))?;
    let base = Base::open(dict)?;
    let mut engine = Engine::new(base, EngineConfig::new(scheme));
    let mut frame = Frame::default();
    for &key in keys.as_bytes() {
        frame = engine.handle(KeyEvent::Char(key));
    }
    print!("{}", render(&engine, &frame, limit));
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
}
