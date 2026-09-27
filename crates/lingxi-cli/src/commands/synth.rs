//! `lingxi synth-learning`（spec §11.2）：生成满容量合成学习表，供分期 4 门槛 4 的延迟评测。离线开发
//! 工具。用户词 = 两个 ≤ 4 字的 base 词拼接（≤ 8 音节）；计数 = 全部用户词文本 + 抽样的 base 词文本；
//! 转移 = 计数文本之间随机成对的二元。同 seed、同词库输出逐字节相同（SplitMix64，手写，不引依赖）。
use std::collections::HashSet;
use std::path::{Path, PathBuf};

use clap::Args;
use lingxi_engine::{Base, Dictionary, MAX_SYLLABLES};
use lingxi_learning::tsv::write::{count_line, ngram_line, word_line};
use lingxi_learning::tsv::{COUNTS_FILE, NGRAM_FILE, WORDS_FILE, header};

use super::CommandResult;

/// 合成表的逻辑 tick；热度取它时全部条目都远高于隐藏阈（0.05），用户词全部可见。
const SYNTH_TICK: u32 = 1000;
const SYNTH_HEAT: f32 = 2.0;
/// 拼用户词的单个 base 词最多几个字（两个拼起来 ≤ 8 字）。
const MAX_PART_CHARS: usize = 4;
/// 每要一条最多尝试几次：词库太小时提前停下，不死循环。
const ATTEMPTS_PER_ITEM: usize = 20;
/// 合成二元的次数取 1..=该值。
const MAX_NGRAM_COUNT: u64 = 9;

#[derive(Args)]
pub struct Options {
    /// 输出目录：写 words.tsv、counts.tsv、ngram.tsv（已有同名文件会被覆盖）
    pub dir: PathBuf,
    /// 抽样用的词库（.lx；.tsv 也可）
    #[arg(long)]
    pub dict: PathBuf,
    /// 用户词条数
    #[arg(long, default_value_t = 20_000)]
    pub words: usize,
    /// 计数表条数（含全部用户词文本）
    #[arg(long, default_value_t = 50_000)]
    pub counts: usize,
    /// 个人转移总条数（二元与三元合计）
    #[arg(long, default_value_t = 100_000)]
    pub transitions: usize,
    /// 将前 N 条二元扩为三元（包含在 transitions 总数内）
    #[arg(long, default_value_t = 0)]
    pub trigrams: usize,
    #[arg(long, default_value_t = 1)]
    pub seed: u64,
}

pub fn run(options: &Options) -> CommandResult {
    if options.trigrams > options.transitions {
        return Err("trigrams must not exceed transitions".into());
    }
    let base = Base::open(&options.dict)?;
    if base.dict.is_empty() {
        return Err("dictionary is empty".into());
    }
    let mut rng = SplitMix64(options.seed);
    let words = user_words(&base.dict, options.words, &mut rng);
    let texts = count_texts(&base.dict, &words, options.counts, &mut rng);
    let pairs = transitions(texts.len(), options.transitions, &mut rng);
    if pairs.len() < options.trigrams {
        return Err("not enough distinct transitions for requested trigrams".into());
    }
    write_tables(&options.dir, &words, &texts, &pairs, options.trigrams)?;
    // 打印的是生成的条数；文本含制表符 / 换行时行函数返回 None、该行不写，文件里的行数会少于它
    println!(
        "synth-learning: words {} counts {} transitions {} → {}",
        words.len(),
        texts.len(),
        pairs.len(),
        options.dir.display()
    );
    Ok(())
}

/// SplitMix64：确定性、够均匀，手写几行，不引随机数库。
struct SplitMix64(u64);

impl SplitMix64 {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    /// `0..n` 里的一个数；调用方保证 `n > 0`。
    fn below(&mut self, n: usize) -> usize {
        (self.next() % n as u64) as usize
    }
}

/// (文本, 规范音节)。
type Word = (String, Vec<u16>);

fn random_word(dict: &Dictionary, rng: &mut SplitMix64) -> Option<Word> {
    let id = u32::try_from(rng.below(dict.len())).ok()?;
    let text = dict.text(id)?;
    if text.chars().count() > MAX_PART_CHARS {
        return None;
    }
    Some((text.to_string(), dict.key_of(id).unwrap_or_default()))
}

fn user_words(dict: &Dictionary, n: usize, rng: &mut SplitMix64) -> Vec<Word> {
    let mut seen: HashSet<String> = HashSet::new();
    let mut out = Vec::new();
    for _ in 0..n.saturating_mul(ATTEMPTS_PER_ITEM) {
        if out.len() >= n {
            break;
        }
        let (Some(a), Some(b)) = (random_word(dict, rng), random_word(dict, rng)) else {
            continue;
        };
        let text = a.0 + &b.0;
        let syllables = [a.1, b.1].concat();
        if syllables.is_empty() || syllables.len() > MAX_SYLLABLES || !seen.insert(text.clone()) {
            continue;
        }
        out.push((text, syllables));
    }
    out
}

/// 全部用户词文本在前，再补抽样的 base 词文本，去重到 `n` 条。
fn count_texts(dict: &Dictionary, words: &[Word], n: usize, rng: &mut SplitMix64) -> Vec<String> {
    let mut seen: HashSet<String> = HashSet::new();
    let mut out = Vec::new();
    for (text, _) in words.iter().take(n) {
        if seen.insert(text.clone()) {
            out.push(text.clone());
        }
    }
    for _ in 0..n.saturating_mul(ATTEMPTS_PER_ITEM) {
        if out.len() >= n {
            break;
        }
        let Some(text) = u32::try_from(rng.below(dict.len()))
            .ok()
            .and_then(|id| dict.text(id))
        else {
            continue;
        };
        if seen.insert(text.to_string()) {
            out.push(text.to_string());
        }
    }
    out
}

/// 计数文本下标之间随机成对（去重），次数 1..=MAX_NGRAM_COUNT。
fn transitions(texts: usize, n: usize, rng: &mut SplitMix64) -> Vec<(usize, usize, u32)> {
    if texts == 0 {
        return Vec::new();
    }
    let mut seen: HashSet<(usize, usize)> = HashSet::new();
    let mut out = Vec::new();
    for _ in 0..n.saturating_mul(ATTEMPTS_PER_ITEM) {
        if out.len() >= n {
            break;
        }
        let pair = (rng.below(texts), rng.below(texts));
        if !seen.insert(pair) {
            continue;
        }
        let count = 1 + (rng.next() % MAX_NGRAM_COUNT) as u32;
        out.push((pair.0, pair.1, count));
    }
    out
}

/// 直接 `std::fs::write`，不走学习层的原子写（临时文件 + rename）：这是离线开发工具，中途失败重跑即可。
fn write_tables(
    dir: &Path,
    words: &[Word],
    texts: &[String],
    pairs: &[(usize, usize, u32)],
    trigrams: usize,
) -> std::io::Result<()> {
    std::fs::create_dir_all(dir)?;
    let mut w = header(SYNTH_TICK);
    for (text, syllables) in words {
        w.extend(word_line(syllables, text, SYNTH_TICK));
    }
    let mut c = header(SYNTH_TICK);
    for text in texts {
        c.extend(count_line(text, SYNTH_HEAT, SYNTH_TICK));
    }
    let mut g = header(SYNTH_TICK);
    for (index, &(v, x, count)) in pairs.iter().enumerate() {
        if let (Some(context), Some(word)) = (texts.get(v), texts.get(x)) {
            if index < trigrams {
                if let Some(prefix) = texts.first() {
                    g.extend(ngram_line(
                        &[prefix.as_str(), context.as_str()],
                        word,
                        count,
                    ));
                }
            } else {
                g.extend(ngram_line(&[context.as_str()], word, count));
            }
        }
    }
    std::fs::write(dir.join(WORDS_FILE), w)?;
    std::fs::write(dir.join(COUNTS_FILE), c)?;
    std::fs::write(dir.join(NGRAM_FILE), g)
}

#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_engine::testkit::sample_dictionary;

    #[test]
    fn a_small_dictionary_stops_at_the_attempt_cap_instead_of_looping() {
        let dict = sample_dictionary();
        let mut rng = SplitMix64(7);
        let wanted = 100_000;
        let words = user_words(&dict, wanted, &mut rng);
        // 样例词库只有几十个 ≤ 4 字的词，两两拼接的不同文本远不到 10 万条
        assert!(!words.is_empty() && words.len() < wanted, "{}", words.len());
        let texts = count_texts(&dict, &words, wanted + words.len(), &mut rng);
        assert!(texts.len() < wanted + words.len());
        assert!(
            texts.len() >= words.len(),
            "every user word text is counted"
        );
        assert!(transitions(0, 5, &mut rng).is_empty());
    }
}
