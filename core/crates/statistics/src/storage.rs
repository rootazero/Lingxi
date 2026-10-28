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
                        s.vocabulary.insert(
                            p[0].to_ascii_lowercase(),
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
        s
    }
    pub fn persistence_available(&self) -> bool {
        self.directory.as_ref().is_some_and(|p| p.is_dir())
    }
    pub fn persist(&mut self) -> io::Result<()> {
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
        self.pending_usage.clear();
        self.dirty_words.clear();
        Ok(())
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    use crate::{StatisticsDate, StatisticsStore};
    use std::fs;
    use std::time::{SystemTime, UNIX_EPOCH};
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
