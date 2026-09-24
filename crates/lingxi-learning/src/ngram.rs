//! 个人 n-gram（spec §8.2）：二元与三元计数（u32，不带 tick）。一元不另存：c(v)、c(w)、N 由二元表
//! 推出并增量维护。超限整体减半、归零项删除。打分只用二元；三元 v1 只记录与落盘（spec §13）。
//! 句首前文 `<s>` 与普通前词同表同公式（2026-09-24 修订（分期 4，句首上下文））。
use foldhash::HashMap;

use crate::config::LearnerConfig;

#[derive(Debug, Default)]
pub struct Ngram {
    bigrams: HashMap<(u32, u32), u32>,
    trigrams: HashMap<(u32, u32, u32), u32>,
    /// c(v) = Σ_w c(v, w)。
    context_totals: HashMap<u32, u32>,
    /// c(w) = Σ_v c(v, w)。
    word_totals: HashMap<u32, u32>,
    /// N = Σ c(v, w)。
    total: u64,
}

fn bump(slot: &mut u32, count: u32) {
    *slot = slot.saturating_add(count);
}

impl Ngram {
    /// 转移条数（二元 + 三元），容量上限按它算。
    pub fn len(&self) -> usize {
        self.bigrams.len() + self.trigrams.len()
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    pub fn add_bigram(&mut self, v: u32, w: u32, count: u32) {
        if count == 0 {
            return;
        }
        bump(self.bigrams.entry((v, w)).or_insert(0), count);
        bump(self.context_totals.entry(v).or_insert(0), count);
        bump(self.word_totals.entry(w).or_insert(0), count);
        self.total = self.total.saturating_add(u64::from(count));
    }

    pub fn add_trigram(&mut self, u: u32, v: u32, w: u32, count: u32) {
        if count == 0 {
            return;
        }
        bump(self.trigrams.entry((u, v, w)).or_insert(0), count);
    }

    pub fn bigram(&self, v: u32, w: u32) -> u32 {
        self.bigrams.get(&(v, w)).copied().unwrap_or(0)
    }

    pub fn trigram(&self, u: u32, v: u32, w: u32) -> u32 {
        self.trigrams.get(&(u, v, w)).copied().unwrap_or(0)
    }

    pub fn bigrams(&self) -> impl Iterator<Item = ((u32, u32), u32)> + '_ {
        self.bigrams.iter().map(|(&key, &count)| (key, count))
    }

    pub fn trigrams(&self) -> impl Iterator<Item = ((u32, u32, u32), u32)> + '_ {
        self.trigrams.iter().map(|(&key, &count)| (key, count))
    }

    /// 超过 `cap` 条转移时整体减半、归零项删除，直到不超过；返回删除的条数。
    pub fn halve_over(&mut self, cap: usize) -> usize {
        let before = self.len();
        if before <= cap {
            return 0;
        }
        while self.len() > cap {
            self.bigrams.retain(|_, count| {
                *count /= 2;
                *count > 0
            });
            self.trigrams.retain(|_, count| {
                *count /= 2;
                *count > 0
            });
        }
        self.recount();
        before - self.len()
    }

    /// `(ln P2(w|v), μ)`；前词从未见过为 None。`w` 为 None 表示后词从未驻留（概率 0，ln 为 −∞）。
    pub fn personal_log_prob(
        &self,
        v: u32,
        w: Option<u32>,
        config: &LearnerConfig,
    ) -> Option<(f32, f32)> {
        let cv = *self.context_totals.get(&v)?;
        if cv == 0 || self.total == 0 {
            return None;
        }
        let cvw = w.map_or(0, |w| self.bigram(v, w));
        let cw = w
            .and_then(|w| self.word_totals.get(&w))
            .copied()
            .unwrap_or(0);
        let lambda = f64::from(config.personal_lambda);
        let p = lambda * f64::from(cvw) / f64::from(cv)
            + (1.0 - lambda) * f64::from(cw) / self.total as f64;
        let cv = cv as f32;
        let mu = (cv / (cv + config.personal_k)).min(config.personal_mu_cap);
        Some(((p as f32).ln(), mu))
    }

    /// 全部出现过的文本 id（驻留表压缩用）。
    pub fn ids(&self) -> impl Iterator<Item = u32> + '_ {
        self.bigrams
            .keys()
            .flat_map(|&(v, w)| [v, w])
            .chain(self.trigrams.keys().flat_map(|&(u, v, w)| [u, v, w]))
    }

    /// 驻留表压缩后的 id 重映射；映射不全的条目丢弃，然后重算合计。
    pub fn remap(&mut self, map: &HashMap<u32, u32>) {
        let get = |id: u32| map.get(&id).copied();
        let bigrams = std::mem::take(&mut self.bigrams);
        self.bigrams = bigrams
            .into_iter()
            .filter_map(|((v, w), count)| Some(((get(v)?, get(w)?), count)))
            .collect();
        let trigrams = std::mem::take(&mut self.trigrams);
        self.trigrams = trigrams
            .into_iter()
            .filter_map(|((u, v, w), count)| Some(((get(u)?, get(v)?, get(w)?), count)))
            .collect();
        self.recount();
    }

    fn recount(&mut self) {
        self.context_totals.clear();
        self.word_totals.clear();
        self.total = 0;
        for (&(v, w), &count) in &self.bigrams {
            bump(self.context_totals.entry(v).or_insert(0), count);
            bump(self.word_totals.entry(w).or_insert(0), count);
            self.total = self.total.saturating_add(u64::from(count));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn config() -> LearnerConfig {
        LearnerConfig::default()
    }

    #[test]
    fn bigram_probability_interpolates_with_the_personal_unigram() {
        let mut n = Ngram::default();
        n.add_bigram(0, 1, 3);
        n.add_bigram(0, 2, 1);
        n.add_bigram(3, 1, 4);
        // c(0) = 4，c(0,1) = 3，c(1) = 7，N = 8
        let (logp, mu) = n.personal_log_prob(0, Some(1), &config()).unwrap();
        let p = 0.8 * 3.0 / 4.0 + 0.2 * 7.0 / 8.0;
        assert!((logp - (p as f32).ln()).abs() < 1e-6);
        assert!((mu - 4.0 / 12.0).abs() < 1e-6);
    }

    #[test]
    fn unseen_context_is_none_and_unseen_word_has_zero_probability() {
        let mut n = Ngram::default();
        n.add_bigram(0, 1, 1);
        assert_eq!(n.personal_log_prob(5, Some(1), &config()), None);
        let (logp, _) = n.personal_log_prob(0, None, &config()).unwrap();
        assert_eq!(logp, f32::NEG_INFINITY);
        // 0 作后词从未出现：c(0,0) = 0、c(0) 作后词 = 0
        let (logp, _) = n.personal_log_prob(0, Some(0), &config()).unwrap();
        assert_eq!(logp, f32::NEG_INFINITY);
    }

    #[test]
    fn mu_is_capped() {
        let mut n = Ngram::default();
        n.add_bigram(0, 1, 100);
        let (_, mu) = n.personal_log_prob(0, Some(1), &config()).unwrap();
        assert_eq!(mu, 0.5);
    }

    #[test]
    fn trigrams_count_as_transitions_but_do_not_score() {
        let mut n = Ngram::default();
        n.add_bigram(0, 1, 1);
        n.add_trigram(2, 0, 1, 5);
        assert_eq!(n.len(), 2);
        assert_eq!(n.trigram(2, 0, 1), 5);
        let (logp, _) = n.personal_log_prob(0, Some(1), &config()).unwrap();
        assert!((logp - 0.0).abs() < 1e-6, "only the bigram counts: P2 = 1");
    }

    #[test]
    fn halving_drops_zeros_recounts_and_loops_until_under_the_cap() {
        let mut n = Ngram::default();
        n.add_bigram(0, 1, 1);
        n.add_bigram(0, 2, 3);
        n.add_trigram(0, 1, 2, 4);
        assert_eq!(n.halve_over(3), 0);
        // 一次减半：1→0 删除、3→1、4→2，剩 2 条
        assert_eq!(n.halve_over(2), 1);
        assert_eq!(
            (n.bigram(0, 1), n.bigram(0, 2), n.trigram(0, 1, 2)),
            (0, 1, 2)
        );
        let (logp, _) = n.personal_log_prob(0, Some(2), &config()).unwrap();
        assert!(
            (logp - 0.0).abs() < 1e-6,
            "totals were recounted: c(0) = 1, N = 1"
        );
        // cap 0：一直减半到清空
        assert_eq!(n.halve_over(0), 2);
        assert!(n.is_empty());
        assert_eq!(n.personal_log_prob(0, Some(2), &config()), None);
    }

    #[test]
    fn counts_saturate_instead_of_overflowing() {
        let mut n = Ngram::default();
        n.add_bigram(0, 1, u32::MAX);
        n.add_bigram(0, 1, 5);
        assert_eq!(n.bigram(0, 1), u32::MAX);
        n.add_bigram(0, 1, 0);
        assert_eq!(n.len(), 1);
    }

    #[test]
    fn remap_renames_every_id_and_recounts() {
        let mut n = Ngram::default();
        n.add_bigram(0, 1, 2);
        n.add_trigram(2, 0, 1, 1);
        let map: HashMap<u32, u32> = [(0, 10), (1, 11), (2, 12)].into_iter().collect();
        n.remap(&map);
        assert_eq!((n.bigram(10, 11), n.trigram(12, 10, 11)), (2, 1));
        assert!(n.personal_log_prob(10, Some(11), &config()).is_some());
        let mut ids: Vec<u32> = n.ids().collect();
        ids.sort_unstable();
        ids.dedup();
        assert_eq!(ids, [10, 11, 12]);
    }
}
