//! 个人 n-gram（spec §8.2）：二元与三元计数（u32，不带 tick）。一元不另存：c(v)、c(w)、N 由二元表
//! 推出并增量维护。超限按计数与键序小批淘汰，不缩放存活项。打分只用二元；三元 v1 只记录与落盘（spec §13）。
//! 句首前文 `<s>` 与普通前词同表同公式（2026-09-24 修订（分期 4，句首上下文））。
use foldhash::HashMap;

use crate::calendar::DatedMass;
use crate::config::LearnerConfig;
use crate::constants::NGRAM_EVICT_BATCH;

#[derive(Clone, Copy, Debug)]
struct Edge {
    count: u32,
    mass: DatedMass,
}

#[derive(Debug, Default)]
pub struct Ngram {
    bigrams: HashMap<(u32, u32), Edge>,
    trigrams: HashMap<(u32, u32, u32), Edge>,
    /// c(v) = Σ_w c(v, w), represented as dated evidence.
    context_totals: HashMap<u32, DatedMass>,
    /// c(w) = Σ_v c(v, w), represented as dated evidence.
    word_totals: HashMap<u32, DatedMass>,
    /// N = Σ c(v, w), represented as dated evidence.
    total: DatedMass,
    day: Option<u32>,
}

/// 被淘汰的转移键，供调用者释放对应的驻留引用。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NgramEviction {
    Bigram(u32, u32),
    Trigram(u32, u32, u32),
}

fn lowest_keys<K: Copy + Ord>(table: &HashMap<K, Edge>, count: usize, day: Option<u32>) -> Vec<K> {
    let mut ranked: Vec<_> = table
        .iter()
        .map(|(&key, edge)| (edge.mass.value(day), key))
        .collect();
    let compare = |a: &(f64, K), b: &(f64, K)| {
        a.0.total_cmp(&b.0).then(if day.is_some() {
            b.1.cmp(&a.1)
        } else {
            a.1.cmp(&b.1)
        })
    };
    if count < ranked.len() {
        ranked.select_nth_unstable_by(count - 1, compare);
        ranked.truncate(count);
    }
    ranked.sort_unstable_by(compare);
    ranked.into_iter().map(|(_, key)| key).collect()
}

fn subtract_total(totals: &mut HashMap<u32, DatedMass>, key: u32, amount: f64, day: Option<u32>) {
    let Some(mut total) = totals.remove(&key) else {
        return;
    };
    total.subtract(amount, day);
    if total.value(day) > 0.0 {
        totals.insert(key, total);
    }
}

impl Ngram {
    /// 转移条数（二元 + 三元），容量上限按它算。
    pub fn len(&self) -> usize {
        self.bigrams.len() + self.trigrams.len()
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// Legacy TSV n-gram rows never stored timestamps. At the first valid calendar
    /// day, preserve their undated mass and only anchor it to that day; configured
    /// legacy tick decay applies to count/expression rows that actually carry a
    /// legacy timestamp, never to n-gram evidence.
    pub fn set_day(&mut self, day: u32) {
        let next = self.day.map_or(day, |old| old.max(day));
        if self.day.is_none() {
            for edge in self.bigrams.values_mut() {
                let mass = edge.mass.value(None);
                edge.mass = DatedMass::new(mass, Some(next)).unwrap_or_default();
            }
            for edge in self.trigrams.values_mut() {
                let mass = edge.mass.value(None);
                edge.mass = DatedMass::new(mass, Some(next)).unwrap_or_default();
            }
            self.day = Some(next);
            self.recount();
            return;
        }
        self.day = Some(next);
    }

    fn edge_mass(&self, edge: Edge) -> f64 {
        edge.mass.value(self.day)
    }

    pub fn add_bigram(&mut self, v: u32, w: u32, count: u32) {
        if count == 0 {
            return;
        }
        let key = (v, w);
        let mut edge = self.bigrams.get(&key).copied().unwrap_or(Edge {
            count: 0,
            mass: DatedMass::default(),
        });
        let actual = count.min(u32::MAX.saturating_sub(edge.count));
        if actual == 0 {
            return;
        }
        if !edge.mass.add(f64::from(actual), self.day) {
            return;
        }
        let mut context = self.context_totals.get(&v).copied().unwrap_or_default();
        let mut word = self.word_totals.get(&w).copied().unwrap_or_default();
        let mut total = self.total;
        if !context.add(f64::from(actual), self.day)
            || !word.add(f64::from(actual), self.day)
            || !total.add(f64::from(actual), self.day)
        {
            return;
        }
        edge.count += actual;
        self.bigrams.insert(key, edge);
        self.context_totals.insert(v, context);
        self.word_totals.insert(w, word);
        self.total = total;
    }

    pub fn add_trigram(&mut self, u: u32, v: u32, w: u32, count: u32) {
        if count == 0 {
            return;
        }
        let key = (u, v, w);
        let mut edge = self.trigrams.get(&key).copied().unwrap_or(Edge {
            count: 0,
            mass: DatedMass::default(),
        });
        let actual = count.min(u32::MAX.saturating_sub(edge.count));
        if actual == 0 || !edge.mass.add(f64::from(actual), self.day) {
            return;
        }
        edge.count += actual;
        self.trigrams.insert(key, edge);
    }

    pub fn bigram(&self, v: u32, w: u32) -> u32 {
        self.bigrams.get(&(v, w)).map_or(0, |edge| edge.count)
    }

    pub fn trigram(&self, u: u32, v: u32, w: u32) -> u32 {
        self.trigrams.get(&(u, v, w)).map_or(0, |edge| edge.count)
    }

    pub fn bigrams(&self) -> impl Iterator<Item = ((u32, u32), u32)> + '_ {
        self.bigrams.iter().map(|(&key, edge)| (key, edge.count))
    }

    pub fn trigrams(&self) -> impl Iterator<Item = ((u32, u32, u32), u32)> + '_ {
        self.trigrams.iter().map(|(&key, edge)| (key, edge.count))
    }

    /// 先满足三元上限，再满足总上限；每次越限删除至少一小批，超额更大时删足硬上限。
    /// 总容量淘汰先删三元，不足才删二元；普通旧键更新只检查条数，不扫描表。
    pub fn evict_over(&mut self, total_cap: usize, trigram_cap: usize) -> Vec<NgramEviction> {
        let mut evicted = Vec::new();
        let trigram_cap = trigram_cap.min(total_cap);
        if self.trigrams.len() > trigram_cap {
            let count = if self.day.is_some() {
                self.trigrams.len() - trigram_cap
            } else {
                (self.trigrams.len() - trigram_cap).max(NGRAM_EVICT_BATCH)
            };
            self.evict_trigrams(count, &mut evicted);
        }
        if self.len() > total_cap {
            let count = if self.day.is_some() {
                self.len() - total_cap
            } else {
                (self.len() - total_cap).max(NGRAM_EVICT_BATCH)
            }
            .min(self.len());
            let trigram_count = count.min(self.trigrams.len());
            self.evict_trigrams(trigram_count, &mut evicted);
            let bigram_count = count - trigram_count;
            if bigram_count > 0 {
                for (v, w) in lowest_keys(&self.bigrams, bigram_count, self.day) {
                    if let Some(edge) = self.bigrams.remove(&(v, w)) {
                        let amount = self.edge_mass(edge);
                        subtract_total(&mut self.context_totals, v, amount, self.day);
                        subtract_total(&mut self.word_totals, w, amount, self.day);
                        self.total.subtract(amount, self.day);
                        evicted.push(NgramEviction::Bigram(v, w));
                    }
                }
            }
        }
        // 被删除键留下的墓碑可能让两个表在条目数未增加时扩容；容量检查为 O(1)，
        // 只有超过当前条目两倍才重哈希。
        if self.bigrams.len() >= 1_024
            && self.bigrams.capacity() > self.bigrams.len().saturating_mul(2)
        {
            self.bigrams.shrink_to_fit();
        }
        if self.word_totals.len() >= 1_024
            && self.word_totals.capacity() > self.word_totals.len().saturating_mul(2)
        {
            self.word_totals.shrink_to_fit();
        }
        evicted
    }

    fn evict_trigrams(&mut self, count: usize, evicted: &mut Vec<NgramEviction>) {
        if count == 0 {
            return;
        }
        for (u, v, w) in lowest_keys(&self.trigrams, count, self.day) {
            self.trigrams.remove(&(u, v, w));
            evicted.push(NgramEviction::Trigram(u, v, w));
        }
        if self.trigrams.is_empty() {
            self.trigrams = HashMap::default();
        }
    }

    /// `(ln P2(w|v), μ)`；前词从未见过为 None。`w` 为 None 表示后词从未驻留（概率 0，ln 为 −∞）。
    pub fn personal_log_prob(
        &self,
        v: u32,
        w: Option<u32>,
        config: &LearnerConfig,
    ) -> Option<(f32, f32)> {
        let cv = self.context_totals.get(&v)?.value(self.day);
        let total = self.total.value(self.day);
        if cv <= 0.0 || total <= 0.0 || !cv.is_finite() || !total.is_finite() {
            return None;
        }
        let cvw = w
            .and_then(|w| self.bigrams.get(&(v, w)))
            .map_or(0.0, |edge| self.edge_mass(*edge));
        let cw = w
            .and_then(|w| self.word_totals.get(&w))
            .map_or(0.0, |mass| mass.value(self.day));
        let lambda = f64::from(config.personal_lambda);
        let p = lambda * cvw / cv + (1.0 - lambda) * cw / total;
        let mu = (cv / (cv + f64::from(config.personal_k))).min(f64::from(config.personal_mu_cap));
        Some(((p as f32).ln(), mu as f32))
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

    pub(crate) fn dated_rows(&self) -> impl Iterator<Item = (Vec<u32>, u32, u32, f64)> + '_ {
        self.bigrams
            .iter()
            .map(|(&(v, w), edge)| (vec![v], w, edge.count, edge.mass.value(self.day)))
            .chain(
                self.trigrams.iter().map(|(&(u, v, w), edge)| {
                    (vec![u, v], w, edge.count, edge.mass.value(self.day))
                }),
            )
    }

    pub(crate) fn restore_mass(&mut self, context: &[u32], word: u32, mass: DatedMass) {
        let edge = match context {
            [v] => self.bigrams.get_mut(&(*v, word)),
            [u, v] => self.trigrams.get_mut(&(*u, *v, word)),
            _ => None,
        };
        if let Some(edge) = edge {
            edge.mass = mass;
        }
    }

    pub(crate) fn recount(&mut self) {
        let day = self.day;
        let mut context = HashMap::<u32, f64>::default();
        let mut word = HashMap::<u32, f64>::default();
        let mut total = 0.0;
        for (&(v, w), edge) in &self.bigrams {
            let mass = edge.mass.value(day);
            *context.entry(v).or_default() += mass;
            *word.entry(w).or_default() += mass;
            total += mass;
        }
        self.context_totals = context
            .into_iter()
            .filter_map(|(id, mass)| Some((id, DatedMass::new(mass, day)?)))
            .collect();
        self.word_totals = word
            .into_iter()
            .filter_map(|(id, mass)| Some((id, DatedMass::new(mass, day)?)))
            .collect();
        self.total = DatedMass::new(total, day).unwrap_or_default();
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
    fn overflow_removes_only_lowest_256_trigrams() {
        let mut n = Ngram::default();
        for key in (0..40_001).rev() {
            n.add_trigram(0, 1, key, 1);
        }
        let evicted = n.evict_over(100_000, 40_000);
        assert_eq!(
            evicted,
            (0..256)
                .map(|key| NgramEviction::Trigram(0, 1, key))
                .collect::<Vec<_>>()
        );
        assert_eq!(n.trigrams().count(), 39_745);
        for key in 0..40_001 {
            assert_eq!(n.trigram(0, 1, key), u32::from(key >= 256));
        }
    }

    #[test]
    fn saturated_bigram_updates_keep_exact_totals() {
        let mut n = Ngram::default();
        n.add_bigram(0, 1, u32::MAX);
        n.add_bigram(0, 1, 5);
        assert_eq!(n.total.value(None) as u64, u64::from(u32::MAX));
        n.add_bigram(0, 2, u32::MAX);
        n.add_bigram(3, 1, u32::MAX);
        assert_eq!(
            n.context_totals[&0].value(None) as u64,
            2 * u64::from(u32::MAX)
        );
        assert_eq!(
            n.word_totals[&1].value(None) as u64,
            2 * u64::from(u32::MAX)
        );
        assert_eq!(n.total.value(None) as u64, 3 * u64::from(u32::MAX));
    }

    #[test]
    fn total_overflow_prefers_trigrams_then_bigrams() {
        let mut n = Ngram::default();
        for key in (0..300).rev() {
            n.add_bigram(0, key, if key == 0 { 10 } else { 1 });
        }
        n.add_bigram(500, 1, 20);
        // 三元计数再高也先删，再删二元低计数的前 254 项。
        n.add_trigram(0, 1, 2, 100);
        n.add_trigram(0, 1, 3, 200);
        let evicted = n.evict_over(302, 302);
        assert_eq!(evicted.len(), 256);
        assert_eq!(
            &evicted[..2],
            &[
                NgramEviction::Trigram(0, 1, 2),
                NgramEviction::Trigram(0, 1, 3)
            ]
        );
        assert_eq!(
            &evicted[2..],
            (1..255)
                .map(|key| NgramEviction::Bigram(0, key))
                .collect::<Vec<_>>()
        );
        assert_eq!(n.trigrams().count(), 0);
        assert_eq!(n.bigrams().count(), 47);
        assert_eq!(n.bigram(0, 0), 10);
        for key in 1..300 {
            assert_eq!(n.bigram(0, key), u32::from(key >= 255));
        }
        assert_eq!(n.context_totals[&0].value(None) as u64, 55);
        assert_eq!(n.context_totals[&500].value(None) as u64, 20);
        assert_eq!(n.word_totals[&1].value(None) as u64, 20);
        assert!(!n.word_totals.contains_key(&2));
        assert_eq!(n.total.value(None) as u64, 75);
        let (logp, _) = n.personal_log_prob(0, Some(0), &config()).unwrap();
        assert!((logp.exp() - (0.8 * 10.0 / 55.0 + 0.2 * 10.0 / 75.0)).abs() < 1e-6);
    }

    #[test]
    fn trigram_eviction_orders_by_count_before_key_and_leaves_scoring_unchanged() {
        let mut n = Ngram::default();
        n.add_bigram(0, 1, 4);
        n.add_bigram(0, 2, 2);
        let before = n.personal_log_prob(0, Some(1), &config());
        for key in 0..300 {
            n.add_trigram(0, 1, key, if key < 10 { 2 } else { 1 });
        }
        let evicted = n.evict_over(1_000, 299);
        assert_eq!(
            evicted,
            (10..266)
                .map(|key| NgramEviction::Trigram(0, 1, key))
                .collect::<Vec<_>>()
        );
        assert_eq!(n.personal_log_prob(0, Some(1), &config()), before);
        assert_eq!(n.trigram(0, 1, 0), 2);
        assert!(n.evict_over(1_000, 299).is_empty());
        // 已有键更新和恰好处于上限都不淘汰。
        n.add_trigram(0, 1, 0, 5);
        assert!(n.evict_over(46, 44).is_empty());
        assert_eq!(n.trigram(0, 1, 0), 7);
    }

    #[test]
    fn zero_caps_remove_all_and_saturated_totals_remain_exact_after_eviction() {
        let mut n = Ngram::default();
        for key in 0..300 {
            n.add_bigram(0, key, u32::MAX);
        }
        n.add_bigram(0, 299, 5);
        n.add_trigram(0, 1, 2, u32::MAX);
        assert_eq!(n.evict_over(300, 300).len(), 256);
        assert_eq!(
            n.context_totals[&0].value(None) as u64,
            45 * u64::from(u32::MAX)
        );
        assert_eq!(
            n.total.value(None) as u64,
            n.bigrams().map(|(_, count)| u64::from(count)).sum()
        );
        let evicted = n.evict_over(0, 0);
        assert_eq!(evicted.len(), 45);
        assert!(n.is_empty());
        assert!(n.context_totals.is_empty());
        assert!(n.word_totals.is_empty());
        assert_eq!(n.total.value(None), 0.0);
        assert!(n.evict_over(0, usize::MAX).is_empty());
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
