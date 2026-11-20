//! 指标：整句首选率、按位置的字准确率、按参考长度分桶、每键延迟百分位、错例。
pub const BUCKETS: [(&str, usize, usize); 4] = [
    ("≤5", 0, 5),
    ("6–10", 6, 10),
    ("11–15", 11, 15),
    ("16+", 16, usize::MAX),
];
pub const MAX_ERRORS: usize = 20;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Bucket {
    pub sentences: usize,
    pub exact: usize,
    pub ref_chars: usize,
    pub matched: usize,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Stats {
    pub evaluated: usize,
    pub skipped: usize,
    pub exact: usize,
    pub ref_chars: usize,
    pub matched: usize,
    pub keys: usize,
    pub buckets: [Bucket; 4],
    pub latencies_us: Vec<u32>,
    pub auxiliary_latencies_us: Vec<u32>,
    /// 每句末 `Space`（上屏键）的延迟（spec §11.2）。
    pub commit_latencies_us: Vec<u32>,
    /// (行号, 参考, 假设)，最多 MAX_ERRORS 条。
    pub errors: Vec<(usize, String, String)>,
}

impl Stats {
    pub fn record(&mut self, line: usize, reference: &str, hypothesis: &str) {
        let (matched, total) = char_matches(reference, hypothesis);
        let exact = reference == hypothesis;
        self.evaluated += 1;
        self.ref_chars += total;
        self.matched += matched;
        if exact {
            self.exact += 1;
        } else if self.errors.len() < MAX_ERRORS {
            self.errors
                .push((line, reference.to_string(), hypothesis.to_string()));
        }
        let bucket = &mut self.buckets[bucket_index(total)];
        bucket.sentences += 1;
        bucket.ref_chars += total;
        bucket.matched += matched;
        if exact {
            bucket.exact += 1;
        }
    }

    pub fn p50_us(&self) -> u32 {
        percentile(&self.latencies_us, 50.0)
    }

    pub fn p99_us(&self) -> u32 {
        percentile(&self.latencies_us, 99.0)
    }

    pub fn commit_p50_us(&self) -> u32 {
        percentile(&self.commit_latencies_us, 50.0)
    }

    pub fn commit_p99_us(&self) -> u32 {
        percentile(&self.commit_latencies_us, 99.0)
    }
}

/// 按位置比较：匹配数 / 参考字数。假设多出的字不计，缺少的算错。
pub fn char_matches(reference: &str, hypothesis: &str) -> (usize, usize) {
    let total = reference.chars().count();
    let matched = reference
        .chars()
        .zip(hypothesis.chars())
        .filter(|(a, b)| a == b)
        .count();
    (matched, total)
}

/// 排序后取下标 round(p/100·(n−1))（0 起）的样本；空样本为 0。
pub fn percentile(samples: &[u32], p: f64) -> u32 {
    if samples.is_empty() {
        return 0;
    }
    let mut sorted = samples.to_vec();
    sorted.sort_unstable();
    let rank = ((p / 100.0) * (sorted.len() - 1) as f64).round() as usize;
    sorted[rank.min(sorted.len() - 1)]
}

fn bucket_index(len: usize) -> usize {
    BUCKETS
        .iter()
        .position(|&(_, lo, hi)| len >= lo && len <= hi)
        .unwrap_or(BUCKETS.len() - 1)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn positional_char_matches() {
        assert_eq!(char_matches("你好的", "你好得"), (2, 3));
        assert_eq!(char_matches("你好", "你好啊"), (2, 2));
        assert_eq!(char_matches("你好啊", "你好"), (2, 3));
        assert_eq!(char_matches("你好", ""), (0, 2));
    }

    #[test]
    fn record_accumulates_and_buckets() {
        let mut s = Stats::default();
        s.record(1, "你好", "你好");
        s.record(2, "你好的", "你好得");
        s.record(3, "一二三四五六七八九十一", "一二三四五六七八九十一");
        assert_eq!(
            (s.evaluated, s.exact, s.ref_chars, s.matched),
            (3, 2, 16, 15)
        );
        assert_eq!(s.buckets[0].sentences, 2);
        assert_eq!(s.buckets[2].sentences, 1);
        assert_eq!(
            s.errors,
            vec![(2, "你好的".to_string(), "你好得".to_string())]
        );
    }

    #[test]
    fn percentiles() {
        assert_eq!(percentile(&[], 99.0), 0);
        assert_eq!(percentile(&[5, 1, 3], 50.0), 3);
        assert_eq!(percentile(&[5, 1, 3], 99.0), 5);
        assert_eq!(percentile(&[7], 0.0), 7);
    }

    #[test]
    #[allow(clippy::field_reassign_with_default)]
    fn commit_percentiles_use_their_own_samples() {
        let mut s = Stats::default();
        s.latencies_us = vec![1, 1, 1];
        s.commit_latencies_us = vec![10, 30, 20];
        assert_eq!((s.p50_us(), s.p99_us()), (1, 1));
        assert_eq!((s.commit_p50_us(), s.commit_p99_us()), (20, 30));
    }
}
