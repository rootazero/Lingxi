//! Raw character counting and character-backoff packing.
use std::io::{BufRead, BufReader};
use std::path::{Path, PathBuf};

use foldhash::HashMap;
use lm::CharTables;

use crate::error::{Error, Result, io_error, parse_error, write_bytes};
use crate::segment::Lexicon;

#[derive(Default)]
pub struct CharCounts {
    pub unigram: HashMap<char, u64>,
    pub start: HashMap<char, u64>,
    pub bigram: HashMap<(char, char), u64>,
    pub trigram: HashMap<(char, char, char), u64>,
}

impl CharCounts {
    pub fn add_line(&mut self, line: &str) {
        let mut chars = line.chars().filter(|c| !c.is_whitespace());
        let Some(mut previous) = chars.next() else {
            return;
        };
        *self.start.entry(previous).or_insert(0) += 1;
        *self.unigram.entry(previous).or_insert(0) += 1;
        for next in chars {
            *self.unigram.entry(next).or_insert(0) += 1;
            *self.bigram.entry((previous, next)).or_insert(0) += 1;
            previous = next;
        }
    }

    pub fn merge(mut self, other: CharCounts) -> CharCounts {
        for (c, count) in other.unigram {
            *self.unigram.entry(c).or_insert(0) += count;
        }
        for (c, count) in other.start {
            *self.start.entry(c).or_insert(0) += count;
        }
        for (pair, count) in other.bigram {
            *self.bigram.entry(pair).or_insert(0) += count;
        }
        for (triple, count) in other.trigram {
            *self.trigram.entry(triple).or_insert(0) += count;
        }
        self
    }

    pub fn add_line_with_lexicon(&mut self, line: &str, lexicon: &Lexicon) {
        self.add_line(line);
        let chars: Vec<char> = line.chars().filter(|c| !c.is_whitespace()).collect();
        for triple in chars.windows(3) {
            if lexicon.has_two_char_prefix(triple[1], triple[2]) {
                *self
                    .trigram
                    .entry((triple[0], triple[1], triple[2]))
                    .or_insert(0) += 1;
            }
        }
    }
}

pub fn write_counts(dir: &Path, counts: &CharCounts, min_bigram: u64) -> Result<()> {
    let mut unigram: Vec<(char, u64)> = counts
        .unigram
        .iter()
        .map(|(&c, &count)| (c, count))
        .collect();
    unigram.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(&b.0)));
    let mut out = String::new();
    for (c, count) in unigram {
        out.push_str(&format!("{c}\t{count}\n"));
    }
    write_bytes(&dir.join("char-unigram.tsv"), out.as_bytes())?;

    let mut start: Vec<(char, u64)> = counts.start.iter().map(|(&c, &count)| (c, count)).collect();
    start.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(&b.0)));
    out.clear();
    for (c, count) in start {
        out.push_str(&format!("{c}\t{count}\n"));
    }
    write_bytes(&dir.join("char-start.tsv"), out.as_bytes())?;

    let mut pairs: Vec<(char, char, u64)> = counts
        .bigram
        .iter()
        .filter(|&(_, &count)| count >= min_bigram)
        .map(|(&(previous, next), &count)| (previous, next, count))
        .collect();
    pairs.sort_by(|a, b| a.0.cmp(&b.0).then(b.2.cmp(&a.2)).then(a.1.cmp(&b.1)));
    out.clear();
    for (previous, next, count) in pairs {
        out.push_str(&format!("{previous}\t{next}\t{count}\n"));
    }
    write_bytes(&dir.join("char-bigram.tsv"), out.as_bytes())?;

    let mut triples: Vec<(char, char, char, u64)> = counts
        .trigram
        .iter()
        .filter(|&(_, &count)| count >= min_bigram)
        .map(|(&(first, second, third), &count)| (first, second, third, count))
        .collect();
    triples.sort_by(|a, b| (a.0, a.1, a.2).cmp(&(b.0, b.1, b.2)).then(b.3.cmp(&a.3)));
    out.clear();
    for (first, second, third, count) in triples {
        out.push_str(&format!("{first}\t{second}\t{third}\t{count}\n"));
    }
    write_bytes(&dir.join("char-trigram.tsv"), out.as_bytes())
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct CharacterStats {
    pub start_rows: usize,
    pub start_kept: usize,
    pub pair_rows: usize,
    pub pair_kept: usize,
    pub pair_pruned_min: usize,
    pub pair_pruned_floor: usize,
    pub triple_rows: usize,
    pub triple_kept: usize,
    pub triple_pruned_min: usize,
    pub triple_pruned_floor: usize,
}

pub fn character_paths(dir: &Path) -> [PathBuf; 3] {
    [
        dir.join("char-unigram.tsv"),
        dir.join("char-start.tsv"),
        dir.join("char-bigram.tsv"),
    ]
}

pub fn build_character_tables(dir: &Path, min_bigram: u32) -> Result<(CharTables, CharacterStats)> {
    let paths = character_paths(dir);
    if let Some(missing) = paths.iter().find(|path| !path.is_file()) {
        return Err(Error::Invalid(format!(
            "incomplete character counts: missing {}",
            missing.display()
        )));
    }
    let unigram = read_char_column(&paths[0])?;
    let start = read_char_column(&paths[1])?;
    let total: u64 = unigram.values().sum();
    let lines: u64 = start.values().sum();
    if total == 0 || lines == 0 {
        return Err(Error::Invalid(
            "character counts require nonzero character and line totals".into(),
        ));
    }
    let mut stats = CharacterStats {
        start_rows: start.len(),
        ..CharacterStats::default()
    };
    let mut start_rows = Vec::new();
    for (c, count) in start {
        let Some(&char_count) = unigram.get(&c) else {
            return Err(Error::Invalid(format!(
                "character start {c:?} has no unigram count"
            )));
        };
        let backoff = pmi(count, total, lines, char_count);
        if backoff > -4.0 {
            start_rows.push((c as u32, backoff));
            stats.start_kept += 1;
        }
    }
    let mut pair_rows = Vec::new();
    let mut observed_pairs = HashMap::default();
    for_each_char_bigram(&paths[2], |previous, next, count| {
        stats.pair_rows += 1;
        observed_pairs.insert((previous, next), count);
        if count < u64::from(min_bigram) {
            stats.pair_pruned_min += 1;
            return Ok(());
        }
        let (Some(&left), Some(&right)) = (unigram.get(&previous), unigram.get(&next)) else {
            return Err(Error::Invalid(format!(
                "character pair {previous:?}{next:?} has no unigram count"
            )));
        };
        let backoff = pmi(count, total, left, right);
        if backoff > -4.0 {
            pair_rows.push((previous as u32, next as u32, backoff));
            stats.pair_kept += 1;
        } else {
            stats.pair_pruned_floor += 1;
        }
        Ok(())
    })?;
    let trigram_path = dir.join("char-trigram.tsv");
    if !trigram_path.is_file() {
        return Ok((CharTables::from_rows(start_rows, pair_rows)?, stats));
    }
    let mut triple_rows = Vec::new();
    for_each_char_trigram(&trigram_path, |first, second, third, count| {
        stats.triple_rows += 1;
        if count < u64::from(min_bigram) {
            stats.triple_pruned_min += 1;
            return Ok(());
        }
        let (Some(&left), Some(&right)) = (
            observed_pairs.get(&(first, second)),
            observed_pairs.get(&(second, third)),
        ) else {
            return Err(Error::Invalid(format!(
                "character triple {first:?}{second:?}{third:?} lacks boundary bigram counts"
            )));
        };
        let backoff = pmi(count, unigram[&second], left, right);
        if backoff > -4.0 {
            triple_rows.push((first as u32, second as u32, third as u32, backoff));
            stats.triple_kept += 1;
        } else {
            stats.triple_pruned_floor += 1;
        }
        Ok(())
    })?;
    Ok((
        CharTables::from_rows_with_triples(start_rows, pair_rows, triple_rows)?,
        stats,
    ))
}

fn pmi(count: u64, total: u64, left: u64, right: u64) -> f32 {
    ((count as f64 * total as f64) / (left as f64 * right as f64))
        .ln()
        .clamp(-4.0, 0.0) as f32
}

fn read_char_column(path: &Path) -> Result<HashMap<char, u64>> {
    let file = std::fs::File::open(path).map_err(|e| io_error(path, e))?;
    let mut out = HashMap::default();
    for (index, line) in BufReader::new(file).lines().enumerate() {
        let line = line.map_err(|e| io_error(path, e))?;
        if line.is_empty() {
            continue;
        }
        let (text, count) = line
            .split_once('\t')
            .ok_or_else(|| parse_error(path, index + 1, "expected `char<TAB>count`"))?;
        let c = parse_char(path, index + 1, text)?;
        let count = count
            .parse::<u64>()
            .map_err(|_| parse_error(path, index + 1, "bad character count"))?;
        if out.insert(c, count).is_some() {
            return Err(parse_error(path, index + 1, "duplicate character"));
        }
    }
    Ok(out)
}

fn for_each_char_bigram(
    path: &Path,
    mut f: impl FnMut(char, char, u64) -> Result<()>,
) -> Result<()> {
    let file = std::fs::File::open(path).map_err(|e| io_error(path, e))?;
    for (index, line) in BufReader::new(file).lines().enumerate() {
        let line = line.map_err(|e| io_error(path, e))?;
        if line.is_empty() {
            continue;
        }
        let mut columns = line.split('\t');
        let (Some(previous), Some(next), Some(count), None) = (
            columns.next(),
            columns.next(),
            columns.next(),
            columns.next(),
        ) else {
            return Err(parse_error(
                path,
                index + 1,
                "expected `previous<TAB>next<TAB>count`",
            ));
        };
        let previous = parse_char(path, index + 1, previous)?;
        let next = parse_char(path, index + 1, next)?;
        let count = count
            .parse::<u64>()
            .map_err(|_| parse_error(path, index + 1, "bad character pair count"))?;
        f(previous, next, count)?;
    }
    Ok(())
}

fn for_each_char_trigram(
    path: &Path,
    mut f: impl FnMut(char, char, char, u64) -> Result<()>,
) -> Result<()> {
    let file = std::fs::File::open(path).map_err(|e| io_error(path, e))?;
    for (index, line) in BufReader::new(file).lines().enumerate() {
        let line = line.map_err(|e| io_error(path, e))?;
        if line.is_empty() {
            continue;
        }
        let mut columns = line.split('\t');
        let (Some(first), Some(second), Some(third), Some(count), None) = (
            columns.next(),
            columns.next(),
            columns.next(),
            columns.next(),
            columns.next(),
        ) else {
            return Err(parse_error(
                path,
                index + 1,
                "expected `first<TAB>second<TAB>third<TAB>count`",
            ));
        };
        let first = parse_char(path, index + 1, first)?;
        let second = parse_char(path, index + 1, second)?;
        let third = parse_char(path, index + 1, third)?;
        let count = count
            .parse::<u64>()
            .map_err(|_| parse_error(path, index + 1, "bad character triple count"))?;
        f(first, second, third, count)?;
    }
    Ok(())
}

fn parse_char(path: &Path, line: usize, text: &str) -> Result<char> {
    let mut chars = text.chars();
    let Some(c) = chars.next() else {
        return Err(parse_error(path, line, "empty character"));
    };
    if chars.next().is_some() {
        return Err(parse_error(path, line, "expected one Unicode scalar"));
    }
    Ok(c)
}

#[cfg(test)]
mod tests {
    use super::{CharCounts, build_character_tables, write_counts};
    use lm::CharacterModel;

    #[test]
    fn raw_lines_count_unicode_scalars_without_cross_line_pairs() {
        let mut counts = CharCounts::default();
        for line in [" A😀", "B A", "", "   "] {
            counts.add_line(line);
        }
        assert_eq!(counts.unigram[&'A'], 2);
        assert_eq!(counts.unigram[&'😀'], 1);
        assert_eq!(counts.unigram[&'B'], 1);
        assert_eq!(counts.start[&'A'], 1);
        assert_eq!(counts.start[&'B'], 1);
        assert_eq!(counts.bigram[&('A', '😀')], 1);
        assert_eq!(counts.bigram[&('B', 'A')], 1);
        assert_eq!(counts.bigram.get(&('😀', 'B')), None);
        assert_eq!(counts.unigram.values().sum::<u64>(), 4);
        assert_eq!(counts.start.values().sum::<u64>(), 2);
    }

    #[test]
    fn chunk_merge_and_tsv_output_are_deterministic() {
        let lines = ["甲 乙", "乙😀", "甲😀", "甲乙"];
        let sequential = lines
            .iter()
            .fold(CharCounts::default(), |mut counts, line| {
                counts.add_line(line);
                counts
            });
        let merged = lines
            .chunks(2)
            .map(|chunk| {
                chunk
                    .iter()
                    .fold(CharCounts::default(), |mut counts, line| {
                        counts.add_line(line);
                        counts
                    })
            })
            .fold(CharCounts::default(), CharCounts::merge);
        assert_eq!(sequential.unigram, merged.unigram);
        assert_eq!(sequential.start, merged.start);
        assert_eq!(sequential.bigram, merged.bigram);

        let dir = tempfile::tempdir().unwrap();
        write_counts(dir.path(), &sequential, 1).unwrap();
        let first = [
            "char-unigram.tsv",
            "char-start.tsv",
            "char-bigram.tsv",
            "char-trigram.tsv",
        ]
        .map(|name| std::fs::read(dir.path().join(name)).unwrap());
        let reversed = lines
            .iter()
            .rev()
            .fold(CharCounts::default(), |mut counts, line| {
                counts.add_line(line);
                counts
            });
        write_counts(dir.path(), &reversed, 1).unwrap();
        let second = [
            "char-unigram.tsv",
            "char-start.tsv",
            "char-bigram.tsv",
            "char-trigram.tsv",
        ]
        .map(|name| std::fs::read(dir.path().join(name)).unwrap());
        assert_eq!(first, second);
        let pairs = String::from_utf8(second[2].clone()).unwrap();
        assert!(!pairs.contains("😀\t甲"));
    }

    #[test]
    fn pack_computes_clamped_pmi_and_rejects_partial_inputs() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(
            dir.path().join("char-unigram.tsv"),
            "A\t5000\nB\t4000\nC\t1000\n",
        )
        .unwrap();
        std::fs::write(dir.path().join("char-start.tsv"), "A\t50\nB\t1\n").unwrap();
        std::fs::write(
            dir.path().join("char-bigram.tsv"),
            "A\tC\t1000\nB\tC\t100\nA\tB\t1\nC\tB\t100\n",
        )
        .unwrap();
        std::fs::write(dir.path().join("char-trigram.tsv"), "A\tC\tB\t10\n").unwrap();
        let (tables, stats) = build_character_tables(dir.path(), 1).unwrap();
        let model = CharacterModel::from_tables(&tables);
        assert_eq!(model.start_backoff('A'), Some(0.0));
        assert!((model.start_backoff('B').unwrap() + 3.015535).abs() < 0.001);
        assert_eq!(model.pair_backoff('A', 'C'), Some(0.0));
        assert!((model.pair_backoff('B', 'C').unwrap() + 1.3863).abs() < 0.001);
        assert_eq!(model.pair_backoff('A', 'B'), None);
        assert!(
            (model.triple_backoff('A', 'C', 'B').unwrap() + std::f32::consts::LN_10).abs() < 0.001
        );
        assert_eq!(model.triple_backoff('A', 'C', 'A'), Some(-4.0));
        assert_eq!(stats.pair_rows, 4);
        assert_eq!(stats.pair_kept, 3);
        assert_eq!(stats.start_kept, 2);
        assert_eq!(stats.triple_rows, 1);
        assert_eq!(stats.triple_kept, 1);

        let (capped, _) = build_character_tables(dir.path(), 1001).unwrap();
        let capped = CharacterModel::from_tables(&capped);
        assert_eq!(capped.pair_backoff('A', 'C'), None);
        assert_eq!(capped.pair_backoff('B', 'C'), None);

        std::fs::remove_file(dir.path().join("char-start.tsv")).unwrap();
        assert!(build_character_tables(dir.path(), 1).is_err());
    }
}
