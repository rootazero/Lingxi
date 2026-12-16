//! `count`：两遍一元最大概率切词统计。第一遍用权重先验切，第二遍用第一遍的一元计数切。
//! 语料按行分块，块内 rayon 并行、块间顺序合并，内存峰值 = 全局表 + 一块的局部表。
use std::io::{BufRead, BufReader};
use std::path::PathBuf;

use clap::Args;
use foldhash::HashMap;
use rayon::prelude::*;

use crate::character::write_counts;
use crate::counts::{Counts, write_bigram, write_unigram};
use crate::error::{Result, io_error};
use crate::segment::Lexicon;
use crate::vocab::read_vocab;

#[derive(Args)]
pub struct Options {
    #[arg(long)]
    pub vocab: PathBuf,
    #[arg(long = "corpus", required = true)]
    pub corpora: Vec<PathBuf>,
    /// Corpora that only feed word-to-word statistics. Unigram rows still come from
    /// `--corpus` alone, so a large web corpus can sharpen transitions without shifting
    /// which homophone a bare syllable prefers.
    #[arg(long = "bigram-corpus")]
    pub bigram_corpora: Vec<PathBuf>,
    #[arg(long)]
    pub out: PathBuf,
    #[arg(long, default_value_t = 2)]
    pub passes: usize,
    #[arg(long, default_value_t = 1.0)]
    pub kappa: f32,
    #[arg(long, default_value_t = 3)]
    pub min_bigram: u32,
    #[arg(long, default_value_t = 200_000)]
    pub chunk_lines: usize,
    /// Also emit raw character counts for base character-backoff packing.
    #[arg(long)]
    pub character: bool,
}

pub fn run(options: &Options) -> Result<()> {
    let vocab = read_vocab(&options.vocab)?;
    let (lexicon, counts) = count_corpora(&vocab, &options.corpora, options)?;
    write_unigram(&options.out.join("unigram.tsv"), &lexicon, &counts)?;
    let unigram_rows = counts.unigram.len();
    let (lexicon, counts) = if options.bigram_corpora.is_empty() {
        (lexicon, counts)
    } else {
        let all: Vec<PathBuf> = options
            .corpora
            .iter()
            .chain(&options.bigram_corpora)
            .cloned()
            .collect();
        count_corpora(&vocab, &all, options)?
    };
    write_bigram(
        &options.out.join("bigram.tsv"),
        &lexicon,
        &counts,
        options.min_bigram,
    )?;
    if options.character {
        write_counts(
            &options.out,
            &counts.characters,
            u64::from(options.min_bigram),
        )?;
    }
    println!(
        "wrote {} unigram rows and {} bigram pairs (>= {}) to {}",
        unigram_rows,
        counts
            .bigram
            .values()
            .filter(|&&c| c >= options.min_bigram)
            .count(),
        options.min_bigram,
        options.out.display()
    );
    Ok(())
}

/// Segment `corpora` in `passes` rounds; each later round segments with the previous counts.
fn count_corpora(
    vocab: &[crate::vocab::VocabEntry],
    corpora: &[PathBuf],
    options: &Options,
) -> Result<(Lexicon, Counts)> {
    let passes = options.passes.max(1);
    let mut lexicon = Lexicon::from_weights(vocab);
    let mut counts = Counts::default();
    for pass in 1..=passes {
        let with_bigram = pass == passes;
        counts = run_pass(
            &lexicon,
            corpora,
            with_bigram,
            options.chunk_lines,
            options.character,
        )?;
        println!(
            "pass {pass}: sentences: {}, tokens: {}, breaks: {}, unigram types: {}",
            counts.sentences,
            counts.tokens,
            counts.breaks,
            counts.unigram.len()
        );
        if pass < passes {
            lexicon = Lexicon::from_counts(vocab, &text_counts(&lexicon, &counts), options.kappa);
        }
    }
    Ok((lexicon, counts))
}

fn text_counts(lexicon: &Lexicon, counts: &Counts) -> HashMap<String, u64> {
    counts
        .unigram
        .iter()
        .filter_map(|(&id, &c)| Some((lexicon.text_of(id)?.to_string(), c)))
        .collect()
}

fn run_pass(
    lexicon: &Lexicon,
    corpora: &[PathBuf],
    with_bigram: bool,
    chunk_lines: usize,
    with_characters: bool,
) -> Result<Counts> {
    let mut total = Counts::default();
    for path in corpora {
        let file = std::fs::File::open(path).map_err(|e| io_error(path, e))?;
        let mut reader = BufReader::new(file).lines();
        loop {
            let mut chunk = Vec::with_capacity(chunk_lines.max(1));
            for line in reader.by_ref().take(chunk_lines.max(1)) {
                chunk.push(line.map_err(|e| io_error(path, e))?);
            }
            if chunk.is_empty() {
                break;
            }
            let part = count_chunk(lexicon, &chunk, with_bigram, with_characters);
            total = total.merge(part);
            eprintln!("{}: {} sentences so far", path.display(), total.sentences);
        }
    }
    Ok(total)
}

fn count_chunk(
    lexicon: &Lexicon,
    chunk: &[String],
    with_bigram: bool,
    with_characters: bool,
) -> Counts {
    chunk
        .par_iter()
        .fold(Counts::default, |mut counts, line| {
            counts.add_sentence_with_options(lexicon, line, with_bigram, with_characters);
            counts
        })
        .reduce(Counts::default, Counts::merge)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn chunk_counting_matches_sequential() {
        // 「你好」也需要「你」「好」各自是单字条目，理由同 counts.rs 里「长大」的注释。
        let lexicon = Lexicon::new(
            [("你", -2.0), ("好", -2.0), ("你好", -1.0), ("的", -1.0)]
                .map(|(t, p)| (t.to_string(), p)),
        );
        let lines: Vec<String> = (0..1000).map(|_| "你好的".to_string()).collect();
        let parallel = count_chunk(&lexicon, &lines, true, true);
        let mut sequential = Counts::default();
        for line in &lines {
            sequential.add_sentence_with_options(&lexicon, line, true, true);
        }
        assert_eq!(parallel.sentences, sequential.sentences);
        assert_eq!(parallel.unigram, sequential.unigram);
        assert_eq!(parallel.bigram, sequential.bigram);
        assert_eq!(parallel.start, sequential.start);
        assert_eq!(parallel.characters.unigram, sequential.characters.unigram);
        assert_eq!(parallel.characters.start, sequential.characters.start);
        assert_eq!(parallel.characters.bigram, sequential.characters.bigram);
        assert_eq!(parallel.characters.trigram, sequential.characters.trigram);
    }

    #[test]
    fn run_pass_reads_all_files_in_chunks() {
        let dir = tempfile::tempdir().unwrap();
        let a = dir.path().join("a.txt");
        let b = dir.path().join("b.txt");
        std::fs::write(&a, "你好的\n你好的\n你好的\n").unwrap();
        std::fs::write(&b, "你好\n").unwrap();
        // 「你好」也需要「你」「好」各自是单字条目，理由同 counts.rs 里「长大」的注释。
        let lexicon = Lexicon::new(
            [("你", -2.0), ("好", -2.0), ("你好", -1.0), ("的", -1.0)]
                .map(|(t, p)| (t.to_string(), p)),
        );
        let counts = run_pass(&lexicon, &[a, b], true, 2, false).unwrap();
        assert_eq!(counts.sentences, 4);
        assert_eq!(counts.unigram[&lexicon.id_of("你好").unwrap()], 4);
        assert_eq!(
            counts.bigram[&(lexicon.id_of("你好").unwrap(), lexicon.id_of("的").unwrap())],
            3
        );
        assert!(counts.characters.unigram.is_empty());
    }

    #[test]
    fn character_collection_is_opt_in() {
        let dir = tempfile::tempdir().unwrap();
        let corpus = dir.path().join("a.txt");
        std::fs::write(&corpus, "你好的\n").unwrap();
        let lexicon = Lexicon::new(
            [
                ("你", -2.0),
                ("好", -2.0),
                ("你好", -1.0),
                ("好的", -1.0),
                ("的", -1.0),
            ]
            .map(|(t, p)| (t.to_string(), p)),
        );
        let enabled = run_pass(&lexicon, std::slice::from_ref(&corpus), true, 2, true).unwrap();
        assert_eq!(enabled.characters.unigram[&'你'], 1);
        assert_eq!(enabled.characters.start[&'你'], 1);
        assert_eq!(enabled.characters.trigram[&('你', '好', '的')], 1);
        let disabled = run_pass(&lexicon, &[corpus], true, 2, false).unwrap();
        assert!(disabled.characters.unigram.is_empty());
    }
}
