//! 加载（spec §8.3）：I/O 错误和未知版本保留原文件；仅坏内容尝试隔离。
//! 未读入或未成功隔离的表阻止整个 learner 保存，加载本身仍返回可用内存表。
use std::io::{self, ErrorKind};
use std::path::Path;

pub use super::load_report::{LoadBlock, LoadBlockReason, LoadReport};
use super::quarantine::quarantine;
use super::validation::{context_word_ok, word_ok};
use super::{
    COUNTS_FILE, CountRow, HEADER_PREFIX, NGRAM_FILE, NgramRow, Rows, WORDS_FILE, WordRow,
};
use crate::constants::{MAX_COUNTS, MAX_TRANSITIONS, MAX_USER_WORDS};
use lingxi_engine::{MAX_SYLLABLES, MAX_TEXT_BYTES, syllable_id};

pub fn load(dir: &Path) -> (Rows, LoadReport) {
    load_with(dir, &mut |p| std::fs::read(p), &mut quarantine)
}

/// 加载期逐行交给内存表，避免同时保留整份解析结果和已建好的表。
pub(crate) enum LoadRow {
    Tick(u32),
    Word(WordRow),
    Count(CountRow),
    Ngram(NgramRow),
}

pub(crate) fn load_into(dir: &Path, mut accept: impl FnMut(LoadRow) -> bool) -> LoadReport {
    let mut report = LoadReport::default();
    // 旧 `from_rows` 先建计数，再建用户词；驻留 id 会参与并列热度的淘汰顺序。
    for name in [COUNTS_FILE, WORDS_FILE, NGRAM_FILE] {
        let Some((tick, body)) = read_table(
            dir,
            name,
            &mut report,
            &mut |p| std::fs::read(p),
            &mut quarantine,
        ) else {
            continue;
        };
        accept(LoadRow::Tick(tick));
        for line in body.lines().skip(1).filter(|line| !line.is_empty()) {
            let row = match name {
                WORDS_FILE => parse_word(line).map(LoadRow::Word),
                COUNTS_FILE => parse_count(line).map(LoadRow::Count),
                _ => parse_ngram(line).map(LoadRow::Ngram),
            };
            if let Some(row) = row {
                if !accept(row) {
                    report.dropped_entries = report.dropped_entries.saturating_add(1);
                }
            } else {
                report.skipped_lines = report.skipped_lines.saturating_add(1);
            }
        }
    }
    // 加载诊断仍按 v1 的文件顺序展示。
    let order = |name: &str| match name {
        WORDS_FILE => 0,
        COUNTS_FILE => 1,
        _ => 2,
    };
    report.corrupt_files.sort_by_key(|name| order(name));
    report.blocked_files.sort_by_key(|block| order(&block.file));
    report
}

pub(crate) fn load_with(
    dir: &Path,
    read: &mut dyn FnMut(&Path) -> io::Result<Vec<u8>>,
    isolate: &mut dyn FnMut(&Path, &str) -> io::Result<()>,
) -> (Rows, LoadReport) {
    let mut report = LoadReport::default();
    let mut rows = Rows::default();
    for name in [WORDS_FILE, COUNTS_FILE, NGRAM_FILE] {
        let Some((tick, body)) = read_table(dir, name, &mut report, read, isolate) else {
            continue;
        };
        rows.tick = rows.tick.max(tick);
        match name {
            WORDS_FILE => rows.words = parse_body(&body, parse_word, &mut report, MAX_USER_WORDS),
            COUNTS_FILE => rows.counts = parse_body(&body, parse_count, &mut report, MAX_COUNTS),
            _ => rows.ngrams = parse_body(&body, parse_ngram, &mut report, MAX_TRANSITIONS),
        }
    }
    (rows, report)
}

/// 首行 `# lingxi-learning v1 tick=<u32>`，否则 None。
pub fn parse_header(content: &str) -> Option<u32> {
    content
        .lines()
        .next()?
        .strip_prefix(HEADER_PREFIX)?
        .parse()
        .ok()
}

/// 版本 token 原样保留，不以整数解析；未知格式不能按 v1 的 tick 规则判损坏。
fn unsupported_version(content: &str) -> Option<&str> {
    let token = content
        .lines()
        .next()?
        .strip_prefix("# lingxi-learning v")?
        .split(' ')
        .next()?;
    (!token.is_empty() && token != "1" && token.bytes().all(|b| b.is_ascii_digit()))
        .then_some(token)
}

fn read_table(
    dir: &Path,
    name: &str,
    report: &mut LoadReport,
    read: &mut dyn FnMut(&Path) -> io::Result<Vec<u8>>,
    isolate: &mut dyn FnMut(&Path, &str) -> io::Result<()>,
) -> Option<(u32, String)> {
    let bytes = match read(&dir.join(name)) {
        Ok(bytes) => bytes,
        Err(err) => {
            if err.kind() != ErrorKind::NotFound {
                report.block(name, LoadBlockReason::Read(err.kind()), err.to_string());
            }
            return None;
        }
    };
    if let Ok(content) = String::from_utf8(bytes) {
        if let Some(version) = unsupported_version(&content) {
            report.block(
                name,
                LoadBlockReason::UnsupportedVersion(version.into()),
                format!("unsupported learning version v{version}"),
            );
            return None;
        }
        if let Some(tick) = parse_header(&content) {
            return Some((tick, content));
        }
    }
    match isolate(dir, name) {
        Ok(()) => report.corrupt_files.push(name.into()),
        Err(err) => report.block(
            name,
            LoadBlockReason::Quarantine(err.kind()),
            err.to_string(),
        ),
    }
    None
}

fn parse_body<T>(
    content: &str,
    parse: fn(&str) -> Option<T>,
    report: &mut LoadReport,
    cap_hint: usize,
) -> Vec<T> {
    // 满容量文件先分配行槽，避免解析过程中反复扩容形成额外峰值。
    let lines = content
        .lines()
        .skip(1)
        .filter(|line| !line.is_empty())
        .count();
    let mut out = Vec::with_capacity(lines.min(cap_hint));
    for line in content.lines().skip(1).filter(|line| !line.is_empty()) {
        match parse(line) {
            Some(row) => out.push(row),
            None => report.skipped_lines = report.skipped_lines.saturating_add(1),
        }
    }
    out
}

/// 恰好三列。
fn columns(line: &str) -> Option<[&str; 3]> {
    let mut parts = line.split('\t');
    let cols = [parts.next()?, parts.next()?, parts.next()?];
    parts.next().is_none().then_some(cols)
}

fn parse_word(line: &str) -> Option<WordRow> {
    let [names, text, tick] = columns(line)?;
    let syllables: Vec<u16> = names.split(' ').map(syllable_id).collect::<Option<_>>()?;
    let ok = syllables.len() <= MAX_SYLLABLES && word_ok(text) && text.len() <= MAX_TEXT_BYTES;
    if !ok {
        return None;
    }
    Some(WordRow {
        syllables,
        text: text.to_string(),
        tick: tick.parse().ok()?,
    })
}

fn parse_count(line: &str) -> Option<CountRow> {
    let [text, heat, last_tick] = columns(line)?;
    let heat: f32 = heat.parse().ok()?;
    if !word_ok(text) || !heat.is_finite() || heat < 0.0 {
        return None;
    }
    Some(CountRow {
        text: text.to_string(),
        heat,
        last_tick: last_tick.parse().ok()?,
    })
}

fn parse_ngram(line: &str) -> Option<NgramRow> {
    let [context, word, count] = columns(line)?;
    let context: Vec<String> = context.split(' ').map(str::to_string).collect();
    let count: u32 = count.parse().ok()?;
    // 句首记号 `<s>` 只能在前文首位（spec §8.3，2026-09-24 修订（分期 4，句首上下文））
    let ok = (1..=2).contains(&context.len())
        && context
            .iter()
            .enumerate()
            .all(|(i, c)| context_word_ok(c, i))
        && word_ok(word)
        && count > 0;
    ok.then(|| NgramRow {
        context,
        word: word.to_string(),
        count,
    })
}

#[cfg(test)]
mod tests;
