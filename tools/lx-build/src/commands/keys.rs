//! `keys`：留出集句子 → 全拼按键与小鹤按键。同一切词器、读音先验最高的读音。
//! `--perturb` 另加第 4 列扰动位置（perturb.rs，spec §9.2）。
use std::path::PathBuf;

use clap::Args;
use foldhash::HashMap;
use lingxi_pinyin::shuangpin::xiaohe::XIAOHE;
use lingxi_pinyin::syllable;

use super::perturb::{self, Perturb, SplitMix64};
use crate::counts::read_unigram;
use crate::error::{Error, Result, read_to_string, write_bytes};
use crate::segment::{Lexicon, Token};
use crate::vocab::{VocabEntry, read_vocab};

#[derive(Args)]
pub struct Options {
    #[arg(long)]
    pub vocab: PathBuf,
    #[arg(long)]
    pub unigram: Option<PathBuf>,
    #[arg(long, default_value_t = 1.0)]
    pub kappa: f32,
    #[arg(long)]
    pub input: PathBuf,
    #[arg(long)]
    pub out: PathBuf,
    /// 拼写扰动：`neighbor`（配 `--seed`）或 `fuzzy=规则名,…`；输出多一列扰动位置
    #[arg(long)]
    pub perturb: Option<String>,
    /// `--perturb neighbor` 的伪随机种子
    #[arg(long)]
    pub seed: Option<u64>,
}

/// 每个文本先验最高的读音；并列取先出现的。
pub fn best_readings(vocab: &[VocabEntry]) -> HashMap<String, Vec<u16>> {
    let mut best: HashMap<String, (f32, Vec<u16>)> = HashMap::default();
    for entry in vocab {
        match best.get(&entry.text) {
            Some((prior, _)) if *prior >= entry.prior => {}
            _ => {
                best.insert(entry.text.clone(), (entry.prior, entry.syllables.clone()));
            }
        }
    }
    best.into_iter().map(|(t, (_, ids))| (t, ids)).collect()
}

/// 最高先验并列（差 < 1e-6）的文本数——`best_readings` 对这些文本取先出现的读音。
pub fn count_ties(vocab: &[VocabEntry]) -> usize {
    let mut top: HashMap<&str, (f32, usize)> = HashMap::default();
    for entry in vocab {
        let slot = top.entry(entry.text.as_str()).or_insert((f32::MIN, 0));
        if entry.prior > slot.0 + 1e-6 {
            *slot = (entry.prior, 1);
        } else if (entry.prior - slot.0).abs() <= 1e-6 {
            slot.1 += 1;
        }
    }
    top.values().filter(|(_, n)| *n >= 2).count()
}

/// 句子 → 音节 id 序列（每个词取先验最高的读音）；切不开或为空返回 None。
pub fn syllables_for(
    lexicon: &Lexicon,
    best: &HashMap<String, Vec<u16>>,
    sentence: &str,
) -> Option<Vec<u16>> {
    let tokens = lexicon.segment(sentence);
    if tokens.is_empty() {
        return None;
    }
    let mut ids = Vec::new();
    for token in tokens {
        let Token::Word(word) = token else {
            return None;
        };
        ids.extend_from_slice(best.get(word)?);
    }
    Some(ids)
}

/// 音节 id → (全拼按键, 小鹤按键)。
pub fn encode(ids: &[u16]) -> Option<(String, String)> {
    let mut quanpin = String::new();
    let mut xiaohe = String::new();
    for &id in ids {
        quanpin.push_str(syllable(id)?);
        let pair = XIAOHE.encode(id)?;
        xiaohe.push(char::from(pair[0]));
        xiaohe.push(char::from(pair[1]));
    }
    Some((quanpin, xiaohe))
}

/// 一行输出（不含换行）；`perturb` 为 None 时三列，否则四列。无法编码返回 None。
/// 模糊音先改写音节再编码，每行只编码一次。
fn render_line(
    sentence: &str,
    ids: &[u16],
    perturb: Option<Perturb>,
    rng: &mut SplitMix64,
) -> Option<String> {
    match perturb {
        None => {
            let (quanpin, xiaohe) = encode(ids)?;
            Some(format!("{sentence}\t{quanpin}\t{xiaohe}"))
        }
        Some(Perturb::Neighbor { .. }) => {
            let (_, xiaohe) = encode(ids)?;
            let (typed, offset) = perturb::neighbor(ids, rng)?;
            Some(format!("{sentence}\t{typed}\t{xiaohe}\t{offset}"))
        }
        Some(Perturb::Fuzzy(mask)) => {
            let (rewritten, changed) = perturb::fuzzy(ids, mask);
            let (quanpin, xiaohe) = encode(&rewritten)?;
            let changed: Vec<String> = changed.iter().map(usize::to_string).collect();
            Some(format!(
                "{sentence}\t{quanpin}\t{xiaohe}\t{}",
                changed.join(",")
            ))
        }
    }
}

/// `--perturb` / `--seed` → 扰动模式；单给 `--seed` 视为参数错误（它只配 `neighbor`）。
fn perturb_option(options: &Options) -> Result<Option<Perturb>> {
    match (&options.perturb, options.seed) {
        (Some(spec), seed) => Perturb::parse(spec, seed).map(Some),
        (None, Some(_)) => Err(Error::Invalid(
            "--seed only applies to --perturb neighbor".into(),
        )),
        (None, None) => Ok(None),
    }
}

pub fn run(options: &Options) -> Result<()> {
    let vocab = read_vocab(&options.vocab)?;
    let lexicon = match &options.unigram {
        Some(path) => Lexicon::from_counts(&vocab, &read_unigram(path)?, options.kappa),
        None => Lexicon::from_weights(&vocab),
    };
    let best = best_readings(&vocab);
    let ties = count_ties(&vocab);
    let perturb = perturb_option(options)?;
    let seed = match perturb {
        Some(Perturb::Neighbor { seed }) => seed,
        _ => 0,
    };
    let mut rng = SplitMix64::new(seed);
    let (mut kept, mut dropped) = (0usize, 0usize);
    let mut out = String::new();
    for line in read_to_string(&options.input)?.lines() {
        let sentence = line.split('\t').next().unwrap_or("").trim();
        if sentence.is_empty() {
            continue;
        }
        let line = syllables_for(&lexicon, &best, sentence)
            .and_then(|ids| render_line(sentence, &ids, perturb, &mut rng));
        match line {
            Some(line) => {
                kept += 1;
                out.push_str(&line);
                out.push('\n');
            }
            None => dropped += 1,
        }
    }
    write_bytes(&options.out, out.as_bytes())?;
    println!(
        "kept: {kept}, dropped: {dropped}, ties-kept: {ties}, wrote {}",
        options.out.display()
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::vocab::VocabEntry;

    /// 句子 → (全拼按键, 小鹤按键)；切不开（含 Break）或为空返回 None。
    fn keys_for(
        lexicon: &Lexicon,
        best: &HashMap<String, Vec<u16>>,
        sentence: &str,
    ) -> Option<(String, String)> {
        encode(&syllables_for(lexicon, best, sentence)?)
    }

    fn entry(text: &str, pinyin: &str, prior: f32) -> VocabEntry {
        VocabEntry {
            text: text.into(),
            syllables: crate::reading::syllable_ids(pinyin).unwrap(),
            weight: 100,
            prior,
            flags: 0,
        }
    }

    #[test]
    fn best_reading_is_the_highest_prior_first_seen() {
        let vocab = vec![
            entry("长", "chang", 0.5),
            entry("长", "zhang", 0.5),
            entry("的", "di", 0.1),
            entry("的", "de", 0.9),
            // 「你好」是本用例唯一的多字词；segment.rs 的 run 扫描只把单字本身在
            // 词表里的字并进可切分区间（见 segment.rs 顶部注释与「长江大桥」的例
            // 子），所以「你」「好」两个单字条目是让「你好」能被切出来的必要条件，
            // brief 原始测试向量里没有，这里按 Task 11 的做法补上。
            entry("你", "ni", 1.0),
            entry("好", "hao", 1.0),
            entry("你好", "ni hao", 1.0),
        ];
        let best = best_readings(&vocab);
        assert_eq!(best["长"], crate::reading::syllable_ids("chang").unwrap());
        assert_eq!(best["的"], crate::reading::syllable_ids("de").unwrap());
        let lexicon = Lexicon::from_weights(&vocab);
        assert_eq!(
            keys_for(&lexicon, &best, "你好的"),
            Some(("nihaode".to_string(), "nihcde".to_string()))
        );
        assert_eq!(
            keys_for(&lexicon, &best, "长的"),
            Some(("changde".to_string(), "ihde".to_string()))
        );
        assert_eq!(keys_for(&lexicon, &best, "你好，的"), None);
        assert_eq!(keys_for(&lexicon, &best, "X"), None);
        assert_eq!(keys_for(&lexicon, &best, ""), None);
    }
}
