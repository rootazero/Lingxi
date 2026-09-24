//! 测试固定件：给 lingxi-cli 的测试写一个小学习目录。只在 `cfg(test)` 或 feature `testkit` 下编译，
//! 不是学习层 API。词条手写，与样例词库 `assets/sample/sample.tsv` 的词对得上。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::path::Path;

use crate::tsv::{COUNTS_FILE, NGRAM_FILE, WORDS_FILE};

/// 一个用户词「好哒 hao da」，建词 tick 3（words 第三列）；它的热度 2 在 `SAMPLE_COUNTS`（counts 第二列），
/// 高于隐藏阈，可见。
pub const SAMPLE_WORDS: &str = "# lingxi-learning v1 tick=10\nhao da\t好哒\t3\n";
pub const SAMPLE_COUNTS: &str =
    "# lingxi-learning v1 tick=10\n好哒\t2\t10\n你好\t4\t10\n得\t4\t10\n";
/// 「你好」之后总是「得」：挂上后 `nihaode` 的首选从「你好的」翻成「你好得」。
pub const SAMPLE_NGRAM: &str = "# lingxi-learning v1 tick=10\n你好\t得\t10\n";

/// 在 `dir`（不存在则建）写三个样例 TSV。
pub fn write_sample_tables(dir: &Path) {
    std::fs::create_dir_all(dir).expect("create learning dir");
    std::fs::write(dir.join(WORDS_FILE), SAMPLE_WORDS).expect("write words.tsv");
    std::fs::write(dir.join(COUNTS_FILE), SAMPLE_COUNTS).expect("write counts.tsv");
    std::fs::write(dir.join(NGRAM_FILE), SAMPLE_NGRAM).expect("write ngram.tsv");
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{FileLearner, LearnerConfig, LoadReport, TableSizes};
    use lingxi_engine::Learner;

    #[test]
    fn sample_tables_load_cleanly() {
        let root = tempfile::tempdir().unwrap();
        write_sample_tables(root.path());
        let learner = FileLearner::open(root.path(), LearnerConfig::default());
        assert_eq!(learner.load_report(), &LoadReport::default());
        assert_eq!(
            learner.table_sizes(),
            TableSizes {
                user_words: 1,
                counts: 3,
                ngrams: 1
            }
        );
        // c(你好) = 10、c(你好, 得) = 10、c(得) = 10、N = 10：P2 = 1，μ 截到 0.5
        assert_eq!(learner.personal_log_prob(&["你好"], "得"), Some((0.0, 0.5)));
        assert!(learner.user_words().is_some());
    }
}
