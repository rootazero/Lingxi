//! 语料计数：文本 id 上的一元、二元、句首；可合并；TSV 读写。
use std::io::{BufRead, BufReader};
use std::path::Path;

use foldhash::HashMap;

use crate::character::CharCounts;
#[cfg(test)]
use crate::error::Error;
use crate::error::{Result, io_error, parse_error, read_to_string, write_bytes};
use crate::segment::{Lexicon, Token};

pub use format::SENTENCE_START as START;

#[derive(Default)]
pub struct Counts {
    pub unigram: HashMap<u32, u64>,
    pub bigram: HashMap<(u32, u32), u32>,
    pub start: HashMap<u32, u32>,
    pub sentences: u64,
    pub tokens: u64,
    pub breaks: u64,
    pub characters: CharCounts,
}

impl Counts {
    /// Test convenience wrapper; production uses the explicit character option below.
    #[cfg(test)]
    pub fn add_sentence(&mut self, lexicon: &Lexicon, sentence: &str, with_bigram: bool) {
        self.add_sentence_with_options(lexicon, sentence, with_bigram, false);
    }

    pub fn add_sentence_with_options(
        &mut self,
        lexicon: &Lexicon,
        sentence: &str,
        with_bigram: bool,
        with_characters: bool,
    ) {
        if with_bigram && with_characters {
            self.characters.add_line_with_lexicon(sentence, lexicon);
        }
        let mut prev: Option<u32> = None;
        let mut at_start = true;
        let mut any = false;
        for token in lexicon.segment(sentence) {
            match token {
                Token::Break => {
                    if any {
                        self.breaks += 1;
                    }
                    prev = None;
                }
                Token::Word(word) => {
                    let Some(id) = lexicon.id_of(word) else {
                        continue;
                    };
                    any = true;
                    self.tokens += 1;
                    *self.unigram.entry(id).or_insert(0) += 1;
                    if with_bigram {
                        if at_start {
                            *self.start.entry(id).or_insert(0) += 1;
                        } else if let Some(prev) = prev {
                            *self.bigram.entry((prev, id)).or_insert(0) += 1;
                        }
                    }
                    at_start = false;
                    prev = Some(id);
                }
            }
        }
        if any {
            self.sentences += 1;
        }
    }

    pub fn merge(mut self, other: Counts) -> Counts {
        for (id, count) in other.unigram {
            *self.unigram.entry(id).or_insert(0) += count;
        }
        for (pair, count) in other.bigram {
            *self.bigram.entry(pair).or_insert(0) += count;
        }
        for (id, count) in other.start {
            *self.start.entry(id).or_insert(0) += count;
        }
        self.sentences += other.sentences;
        self.tokens += other.tokens;
        self.breaks += other.breaks;
        self.characters = self.characters.merge(other.characters);
        self
    }
}

/// 输出顺序只看文本与次数，不看 id：id 随哈希表迭代顺序变，文件必须逐字节可复现。
pub fn write_unigram(path: &Path, lexicon: &Lexicon, counts: &Counts) -> Result<()> {
    let mut rows: Vec<(&str, u64)> = counts
        .unigram
        .iter()
        .filter_map(|(&id, &c)| Some((lexicon.text_of(id)?, c)))
        .collect();
    rows.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(b.0)));
    let mut out = String::new();
    for (text, count) in rows {
        out.push_str(&format!("{text}\t{count}\n"));
    }
    write_bytes(path, out.as_bytes())
}

pub fn write_bigram(path: &Path, lexicon: &Lexicon, counts: &Counts, min: u32) -> Result<()> {
    let mut out = String::new();
    let mut start: Vec<(&str, u32)> = counts
        .start
        .iter()
        .filter(|&(_, &c)| c >= min)
        .filter_map(|(&id, &c)| Some((lexicon.text_of(id)?, c)))
        .collect();
    start.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(b.0)));
    for (text, count) in start {
        out.push_str(&format!("{START}\t{text}\t{count}\n"));
    }
    let mut rows: Vec<(&str, &str, u32)> = counts
        .bigram
        .iter()
        .filter(|&(_, &c)| c >= min)
        .filter_map(|(&(prev, next), &c)| Some((lexicon.text_of(prev)?, lexicon.text_of(next)?, c)))
        .collect();
    rows.sort_by(|a, b| a.0.cmp(b.0).then(b.2.cmp(&a.2)).then(a.1.cmp(b.1)));
    for (prev, next, count) in rows {
        out.push_str(&format!("{prev}\t{next}\t{count}\n"));
    }
    write_bytes(path, out.as_bytes())
}

pub fn read_unigram(path: &Path) -> Result<HashMap<String, u64>> {
    let src = read_to_string(path)?;
    let mut map = HashMap::default();
    for (index, line) in src.lines().enumerate() {
        if line.is_empty() {
            continue;
        }
        let (text, count) = line
            .split_once('\t')
            .ok_or_else(|| parse_error(path, index + 1, "expected `text<TAB>count`"))?;
        let count: u64 = count
            .parse()
            .map_err(|_| parse_error(path, index + 1, format!("bad count `{count}`")))?;
        map.insert(text.to_string(), count);
    }
    Ok(map)
}

/// 流式读 bigram.tsv；文件可能上 GB，不整体读进内存。
pub fn for_each_bigram(
    path: &Path,
    mut f: impl FnMut(&str, &str, u32) -> Result<()>,
) -> Result<()> {
    let file = std::fs::File::open(path).map_err(|e| io_error(path, e))?;
    for (index, line) in BufReader::new(file).lines().enumerate() {
        let line = line.map_err(|e| io_error(path, e))?;
        if line.is_empty() {
            continue;
        }
        let mut cols = line.split('\t');
        let (Some(prev), Some(next), Some(count)) = (cols.next(), cols.next(), cols.next()) else {
            return Err(parse_error(
                path,
                index + 1,
                "expected `prev<TAB>next<TAB>count`",
            ));
        };
        let count: u32 = count
            .parse()
            .map_err(|_| parse_error(path, index + 1, format!("bad count `{count}`")))?;
        f(prev, next, count)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn lexicon() -> Lexicon {
        Lexicon::new(
            [
                ("你", -4.0),
                ("好", -4.0),
                ("你好", -2.0),
                ("的", -1.0),
                ("了", -1.5),
                // 「长大」需要「长」「大」各自也是单字条目：Lexicon::segment 的外层扫描按
                // max_len 是否收了该字来决定要不要把它并进同一个可切分的 run（见
                // segment.rs「长江大桥」的例子），光是把「长大」放进词表不够。
                ("长", -4.0),
                ("大", -4.0),
                ("长大", -3.0),
            ]
            .map(|(t, p)| (t.to_string(), p)),
        )
    }

    fn id(lex: &Lexicon, text: &str) -> u32 {
        lex.id_of(text).unwrap()
    }

    #[test]
    fn counts_unigram_bigram_and_start() {
        assert_eq!(START, "<s>");
        assert_eq!(START, format::SENTENCE_START);
        let lex = lexicon();
        let mut counts = Counts::default();
        counts.add_sentence(&lex, "你好的", true);
        counts.add_sentence(&lex, "你好的", true);
        counts.add_sentence(&lex, "，长大了，你好", true);
        counts.add_sentence(&lex, "", true);
        assert_eq!(counts.sentences, 3);
        assert_eq!(counts.tokens, 7);
        assert_eq!(counts.breaks, 1); // 句首的逗号不算断开
        assert_eq!(counts.unigram[&id(&lex, "你好")], 3);
        assert_eq!(counts.unigram[&id(&lex, "的")], 2);
        assert_eq!(counts.bigram[&(id(&lex, "你好"), id(&lex, "的"))], 2);
        assert_eq!(counts.bigram[&(id(&lex, "长大"), id(&lex, "了"))], 1);
        assert_eq!(counts.bigram.get(&(id(&lex, "了"), id(&lex, "你好"))), None); // 不跨 Break
        assert_eq!(counts.start[&id(&lex, "你好")], 2);
        assert_eq!(counts.start[&id(&lex, "长大")], 1);
    }

    #[test]
    fn without_bigram_only_unigram_is_counted() {
        let lex = lexicon();
        let mut counts = Counts::default();
        counts.add_sentence(&lex, "你好的", false);
        assert_eq!(counts.unigram.len(), 2);
        assert!(counts.bigram.is_empty());
        assert!(counts.start.is_empty());
    }

    #[test]
    fn merge_adds_everything() {
        let lex = lexicon();
        let mut a = Counts::default();
        a.add_sentence(&lex, "你好的", true);
        let mut b = Counts::default();
        b.add_sentence(&lex, "你好的", true);
        let merged = a.merge(b);
        assert_eq!(merged.sentences, 2);
        assert_eq!(merged.unigram[&id(&lex, "你好")], 2);
        assert_eq!(merged.bigram[&(id(&lex, "你好"), id(&lex, "的"))], 2);
        assert_eq!(merged.start[&id(&lex, "你好")], 2);
    }

    #[test]
    fn tsv_round_trip_with_min_and_order() {
        let lex = lexicon();
        let mut counts = Counts::default();
        for _ in 0..3 {
            counts.add_sentence(&lex, "你好的", true);
        }
        counts.add_sentence(&lex, "长大了", true);
        let dir = tempfile::tempdir().unwrap();
        let uni = dir.path().join("unigram.tsv");
        let bi = dir.path().join("bigram.tsv");
        write_unigram(&uni, &lex, &counts).unwrap();
        write_bigram(&bi, &lex, &counts, 2).unwrap();
        let text = std::fs::read_to_string(&uni).unwrap();
        // 同次数按文本字节序：你 (U+4F60) < 的 (U+7684)；顺序不依赖 id。
        assert!(text.starts_with("你好\t3\n的\t3\n"), "{text}");
        assert!(text.contains("长大\t1\n"));
        let read = read_unigram(&uni).unwrap();
        assert_eq!(read["你好"], 3);
        let text = std::fs::read_to_string(&bi).unwrap();
        assert_eq!(text, "<s>\t你好\t3\n你好\t的\t3\n"); // 长大→了 只有 1 次，被 min 2 挡住
        let mut rows = Vec::new();
        for_each_bigram(&bi, |prev, next, count| {
            rows.push((prev.to_string(), next.to_string(), count));
            Ok(())
        })
        .unwrap();
        assert_eq!(rows[0], (START.to_string(), "你好".to_string(), 3));
        assert_eq!(rows.len(), 2);
    }

    #[test]
    fn bad_count_files_are_parse_errors() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("u.tsv");
        std::fs::write(&path, "你好\tx\n").unwrap();
        assert!(matches!(
            read_unigram(&path),
            Err(Error::Parse { line: 1, .. })
        ));
        std::fs::write(&path, "你好\n").unwrap();
        assert!(matches!(
            for_each_bigram(&path, |_, _, _| Ok(())),
            Err(Error::Parse { line: 1, .. })
        ));
    }
}
