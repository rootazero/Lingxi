//! 一元最大概率切词：词表给每个文本一个对数概率，Viterbi 选总分最高的切分。
//! 单字不在词表里的字是边界（`Token::Break`），二元不跨越它。
use foldhash::{HashMap, HashSet};

use crate::vocab::VocabEntry;

pub const MAX_WORD_CHARS: usize = 8;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Token<'a> {
    Word(&'a str),
    Break,
}

pub struct Lexicon {
    /// 文本 → (id, 对数概率)。
    words: HashMap<Box<str>, (u32, f32)>,
    texts: Vec<Box<str>>,
    /// 以该字开头的最长词的字数；只收单字本身在词表里的字。
    max_len: HashMap<char, u8>,
    /// Every two-character prefix of a multi-character dictionary entry.
    two_char_prefixes: HashSet<(char, char)>,
}

impl Lexicon {
    pub fn new(words: impl IntoIterator<Item = (String, f32)>) -> Lexicon {
        let mut map: HashMap<Box<str>, (u32, f32)> = HashMap::default();
        let mut texts: Vec<Box<str>> = Vec::new();
        for (text, logp) in words {
            match map.get_mut(text.as_str()) {
                Some(slot) => slot.1 = logp,
                None => {
                    let id = texts.len() as u32;
                    texts.push(text.clone().into_boxed_str());
                    map.insert(text.into_boxed_str(), (id, logp));
                }
            }
        }
        let mut max_len: HashMap<char, u8> = HashMap::default();
        for text in &texts {
            let mut chars = text.chars();
            if let (Some(first), None) = (chars.next(), chars.next()) {
                max_len.insert(first, 1);
            }
        }
        for text in &texts {
            let count = text.chars().count().min(MAX_WORD_CHARS) as u8;
            if let Some(first) = text.chars().next()
                && let Some(len) = max_len.get_mut(&first)
            {
                *len = (*len).max(count);
            }
        }
        let two_char_prefixes = texts
            .iter()
            .filter_map(|text| {
                let mut chars = text.chars();
                Some((chars.next()?, chars.next()?))
            })
            .collect();
        Lexicon {
            words: map,
            texts,
            max_len,
            two_char_prefixes,
        }
    }

    /// 文本的概率 = 该文本所有读音权重之和（0 按 1）/ 全表权重之和。
    pub fn from_weights(vocab: &[VocabEntry]) -> Lexicon {
        let sums = weight_sums(vocab);
        // foldhash 的迭代顺序每进程随机；按文本排序后再求和，保证同样的输入每次跑出
        // 逐位相同的浮点结果（不排序时不同的加法顺序会在最后一位产生 ulp 误差），
        // 因为这个 total 最终会影响 pack 的构建 id。
        let total: f64 = sorted_sum(sums.iter().map(|(t, &s)| (t.as_str(), s)));
        Lexicon::new(
            sums.into_iter()
                .map(|(text, sum)| (text, (sum / total).ln() as f32)),
        )
    }

    /// `c_eff(文本) = 语料计数 + κ·Σ权重/平均权重`，平均权重按 vocab 条目算。
    pub fn from_counts(vocab: &[VocabEntry], counts: &HashMap<String, u64>, kappa: f32) -> Lexicon {
        let mean =
            vocab.iter().map(|e| f64::from(e.weight)).sum::<f64>() / vocab.len().max(1) as f64;
        let sums = weight_sums(vocab);
        let effective: Vec<(String, f64)> = sums
            .into_iter()
            .map(|(text, sum)| {
                let count = counts.get(&text).copied().unwrap_or(0) as f64;
                let pseudo = f64::from(kappa) * sum / mean.max(1.0);
                (text, count + pseudo)
            })
            .collect();
        // 同上：排序后求和，避免 foldhash 的迭代顺序影响累加误差。
        let total: f64 = sorted_sum(effective.iter().map(|(t, c)| (t.as_str(), *c)));
        Lexicon::new(
            effective
                .into_iter()
                .map(|(text, c)| (text, (c / total).ln() as f32)),
        )
    }

    pub fn id_of(&self, text: &str) -> Option<u32> {
        self.words.get(text).map(|(id, _)| *id)
    }

    /// 仅供本文件的测试核对 from_weights/from_counts 算出的概率；生产代码不需要按文本查
    /// logp（切词只用 `words` 内部索引）。
    #[cfg(test)]
    pub fn logp(&self, text: &str) -> Option<f32> {
        self.words.get(text).map(|(_, logp)| *logp)
    }

    pub fn text_of(&self, id: u32) -> Option<&str> {
        self.texts.get(id as usize).map(|t| &**t)
    }

    pub fn has_two_char_prefix(&self, first: char, second: char) -> bool {
        self.two_char_prefixes.contains(&(first, second))
    }

    /// 仅供本文件的测试核对词表大小；count/keys 命令不需要它。
    #[cfg(test)]
    pub fn len(&self) -> usize {
        self.texts.len()
    }

    pub fn segment<'a>(&self, sentence: &'a str) -> Vec<Token<'a>> {
        let mut out = Vec::new();
        let mut run_start: Option<usize> = None;
        for (offset, ch) in sentence.char_indices() {
            if self.max_len.contains_key(&ch) {
                run_start.get_or_insert(offset);
                continue;
            }
            if let Some(start) = run_start.take() {
                self.segment_run(&sentence[start..offset], &mut out);
            }
            if !matches!(out.last(), Some(Token::Break)) {
                out.push(Token::Break);
            }
        }
        if let Some(start) = run_start {
            self.segment_run(&sentence[start..], &mut out);
        }
        out
    }

    /// `run` 里每个字都有单字条目，所以 Viterbi 总能走到末尾。
    fn segment_run<'a>(&self, run: &'a str, out: &mut Vec<Token<'a>>) {
        let bounds: Vec<usize> = run
            .char_indices()
            .map(|(i, _)| i)
            .chain(std::iter::once(run.len()))
            .collect();
        let chars: Vec<char> = run.chars().collect();
        let n = chars.len();
        let mut best: Vec<(f32, usize)> = vec![(f32::NEG_INFINITY, 0); n + 1];
        best[0] = (0.0, 0);
        for i in 0..n {
            let (score, _) = best[i];
            if score == f32::NEG_INFINITY {
                continue;
            }
            let reach = usize::from(self.max_len.get(&chars[i]).copied().unwrap_or(1)).min(n - i);
            for len in 1..=reach {
                let piece = &run[bounds[i]..bounds[i + len]];
                if let Some(&(_, logp)) = self.words.get(piece) {
                    let candidate = score + logp;
                    if candidate > best[i + len].0 {
                        best[i + len] = (candidate, i);
                    }
                }
            }
        }
        let mut pieces = Vec::new();
        let mut end = n;
        while end > 0 {
            let start = best[end].1;
            if start >= end {
                break;
            }
            pieces.push(Token::Word(&run[bounds[start]..bounds[end]]));
            end = start;
        }
        pieces.reverse();
        out.extend(pieces);
    }
}

/// 按文本排序后累加：foldhash 的迭代顺序每进程随机，排序去掉这个自由度，保证同样的输入
/// 每次求和都逐位相同。
fn sorted_sum<'a>(items: impl Iterator<Item = (&'a str, f64)>) -> f64 {
    let mut pairs: Vec<(&str, f64)> = items.collect();
    pairs.sort_by(|a, b| a.0.cmp(b.0));
    pairs.iter().map(|(_, v)| v).sum()
}

/// 同文本各读音的权重之和（0 按 1）。
fn weight_sums(vocab: &[VocabEntry]) -> HashMap<String, f64> {
    let mut sums: HashMap<String, f64> = HashMap::default();
    for entry in vocab {
        *sums.entry(entry.text.clone()).or_insert(0.0) += f64::from(entry.weight.max(1));
    }
    sums
}

#[cfg(test)]
mod tests {
    use super::*;

    fn lexicon() -> Lexicon {
        Lexicon::new(
            [
                ("我", -3.0),
                ("们", -4.0),
                ("我们", -2.0),
                ("是", -2.5),
                ("学", -4.0),
                ("生", -4.5),
                ("学生", -3.0),
                ("学生会", -6.0),
                ("会", -3.5),
                ("长江大桥", -5.0), // 「长」没有单字条目：这个词永远切不出来
            ]
            .map(|(t, p)| (t.to_string(), p)),
        )
    }

    fn words<'a>(tokens: &[Token<'a>]) -> Vec<&'a str> {
        tokens
            .iter()
            .map(|t| match t {
                Token::Word(w) => *w,
                Token::Break => "|",
            })
            .collect()
    }

    #[test]
    fn picks_the_most_probable_path() {
        let lex = lexicon();
        assert_eq!(
            words(&lex.segment("我们是学生")),
            vec!["我们", "是", "学生"]
        );
        assert_eq!(
            words(&lex.segment("我们是学生会")),
            vec!["我们", "是", "学生会"]
        );
        assert_eq!(words(&lex.segment("学生学生")), vec!["学生", "学生"]);
    }

    #[test]
    fn prefers_probable_split_over_longest_match() {
        // 位置 0 的最长匹配是「我们是」（3 字，logp -12.0），但「我们」+「是」的
        // 对数概率之和是 -1.0 + -1.0 = -2.0，明显更高；贪心最长匹配会切成
        // ["我们是", "好"]，不满足下面的断言。
        let lex = Lexicon::new(
            [
                ("我", -3.0),
                ("们", -3.0),
                ("我们", -1.0),
                ("是", -1.0),
                ("好", -1.0),
                ("我们是", -12.0),
            ]
            .map(|(t, p)| (t.to_string(), p)),
        );
        assert_eq!(words(&lex.segment("我们是好")), vec!["我们", "是", "好"]);
    }

    #[test]
    fn unknown_chars_break_the_sentence() {
        let lex = lexicon();
        assert_eq!(
            words(&lex.segment("我们，是学生")),
            vec!["我们", "|", "是", "学生"]
        );
        assert_eq!(words(&lex.segment("我们X，是")), vec!["我们", "|", "是"]);
        assert_eq!(words(&lex.segment("，。")), vec!["|"]);
        assert!(lex.segment("").is_empty());
        assert_eq!(words(&lex.segment("长江大桥")), vec!["|"]);
    }

    #[test]
    fn ids_are_stable_and_texts_resolve() {
        let lex = lexicon();
        assert_eq!(lex.len(), 10);
        let id = lex.id_of("学生").unwrap();
        assert_eq!(lex.text_of(id), Some("学生"));
        assert_eq!(lex.id_of("不在"), None);
        assert_eq!(lex.text_of(99), None);
    }

    fn entry(text: &str, pinyin: &str, weight: u32) -> VocabEntry {
        VocabEntry {
            text: text.into(),
            syllables: crate::reading::syllable_ids(pinyin).unwrap(),
            weight,
            prior: 1.0,
            flags: 0,
        }
    }

    #[test]
    fn from_weights_sums_readings_of_one_text() {
        let vocab = vec![
            entry("长", "chang", 30),
            entry("长", "zhang", 30),
            entry("大", "da", 40),
            entry("零", "ling", 0),
        ];
        let lex = Lexicon::from_weights(&vocab);
        assert_eq!(lex.len(), 3);
        let chang = lex.logp("长").unwrap();
        let da = lex.logp("大").unwrap();
        assert!((chang - (60.0_f32 / 101.0).ln()).abs() < 1e-5);
        assert!((da - (40.0_f32 / 101.0).ln()).abs() < 1e-5);
        assert!((lex.logp("零").unwrap() - (1.0_f32 / 101.0).ln()).abs() < 1e-5);
    }

    #[test]
    fn from_counts_adds_pseudo_counts() {
        let vocab = vec![entry("好", "hao", 100), entry("的", "de", 300)];
        let mut counts = HashMap::default();
        counts.insert("好".to_string(), 10u64);
        // 平均权重 200：好 = 10 + 1·100/200 = 10.5；的 = 0 + 1·300/200 = 1.5
        let lex = Lexicon::from_counts(&vocab, &counts, 1.0);
        assert!((lex.logp("好").unwrap() - (10.5_f32 / 12.0).ln()).abs() < 1e-5);
        assert!((lex.logp("的").unwrap() - (1.5_f32 / 12.0).ln()).abs() < 1e-5);
    }
}
