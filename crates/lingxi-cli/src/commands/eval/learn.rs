//! 学习层的评测接线（spec §11.2）：`--learner` 挂载已有目录（从不落盘）；`--learn` 三步学习回归
//! （冷评 → 教师强制教学并落盘 → 挂载只读再评）。
use std::collections::HashMap;
use std::path::{Path, PathBuf};

use lingxi_engine::{
    Base, Commit, CommittedSegment, Dictionary, Learner, Lexicon, MAX_SYLLABLES, SegmentSource,
    WordId, joined_word,
};
use lingxi_learning::{FileLearner, LearnerConfig, TableSizes};

use super::{Options, Setup, evaluate, finish, limited, report};
use crate::commands::CommandResult;

/// 挂载的学习目录。
pub(super) struct Mount {
    dir: PathBuf,
    learner: FileLearner,
    learning: bool,
}

pub(super) fn mount(dir: &Path, learning: bool) -> Mount {
    Mount {
        dir: dir.to_path_buf(),
        learner: FileLearner::open(dir, LearnerConfig::default()),
        learning,
    }
}

impl Mount {
    /// 报告头部的一行：目录、学习开关、各表条目数与加载问题。
    pub fn note(&self) -> String {
        let report = self.learner.load_report();
        let blocked = if report.blocked_files.is_empty() {
            String::new()
        } else {
            let files = report
                .blocked_files
                .iter()
                .map(|b| format!("{}: {:?} ({})", b.file, b.reason, b.detail))
                .collect::<Vec<_>>()
                .join("; ");
            format!(
                "；学习保存受阻 [{files}]；本会话学习未保存，需重新加载，内存新增学习不自动合并"
            )
        };
        format!(
            "learner: `{}`（learning {}；{}；加载：跳过 {} 行、丢弃 {} 条、损坏文件 [{}]{blocked}）",
            self.dir.display(),
            if self.learning { "on" } else { "off" },
            sizes_text(self.learner.table_sizes()),
            report.skipped_lines,
            report.dropped_entries,
            report.corrupt_files.join(", ")
        )
    }

    pub fn into_learner(self) -> (Box<dyn Learner>, bool) {
        let learner: Box<dyn Learner> = Box::new(self.learner);
        (learner, self.learning)
    }
}

pub(super) fn sizes_text(sizes: TableSizes) -> String {
    format!(
        "用户词 {}、计数 {}、n-gram {}",
        sizes.user_words, sizes.counts, sizes.ngrams
    )
}

/// `--learn` 三步（spec §11.2，裁决 R8）。
pub(super) fn run(options: &Options, setup: &Setup, dir: &Path) -> CommandResult {
    prepare_dir(dir)?;
    let first = evaluate(options, setup, None)?;
    let taught = teach(options, setup, dir)?;
    let learner = FileLearner::open(dir, LearnerConfig::default());
    let sizes = sizes_text(learner.table_sizes());
    let boxed: Box<dyn Learner> = Box::new(learner);
    let second = evaluate(options, setup, Some((boxed, false)))?;
    let section = report::learn_section(&first.stats, &second.stats, taught, &sizes);
    let notes = vec![format!(
        "learn: `{}`（第一遍冷评；第二遍挂载学习目录、学习关闭；本报告的指标是第二遍）",
        dir.display()
    )];
    finish(options, setup, &second, &notes, &section)?;
    println!(
        "{}",
        report::learn_summary(&first.stats, &second.stats, &sizes)
    );
    Ok(())
}

/// 学习回归要从空表教起：目录不存在就建，存在但非空（或不是目录）在评测开始前报错。否则会在旧表
/// 上继续学，第二遍分数被抬高且不告警。
fn prepare_dir(dir: &Path) -> CommandResult {
    match std::fs::read_dir(dir).map(|mut entries| entries.next().is_none()) {
        Ok(true) => Ok(()),
        Ok(false) => Err(format!(
            "--learn needs an empty or missing directory; `{}` is not empty",
            dir.display()
        )
        .into()),
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => {
            std::fs::create_dir_all(dir)?;
            Ok(())
        }
        Err(err) => Err(format!("--learn `{}`: {err}", dir.display()).into()),
    }
}

/// 教学（教师强制）：每句参考文本按 base 词库最长匹配切段、全部当显式点选，`joined` 按引擎同一规则
/// 经 `Lexicon`（base + 正在长出来的用户词典）填，逐句喂 `on_commit`；最后落盘。返回教学句数。
/// 每句 `context = None`、句间不带前文：学习层把它当句首，每句都记 `<s> → 首段` 与
/// `<s> 首段 → 次段`（spec §11.2，2026-09-24 修订（分期 4，句首上下文））。
fn teach(
    options: &Options,
    setup: &Setup,
    dir: &Path,
) -> Result<usize, Box<dyn std::error::Error>> {
    let base = Base::open(&options.dict)?;
    let index = text_index(&base.dict);
    let mut learner = FileLearner::open(dir, LearnerConfig::default());
    let mut taught = 0;
    let max_keys = setup.config.max_keys;
    for case in limited(setup, options.limit).filter(|c| c.keys.len() <= max_keys) {
        let segments = segment(&case.sentence, &index, &base.dict);
        let joined = joined_word(&segments, &Lexicon::new(&base.dict, learner.user_words()));
        learner.on_commit(&Commit {
            segments,
            context: None,
            joined,
        });
        taught += 1;
    }
    learner.persist()?;
    Ok(taught)
}

/// 文本 → (一元最高的槽 id, 它的一元)；多读音文本取最可能的读音。
fn text_index(dict: &Dictionary) -> HashMap<&str, (WordId, f32)> {
    let mut index: HashMap<&str, (WordId, f32)> = HashMap::new();
    for entry in dict.entries() {
        let slot = index.entry(entry.text).or_insert((entry.id, entry.logp));
        if entry.logp > slot.1 {
            *slot = (entry.id, entry.logp);
        }
    }
    index
}

/// 最长匹配：从左到右，每个位置取词库里最长（≤ `MAX_SYLLABLES` 字）的词；一个字也查不到时成一段
/// `Raw`。每段都是显式点选，音节取 `key_of` 规范键。
fn segment(
    sentence: &str,
    index: &HashMap<&str, (WordId, f32)>,
    dict: &Dictionary,
) -> Vec<CommittedSegment> {
    let starts: Vec<usize> = sentence
        .char_indices()
        .map(|(offset, _)| offset)
        .chain(std::iter::once(sentence.len()))
        .collect();
    let chars = starts.len() - 1;
    let mut out = Vec::new();
    let mut i = 0;
    while i < chars {
        let longest = (1..=MAX_SYLLABLES.min(chars - i)).rev().find_map(|n| {
            let text = sentence.get(starts[i]..starts[i + n])?;
            index.get(text).map(|&(id, _)| (n, text, id))
        });
        let (width, segment) = match longest {
            Some((n, text, id)) => (
                n,
                CommittedSegment {
                    text: text.to_string(),
                    syllables: dict.key_of(id).unwrap_or_default(),
                    source: SegmentSource::Static(id),
                    selected: true,
                },
            ),
            None => (
                1,
                CommittedSegment {
                    text: sentence
                        .get(starts[i]..starts[i + 1])
                        .unwrap_or("")
                        .to_string(),
                    syllables: Vec::new(),
                    source: SegmentSource::Raw,
                    selected: true,
                },
            ),
        };
        out.push(segment);
        i += width;
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_engine::syllable_id;
    use lingxi_engine::testkit::sample_dictionary;

    #[test]
    fn longest_match_prefers_long_words_and_marks_unknown_chars_raw() {
        let dict = sample_dictionary();
        let index = text_index(&dict);
        let segments = segment("中华人民共和国你好x", &index, &dict);
        let texts: Vec<&str> = segments.iter().map(|s| s.text.as_str()).collect();
        assert_eq!(texts, ["中华人民共和国", "你好", "x"]);
        assert!(segments.iter().all(|s| s.selected));
        assert!(matches!(segments[1].source, SegmentSource::Static(_)));
        assert_eq!(segments[2].source, SegmentSource::Raw);
        assert!(segments[2].syllables.is_empty());
        assert_eq!(
            segments[1].syllables,
            [syllable_id("ni").unwrap(), syllable_id("hao").unwrap()]
        );
    }

    #[test]
    fn longest_match_never_looks_past_max_syllables_chars() {
        use lingxi_engine::Entry;
        // 手写的合成词库：9 字词（文本长度不受音节数约束，词库照收）只能被不截断的实现整段吃下
        let dict = Dictionary::from_entries(vec![
            Entry::new("甲乙丙丁戊己庚辛壬", "jia", 9).unwrap(),
            Entry::new("甲", "jia", 1).unwrap(),
            Entry::new("乙丙丁戊己庚辛壬", "yi", 1).unwrap(),
        ])
        .unwrap();
        let index = text_index(&dict);
        let segments = segment("甲乙丙丁戊己庚辛壬", &index, &dict);
        let texts: Vec<&str> = segments.iter().map(|s| s.text.as_str()).collect();
        assert_eq!(texts, ["甲", "乙丙丁戊己庚辛壬"]);
        assert!(
            segments
                .iter()
                .all(|s| s.text.chars().count() <= MAX_SYLLABLES)
        );
    }

    #[test]
    fn a_text_with_several_readings_takes_the_likeliest_slot() {
        let dict = sample_dictionary();
        let index = text_index(&dict);
        // 样例里「行」有 xing 4000 与 hang 800 两个槽
        let segments = segment("行", &index, &dict);
        assert_eq!(segments[0].syllables, [syllable_id("xing").unwrap()]);
    }
}
