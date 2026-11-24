use crate::{LevelTable, StatisticsAvailability, StatisticsStore, Usage, VocabularyEntry};
use std::fs::{self, File, OpenOptions};
use std::io::{self, BufRead, BufReader, Read, Seek, SeekFrom, Write};
use std::path::Path;
impl StatisticsStore {
    pub fn open(d: &Path, l: Option<&Path>) -> Self {
        if fs::create_dir_all(d).is_err() {
            return Self::with_levels(l);
        }
        let mut s = Self::open_read_only(d, l);
        s.directory = Some(d.to_path_buf());
        s
    }

    fn with_levels(l: Option<&Path>) -> Self {
        Self::in_memory(
            l.and_then(|p| fs::read_to_string(p).ok())
                .and_then(|x| LevelTable::parse(&x).ok()),
        )
    }

    /// Loads saved snapshots without creating a directory or enabling writes.
    pub fn open_read_only(directory: &Path, levels: Option<&Path>) -> Self {
        let mut s = Self::with_levels(levels);
        s.availability.usage = read_complete_rows(&directory.join("usage-v1.tsv"), |x| {
            let p: Vec<_> = x.split('\t').collect();
            if p.len() == 5
                && let (Ok(day), Ok(a), Ok(b), Ok(c), Ok(e)) = (
                    p[0].parse(),
                    p[1].parse(),
                    p[2].parse(),
                    p[3].parse(),
                    p[4].parse(),
                )
            {
                s.usage.entry(day).or_default().add_assign(Usage {
                    hanzi: a,
                    chinese_words: b,
                    english_words: c,
                    commits: e,
                })
            }
        })
        .is_ok();
        s.availability.vocabulary =
            read_complete_rows(&directory.join("english-vocabulary-v1.tsv"), |x| {
                let p: Vec<_> = x.split('\t').collect();
                if p.len() == 5
                    && let (Ok(a), Ok(b), Ok(c), Ok(day)) =
                        (p[1].parse(), p[2].parse(), p[3].parse(), p[4].parse())
                    && let Some(word) = crate::valid_word(p[0])
                {
                    s.vocabulary.insert(
                        word,
                        VocabularyEntry {
                            seen: a,
                            committed: b,
                            used: c,
                            first_seen_day: day,
                        },
                    );
                }
            })
            .is_ok();
        s
    }

    pub fn snapshot_availability(&self) -> StatisticsAvailability {
        self.availability
    }

    pub fn persistence_available(&self) -> bool {
        self.directory.as_ref().is_some_and(|p| p.is_dir())
    }
    pub fn persist(&mut self) -> io::Result<()> {
        if !self.enabled {
            return Ok(());
        }
        let d = self
            .directory
            .clone()
            .ok_or_else(|| io::Error::other("persistence unavailable"))?;
        let mut f = open_append_log(&d.join("usage-v1.tsv"), !self.pending_usage.is_empty())?;
        for (day, u) in &self.pending_usage {
            writeln!(
                f,
                "{day}\t{}\t{}\t{}\t{}",
                u.hanzi, u.chinese_words, u.english_words, u.commits
            )?
        }
        f.flush()?;
        self.pending_usage.clear();
        compact_usage(&d.join("usage-v1.tsv"))?;
        let mut f = open_append_log(
            &d.join("english-vocabulary-v1.tsv"),
            !self.dirty_words.is_empty(),
        )?;
        for w in &self.dirty_words {
            if let Some(v) = self.vocabulary.get(w) {
                writeln!(
                    f,
                    "{w}\t{}\t{}\t{}\t{}",
                    v.seen, v.committed, v.used, v.first_seen_day
                )?
            }
        }
        f.flush()?;
        compact_vocab(&d.join("english-vocabulary-v1.tsv"))?;
        self.pending_usage.clear();
        self.dirty_words.clear();
        Ok(())
    }
}
fn open_append_log(path: &Path, has_records: bool) -> io::Result<File> {
    let mut file = OpenOptions::new()
        .create(true)
        .read(has_records)
        .append(true)
        .open(path)?;
    if has_records && file.metadata()?.len() != 0 {
        file.seek(SeekFrom::End(-1))?;
        let mut last = [0];
        file.read_exact(&mut last)?;
        if last[0] != b'\n' {
            // A bare newline could revive a syntactically valid but unfinished row.
            // Both formats require exactly five fields with a numeric last field,
            // so this suffix invalidates any torn row before the following append.
            file.write_all(b"\t!\n")?;
        }
    }
    Ok(file)
}

fn read_complete_rows(path: &Path, row: impl FnMut(&str)) -> io::Result<()> {
    let file = match File::open(path) {
        Ok(file) => file,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(()),
        Err(error) => return Err(error),
    };
    parse_complete_rows(BufReader::new(file), row)
}

fn parse_complete_rows(mut reader: impl BufRead, mut row: impl FnMut(&str)) -> io::Result<()> {
    let mut bytes = Vec::new();
    loop {
        bytes.clear();
        reader.read_until(b'\n', &mut bytes)?;
        let Some(line) = bytes.strip_suffix(b"\n") else {
            return Ok(());
        };
        if let Ok(text) = std::str::from_utf8(line.strip_suffix(b"\r").unwrap_or(line)) {
            row(text);
        }
    }
}
fn exceeds_compaction_threshold(path: &Path, threshold: usize) -> io::Result<bool> {
    let file = match File::open(path) {
        Ok(file) => file,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(false),
        Err(error) => return Err(error),
    };
    let mut count = 0;
    let mut reader = BufReader::new(file);
    // Match the previous physical-row threshold, including a torn tail.
    while reader.skip_until(b'\n')? != 0 {
        count += 1;
    }
    Ok(count > threshold)
}
fn compact_usage(path: &Path) -> io::Result<()> {
    if !exceeds_compaction_threshold(path, 2000)? {
        return Ok(());
    }
    let mut rows: std::collections::BTreeMap<crate::DayKey, Usage> =
        std::collections::BTreeMap::new();
    parse_complete_rows(BufReader::new(File::open(path)?), |line| {
        let p: Vec<_> = line.split('\t').collect();
        if p.len() == 5
            && let (Ok(d), Ok(a), Ok(b), Ok(c), Ok(e)) = (
                p[0].parse(),
                p[1].parse(),
                p[2].parse(),
                p[3].parse(),
                p[4].parse(),
            )
        {
            rows.entry(d).or_default().add_assign(Usage {
                hanzi: a,
                chinese_words: b,
                english_words: c,
                commits: e,
            });
        }
    })?;
    let tmp = path.with_extension("tsv.tmp");
    let mut f = File::create(&tmp)?;
    for (d, u) in rows {
        writeln!(
            f,
            "{d}\t{}\t{}\t{}\t{}",
            u.hanzi, u.chinese_words, u.english_words, u.commits
        )?;
    }
    f.flush()?;
    fs::rename(tmp, path)
}
fn compact_vocab(path: &Path) -> io::Result<()> {
    if !exceeds_compaction_threshold(path, 4000)? {
        return Ok(());
    }
    let mut rows = std::collections::BTreeMap::new();
    parse_complete_rows(BufReader::new(File::open(path)?), |line| {
        let p: Vec<_> = line.split('\t').collect();
        if p.len() == 5
            && let (Ok(a), Ok(b), Ok(c), Ok(d)) =
                (p[1].parse(), p[2].parse(), p[3].parse(), p[4].parse())
            && let Some(word) = crate::valid_word(p[0])
        {
            rows.insert(
                word,
                VocabularyEntry {
                    seen: a,
                    committed: b,
                    used: c,
                    first_seen_day: d,
                },
            );
        }
    })?;
    let tmp = path.with_extension("tsv.tmp");
    let mut f = File::create(&tmp)?;
    for (w, v) in rows {
        writeln!(
            f,
            "{w}\t{}\t{}\t{}\t{}",
            v.seen, v.committed, v.used, v.first_seen_day
        )?;
    }
    f.flush()?;
    fs::rename(tmp, path)
}
#[cfg(test)]
mod tests {
    use crate::{EnglishCommitKind, StatisticsDate, StatisticsStore, UsageDelta};
    use std::fs;
    use std::sync::atomic::{AtomicUsize, Ordering};
    static NEXT_DIR: AtomicUsize = AtomicUsize::new(0);
    fn key(mut n: usize) -> String {
        let mut s = String::new();
        loop {
            s.push((b'a' + (n % 26) as u8) as char);
            n /= 26;
            if n == 0 {
                break;
            }
        }
        s
    }
    fn dir() -> std::path::PathBuf {
        let p = std::env::temp_dir().join(format!(
            "stats-{}-{}",
            std::process::id(),
            NEXT_DIR.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(&p).unwrap();
        p
    }
    fn snapshot(s: &StatisticsStore) -> crate::StatisticsSummary {
        s.summary(StatisticsDate {
            today: 20261124,
            rolling_week_start: 20261118,
            current_week_start: 20261123,
        })
    }
    #[test]
    fn read_only_missing_directory_does_not_create_it() {
        let p = dir();
        let missing = p.join("missing");
        let s = StatisticsStore::open_read_only(&missing, None);
        assert_eq!(
            s.snapshot_availability(),
            crate::StatisticsAvailability {
                usage: true,
                vocabulary: true
            }
        );
        assert_eq!(snapshot(&s).usage.total.hanzi, 0);
        assert!(!missing.exists());
        fs::remove_dir_all(p).unwrap();
    }
    #[test]
    fn read_only_partial_and_unterminated_log() {
        let p = dir();
        let usage = p.join("usage-v1.tsv");
        let data = b"20261123\t4\t1\t0\t1\n20261124\t9\t1\t0\t1";
        fs::write(&usage, data).unwrap();
        fs::create_dir(p.join("english-vocabulary-v1.tsv")).unwrap();
        let entries = || {
            fs::read_dir(&p)
                .unwrap()
                .map(|x| x.unwrap().file_name())
                .collect::<std::collections::BTreeSet<_>>()
        };
        let before = entries();
        let s = StatisticsStore::open_read_only(&p, None);
        assert_eq!(
            s.snapshot_availability(),
            crate::StatisticsAvailability {
                usage: true,
                vocabulary: false
            }
        );
        assert_eq!(snapshot(&s).usage.total.hanzi, 4);
        assert_eq!(fs::read(usage).unwrap(), data);
        assert_eq!(entries(), before);
        fs::remove_dir_all(p).unwrap();
    }
    #[test]
    fn live_and_saved_parsers_keep_complete_rows_after_corrupt_rows() {
        let p = dir();
        fs::write(
            p.join("usage-v1.tsv"),
            b"invalid\n\xff\n20261123\t4\t1\t0\t1\n",
        )
        .unwrap();
        fs::write(
            p.join("english-vocabulary-v1.tsv"),
            "alpha\t1\t0\t0\t20261123\ninvalid\nalpha\t3\t0\t0\t20261123\nalpha\t0\t0\t0\t20261124",
        )
        .unwrap();
        let live = snapshot(&StatisticsStore::open(&p, None));
        assert_eq!(live, snapshot(&StatisticsStore::open_read_only(&p, None)));
        assert_eq!(live.usage.total.hanzi, 4);
        assert_eq!(live.vocabulary.familiar, 1);
        fs::remove_dir_all(p).unwrap();
    }
    #[test]
    fn restart_and_fold() {
        let p = dir();
        fs::write(
            p.join("usage-v1.tsv"),
            "1\t1\t0\t0\t1\n1\t2\t0\t0\t2\nbad\n",
        )
        .unwrap();
        let s = StatisticsStore::open(&p, None);
        assert_eq!(
            s.summary(StatisticsDate {
                today: 1,
                rolling_week_start: 0,
                current_week_start: 0
            })
            .usage
            .total
            .commits,
            3
        );
        fs::remove_dir_all(p).unwrap()
    }
    #[test]
    fn usage_compaction_has_exact_boundary_and_folds_repeated_days() {
        let p = dir();
        let mut s = StatisticsStore::open(&p, None);
        for day in 1..=2000 {
            s.record_usage(day, UsageDelta::from_text("x", EnglishCommitKind::Direct));
        }
        s.persist().unwrap();
        assert_eq!(
            fs::read_to_string(p.join("usage-v1.tsv"))
                .unwrap()
                .lines()
                .count(),
            2000
        );
        s.record_usage(1, UsageDelta::from_text("x", EnglishCommitKind::Direct));
        s.persist().unwrap();
        assert_eq!(
            fs::read_to_string(p.join("usage-v1.tsv"))
                .unwrap()
                .lines()
                .count(),
            2000
        );
        let r = StatisticsStore::open(&p, None);
        assert_eq!(
            r.summary(StatisticsDate {
                today: 1,
                rolling_week_start: 0,
                current_week_start: 0
            })
            .usage
            .today
            .commits,
            2
        );
        fs::remove_dir_all(p).unwrap();
    }

    #[test]
    fn append_after_torn_tails_keeps_new_records_without_reviving_old_fragments() {
        let p = dir();
        let usage = p.join("usage-v1.tsv");
        let vocabulary = p.join("english-vocabulary-v1.tsv");
        let saved_usage = "20261122\t4\t1\t0\t1\n20261123\t99\t0\t0\t99";
        let saved_vocabulary = "alpha\t1\t0\t0\t20261122\ntorn";
        fs::write(&usage, saved_usage).unwrap();
        fs::write(&vocabulary, saved_vocabulary).unwrap();
        let mut s = StatisticsStore::open(&p, None);
        assert_eq!(fs::read_to_string(&usage).unwrap(), saved_usage);
        assert_eq!(fs::read_to_string(&vocabulary).unwrap(), saved_vocabulary);
        s.record_usage(
            20261124,
            UsageDelta::from_text("字", EnglishCommitKind::Direct),
        );
        s.record_exposure(20261124, "hello");
        s.persist().unwrap();
        s.persist().unwrap();

        let reloaded = StatisticsStore::open_read_only(&p, None);
        assert_eq!(snapshot(&reloaded).usage.total.hanzi, 5);
        assert_eq!(snapshot(&reloaded).usage.today.commits, 1);
        assert_eq!(reloaded.usage.len(), 2);
        assert_eq!(
            reloaded
                .vocabulary
                .keys()
                .map(String::as_str)
                .collect::<Vec<_>>(),
            ["alpha", "hello"]
        );
        fs::remove_dir_all(p).unwrap();
    }

    #[test]
    fn compaction_does_not_promote_torn_rows() {
        let p = dir();
        let usage = p.join("usage-v1.tsv");
        let vocabulary = p.join("english-vocabulary-v1.tsv");
        fs::write(&usage, "1\t1\t0\t0\t1\n".repeat(2001) + "2\t99\t0\t0\t99").unwrap();
        fs::write(
            &vocabulary,
            "hello\t1\t0\t0\t1\n".repeat(4001) + "torn\t99\t0\t0\t1",
        )
        .unwrap();
        let assert_counts = |s: &StatisticsStore| {
            assert_eq!(s.usage.len(), 1);
            assert_eq!(s.usage[&1].commits, 2001);
            assert_eq!(s.vocabulary.len(), 1);
            assert_eq!(s.vocabulary["hello"].seen, 1);
        };
        let mut s = StatisticsStore::open(&p, None);
        assert_counts(&s);
        s.persist().unwrap();
        assert_counts(&StatisticsStore::open_read_only(&p, None));
        assert_counts(&StatisticsStore::open(&p, None));
        assert_eq!(fs::read_to_string(usage).unwrap().lines().count(), 1);
        assert_eq!(fs::read_to_string(vocabulary).unwrap().lines().count(), 1);
        fs::remove_dir_all(p).unwrap();
    }

    #[test]
    fn compaction_failure_preserves_usage_and_retry_compacts() {
        let p = dir();
        let path = p.join("usage-v1.tsv");
        let mut text = String::new();
        for day in 1..=2000 {
            text.push_str(&format!("{day}\t1\t0\t0\t1\n"));
        }
        text.push_str("1\t1\t0\t0\t1\n");
        fs::write(&path, text).unwrap();
        fs::create_dir(path.with_extension("tsv.tmp")).unwrap();
        let mut s = StatisticsStore::open(&p, None);
        s.record_usage(1, UsageDelta::from_text("x", EnglishCommitKind::Direct));
        assert!(s.persist().is_err());
        assert!(s.pending_usage.is_empty());
        assert_eq!(fs::read_to_string(&path).unwrap().lines().count(), 2002);
        assert_eq!(
            StatisticsStore::open(&p, None)
                .summary(StatisticsDate {
                    today: 1,
                    rolling_week_start: 0,
                    current_week_start: 0
                })
                .usage
                .today
                .commits,
            3
        );
        fs::remove_dir(path.with_extension("tsv.tmp")).unwrap();
        s.persist().unwrap();
        assert_eq!(fs::read_to_string(&path).unwrap().lines().count(), 2000);
        assert_eq!(
            StatisticsStore::open(&p, None)
                .summary(StatisticsDate {
                    today: 1,
                    rolling_week_start: 0,
                    current_week_start: 0
                })
                .usage
                .today
                .commits,
            3
        );
        fs::remove_dir_all(p).unwrap();
    }

    #[test]
    fn vocabulary_compaction_has_exact_boundary_and_last_snapshot() {
        let p = dir();
        let mut s = StatisticsStore::open(&p, None);
        for i in 0..4000 {
            if i == 0 {
                s.record_exposure(i, "hello");
            } else {
                let word = format!("word{}", key(i as usize));
                s.record_exposure(i, &word);
            }
        }
        s.persist().unwrap();
        assert_eq!(
            fs::read_to_string(p.join("english-vocabulary-v1.tsv"))
                .unwrap()
                .lines()
                .count(),
            4000
        );
        s.record_exposure(4000, "hello");
        s.persist().unwrap();
        let r = StatisticsStore::open(&p, None);
        assert_eq!(
            fs::read_to_string(p.join("english-vocabulary-v1.tsv"))
                .unwrap()
                .lines()
                .count(),
            4000
        );
        assert_eq!(r.vocabulary.get("hello").unwrap().seen, 2);
        fs::remove_dir_all(p).unwrap();
    }
    #[test]
    fn interrupted_temp_does_not_replace_destination() {
        let p = dir();
        let path = p.join("usage-v1.tsv");
        fs::write(&path, "1\t1\t0\t0\t1\n").unwrap();
        fs::write(p.join("usage-v1.tsv.tmp"), "9\t9\t9\t9\t9\n").unwrap();
        let s = StatisticsStore::open(&p, None);
        assert_eq!(
            s.summary(StatisticsDate {
                today: 1,
                rolling_week_start: 0,
                current_week_start: 0
            })
            .usage
            .total
            .commits,
            1
        );
        fs::remove_dir_all(p).unwrap();
    }

    #[test]
    fn failed_append_keeps_all_pending_data_and_retry_has_no_duplicate() {
        let p = dir();
        let bad = p.join("missing").join("bad");
        let mut s = StatisticsStore::open(&p, None);
        s.directory = Some(bad);
        s.record_usage(1, UsageDelta::from_text("hello", EnglishCommitKind::Direct));
        s.record_exposure(1, "world");
        assert!(s.persist().is_err());
        assert!(!s.pending_usage.is_empty());
        s.directory = Some(p.clone());
        s.persist().unwrap();
        let r = StatisticsStore::open(&p, None);
        assert_eq!(
            r.summary(StatisticsDate {
                today: 1,
                rolling_week_start: 0,
                current_week_start: 0
            })
            .usage
            .total
            .commits,
            1
        );
        assert_eq!(
            r.summary(StatisticsDate {
                today: 1,
                rolling_week_start: 0,
                current_week_start: 0
            })
            .vocabulary
            .seen,
            2
        );
        fs::remove_dir_all(p).unwrap();
    }
    #[test]
    fn malformed_vocabulary_rows_are_ignored_after_valid_snapshot() {
        let p = dir();
        fs::write(
            p.join("english-vocabulary-v1.tsv"),
            "hello\t1\t2\t3\t1\ntwo words\t99\t99\t99\t1\nhello\t4\t5\t6\t2\n!!!\t88\t88\t88\t1\n\t77\t77\t77\t1\n",
        )
        .unwrap();
        let s = StatisticsStore::open(&p, None);
        let v = s.vocabulary.get("hello").unwrap();
        assert_eq!(
            (v.seen, v.committed, v.used, v.first_seen_day),
            (4, 5, 6, 2)
        );
        assert_eq!(s.vocabulary.len(), 1);
        fs::remove_dir_all(p).unwrap();
    }
    #[test]
    fn levels_path_states_and_disabled_state() {
        let p = dir();
        let levels = p.join("levels.tsv");
        fs::write(&levels, "A1\thello\n").unwrap();
        let s = StatisticsStore::open(&p, Some(&levels));
        assert!(
            s.summary(StatisticsDate {
                today: 1,
                rolling_week_start: 0,
                current_week_start: 0
            })
            .vocabulary
            .levels_available
        );
        fs::write(&levels, "bad\n").unwrap();
        let s = StatisticsStore::open(&p, Some(&levels));
        assert!(
            !s.summary(StatisticsDate {
                today: 1,
                rolling_week_start: 0,
                current_week_start: 0
            })
            .vocabulary
            .levels_available
        );
        let mut s = StatisticsStore::open(&p, None);
        s.set_enabled(false);
        s.record_exposure(1, "hello");
        assert!(s.persist().is_ok());
        assert!(!p.join("english-vocabulary-v1.tsv").exists());
        fs::remove_dir_all(p).unwrap();
    }
    #[test]
    fn exposure_deferred() {
        let p = dir();
        let mut s = StatisticsStore::open(&p, None);
        s.record_exposure(1, "Hello");
        assert!(!p.join("english-vocabulary-v1.tsv").exists());
        s.persist().unwrap();
        assert!(p.join("english-vocabulary-v1.tsv").exists());
        fs::remove_dir_all(p).unwrap()
    }
}
