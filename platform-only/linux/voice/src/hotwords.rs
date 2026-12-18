//! Turns user words into pre-tokenized sherpa-onnx hotword lines.
//!
//! sherpa-onnx drops *every* hotword when a single line contains an unknown token, so each
//! word is tokenized here against the model's own `tokens.txt` and skipped when it cannot be.
//! X-ASR's BPE treats every CJK character as a word of its own (`灵犀` → `▁灵 ▁犀`), and
//! greedy longest match over the vocabulary reproduces SentencePiece's split of Latin words
//! (`Rust` → `▁ R us t`); README lists the check. Lines starting with `▁` whose tokens are
//! all in the vocabulary are used by sherpa-onnx as is, so no BPE model file is needed.

use std::collections::HashSet;

const WORD_START: char = '\u{2581}';
/// Bounds the per-session context graph; a personal lexicon beyond this is truncated.
pub const MAX_WORDS: usize = 1_000;
const MAX_CHARS: usize = 32;

pub struct Vocabulary(HashSet<String>);

impl Vocabulary {
    /// Reads `tokens.txt`: one `piece id` pair per line.
    pub fn parse(tokens: &str) -> Self {
        Self(
            tokens
                .lines()
                .filter_map(|line| line.split_whitespace().next())
                .map(str::to_owned)
                .collect(),
        )
    }

    /// One line per usable word, in input order.
    pub fn encode(&self, words: &[String]) -> String {
        words
            .iter()
            .take(MAX_WORDS)
            .filter_map(|word| self.encode_word(word))
            .collect::<Vec<_>>()
            .join("\n")
    }

    fn encode_word(&self, word: &str) -> Option<String> {
        // `:` starts a per-line boost score in sherpa's hotword syntax.
        if word.chars().count() > MAX_CHARS || word.chars().any(|c| c == ':' || c.is_control()) {
            return None;
        }
        let mut pieces = Vec::new();
        for part in words(word) {
            self.greedy(&format!("{WORD_START}{part}"), &mut pieces)?;
        }
        (!pieces.is_empty()).then(|| pieces.join(" "))
    }

    fn greedy(&self, mut rest: &str, out: &mut Vec<String>) -> Option<()> {
        while !rest.is_empty() {
            let end = rest
                .char_indices()
                .map(|(at, c)| at + c.len_utf8())
                .rev()
                .find(|&end| self.0.contains(&rest[..end]))?;
            out.push(rest[..end].to_owned());
            rest = &rest[end..];
        }
        Some(())
    }
}

/// Splits on whitespace and around each CJK ideograph: `灵犀Rust 1` → `灵`, `犀`, `Rust`, `1`.
fn words(text: &str) -> Vec<&str> {
    let mut out = Vec::new();
    for run in text.split_whitespace() {
        let mut start = 0;
        for (at, c) in run.char_indices() {
            if is_ideograph(c) {
                if start < at {
                    out.push(&run[start..at]);
                }
                out.push(&run[at..at + c.len_utf8()]);
                start = at + c.len_utf8();
            }
        }
        if start < run.len() {
            out.push(&run[start..]);
        }
    }
    out
}

fn is_ideograph(c: char) -> bool {
    matches!(c as u32, 0x3400..=0x4DBF | 0x4E00..=0x9FFF | 0xF900..=0xFAFF | 0x20000..=0x3134F)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn vocabulary() -> Vocabulary {
        Vocabulary::parse(
            "<blk> 0\n▁ 1\nR 2\nus 3\nt 4\n▁灵 5\n▁犀 6\n▁he 7\nll 8\no 9\n▁world 10\n▁火 11\n",
        )
    }

    fn owned(words: &[&str]) -> Vec<String> {
        words.iter().map(|w| (*w).to_owned()).collect()
    }

    #[test]
    fn cjk_characters_and_latin_words_become_vocabulary_pieces() {
        let v = vocabulary();
        assert_eq!(
            v.encode(&owned(&["灵犀", "Rust", "hello world", "灵犀Rust"])),
            "▁灵 ▁犀\n▁ R us t\n▁he ll o ▁world\n▁灵 ▁犀 ▁ R us t"
        );
    }

    #[test]
    fn words_with_unknown_pieces_are_dropped_alone() {
        let v = vocabulary();
        assert_eq!(
            v.encode(&owned(&["火锅", "Rust", "", "  ", "R:2"])),
            "▁ R us t"
        );
        assert_eq!(v.encode(&owned(&["火锅"])), "");
        let long = "灵".repeat(MAX_CHARS + 1);
        assert_eq!(v.encode(&[long]), "");
    }

    #[test]
    fn lexicon_is_truncated() {
        let v = vocabulary();
        let many = vec!["Rust".to_owned(); MAX_WORDS + 5];
        assert_eq!(v.encode(&many).lines().count(), MAX_WORDS);
    }

    #[test]
    fn splitting_isolates_ideographs() {
        assert_eq!(words(" 灵犀Rust  1 "), ["灵", "犀", "Rust", "1"]);
        assert_eq!(words("a灵b"), ["a", "灵", "b"]);
    }
}
