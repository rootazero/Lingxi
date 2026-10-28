use crate::{LevelTable, StatisticsStore, Usage, VocabularyEntry};
use std::fs::{self, File, OpenOptions};
use std::io::{self, BufRead, BufReader, Write};
use std::path::Path;
impl StatisticsStore {
    pub fn open(d: &Path, l: Option<&Path>) -> Self {
        let mut s = Self::in_memory(
            l.and_then(|p| fs::read_to_string(p).ok())
                .and_then(|x| LevelTable::parse(&x).ok()),
        );
        if fs::create_dir_all(d).is_err() {
            return s;
        }
        s.directory = Some(d.to_path_buf());
        if let Ok(f) = File::open(d.join("usage-v1.tsv")) {
            for x in BufReader::new(f).lines().flatten() {
                let p: Vec<_> = x.split('\t').collect();
                if p.len() == 5 {
                    if let (Ok(day), Ok(a), Ok(b), Ok(c), Ok(e)) = (
                        p[0].parse(),
                        p[1].parse(),
                        p[2].parse(),
                        p[3].parse(),
                        p[4].parse(),
                    ) {
                        s.usage.entry(day).or_default().add_assign(Usage {
                            hanzi: a,
                            chinese_words: b,
                            english_words: c,
                            commits: e,
                        })
                    }
                }
            }
        }
        if let Ok(f) = File::open(d.join("english-vocabulary-v1.tsv")) {
            for x in BufReader::new(f).lines().flatten() {
                let p: Vec<_> = x.split('\t').collect();
                if p.len() == 5 {
                    if let (Ok(a), Ok(b), Ok(c), Ok(day)) =
                        (p[1].parse(), p[2].parse(), p[3].parse(), p[4].parse())
                    {
                        if let Some(word) = crate::valid_word(p[0]) {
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
                    }
                }
            }
        }
        s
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
        let mut f = OpenOptions::new()
            .create(true)
            .append(true)
            .open(d.join("usage-v1.tsv"))?;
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
        let mut f = OpenOptions::new()
            .create(true)
            .append(true)
            .open(d.join("english-vocabulary-v1.tsv"))?;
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
fn compact_usage(path: &Path) -> io::Result<()> {
    if !path.exists() || BufReader::new(File::open(path)?).lines().count() <= 2000 {
        return Ok(());
    }
    let mut rows: std::collections::BTreeMap<crate::DayKey, Usage> =
        std::collections::BTreeMap::new();
    for line in BufReader::new(File::open(path)?).lines().flatten() {
        let p: Vec<_> = line.split('\t').collect();
        if p.len() == 5 {
            if let (Ok(d), Ok(a), Ok(b), Ok(c), Ok(e)) = (
                p[0].parse(),
                p[1].parse(),
                p[2].parse(),
                p[3].parse(),
                p[4].parse(),
            ) {
                rows.entry(d).or_default().add_assign(Usage {
                    hanzi: a,
                    chinese_words: b,
                    english_words: c,
                    commits: e,
                });
            }
        }
    }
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
    if !path.exists() || BufReader::new(File::open(path)?).lines().count() <= 4000 {
        return Ok(());
    }
    let mut rows = std::collections::BTreeMap::new();
    for line in BufReader::new(File::open(path)?).lines().flatten() {
        let p: Vec<_> = line.split('\t').collect();
        if p.len() == 5 {
            if let (Ok(a), Ok(b), Ok(c), Ok(d)) =
                (p[1].parse(), p[2].parse(), p[3].parse(), p[4].parse())
            {
                if let Some(word) = crate::valid_word(p[0]) {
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
            }
        }
    }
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
    use std::time::{SystemTime, UNIX_EPOCH};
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
            "stats-{}",
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        fs::create_dir_all(&p).unwrap();
        p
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
