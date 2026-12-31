//! 学习层的全部内存状态（spec §8.2）：驻留表、逻辑 tick、计数表、用户词表、个人 n-gram。`apply` 是
//! `on_commit` 的全部逻辑；`to_rows` / `from_rows` 在内存表与 TSV 行之间转换；每次上屏结束回收
//! 不再被源表或增量索引引用的文本。
use engine::{Commit, CommittedSegment, SENTENCE_START, SegmentSource, SyllableSpec, UserLexicon};
use foldhash::HashSet;

use crate::config::LearnerConfig;
use crate::constants::{COMPACT_MIN_SLACK, COMPACT_SLACK_DIVISOR};
use crate::counts::{Counts, Heat};
use crate::expressions::Expressions;
use crate::intern::Interner;
use crate::ngram::{Ngram, NgramEviction};
use crate::tsv::read::LoadRow;
use crate::tsv::validation::{context_word_ok, word_ok};
use crate::tsv::{CountRow, NgramRow, Rows, WordRow};
use crate::words::{SyllableKey, UserWords, WordKey, valid_word};

#[cfg(test)]
mod tests;

/// 各表条目数（`eval --learn` 报告用）。`ngrams` = 二元 + 三元；`user_words` 含被隐藏的词。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct TableSizes {
    pub user_words: usize,
    pub counts: usize,
    pub ngrams: usize,
}

#[derive(Default)]
pub struct Tables {
    expressions: Expressions,
    preferences: crate::preferences::SelectionPreferences,
    interner: Interner,
    tick: u32,
    day: Option<u32>,
    counts: Counts,
    words: UserWords,
    ngram: Ngram,
    pub(crate) wubi86: crate::wubi::Wubi86Counts,
}

fn saturate(n: usize) -> u32 {
    u32::try_from(n).unwrap_or(u32::MAX)
}

impl Tables {
    pub fn personal_expressions(&self, syllables: &[u16]) -> Vec<engine::PersonalExpression> {
        let mut rows = self.expressions.query(syllables);
        if let Some(preferred) = self.preferences.query(&[syllables.to_vec()]).first()
            && let Some(row) = self.expressions.find(syllables, &preferred.target.text)
        {
            rows.retain(|r| r.text != row.text);
            rows.insert(0, row);
            rows.truncate(crate::constants::PERSONAL_EXPRESSION_RESULTS);
        }
        rows
    }

    pub fn has_statistics(&self) -> bool {
        !self.counts.is_empty()
            || !self.ngram.is_empty()
            || self.expressions.has_statistics()
            || !self.preferences.is_empty()
            || !self.wubi86.is_empty()
    }

    pub fn selection_preferences(&self, readings: &[Vec<u16>]) -> Vec<engine::SelectionPreference> {
        self.preferences.query(readings)
    }

    pub fn on_active_selections(&mut self, selections: &[engine::ActiveSelection]) {
        for selection in selections {
            self.preferences.observe(selection, self.tick);
        }
    }

    pub fn clear_personal_expressions(&mut self) -> bool {
        if self.expressions.is_empty() {
            return false;
        }
        self.expressions.clear();
        true
    }

    pub fn tick(&self) -> u32 {
        self.tick
    }

    pub fn set_day(&mut self, day: u32, legacy_half_life: f32) -> bool {
        let previous = self.day;
        self.day = Some(self.day.map_or(day, |old| old.max(day)));
        self.preferences.set_day(day);
        self.counts.set_day(day, self.tick, legacy_half_life);
        self.ngram.set_day(day);
        self.expressions.set_day(day, self.tick);
        previous != self.day
    }

    /// 清除全部学习统计：计数表与个人 n-gram。用户词源表（文本、读音、建词 tick）、墓碑与逻辑 tick
    /// 都保留 —— tick 不回退，否则留下的建词 tick 的年龄会失真（热度折算按 tick 差值算）。
    ///
    /// 只动内存，落盘由 `FileLearner` 负责；返回是否真的清掉了统计（幂等：无统计时 false，
    /// 此时 epoch 也不动）。清空后 `weight` 均为 0、`personal_log_prob` 均为 None；用户词源表照旧，
    /// 但它们不再满足隐藏阈，下一次可见性维护会把它们从用户词典里隐藏（源条目本身不删）。
    /// epoch 推进一次：热度视图已失效，引擎缓存的用户词解析要重读。
    pub fn clear_statistics(&mut self) -> bool {
        if !self.has_statistics() {
            return false;
        }
        // 一处表引用对应一次 `retain`：计数每个文本一次；n-gram 每个键的每个位置一次。
        for (id, _) in self.counts.iter() {
            self.interner.release(id);
        }
        for ((v, w), _) in self.ngram.bigrams() {
            self.interner.release(v);
            self.interner.release(w);
        }
        for ((u, v, w), _) in self.ngram.trigrams() {
            for id in [u, v, w] {
                self.interner.release(id);
            }
        }
        self.expressions.clear_statistics();
        self.preferences.clear();
        self.wubi86 = Default::default();
        self.counts = Counts::default();
        self.ngram = Ngram::default();
        self.words.invalidate_for_statistics_clear();
        self.interner.reclaim();
        true
    }

    pub fn sizes(&self) -> TableSizes {
        TableSizes {
            user_words: self.words.len(),
            counts: self.counts.len(),
            ngrams: self.ngram.len(),
        }
    }

    /// 内部测量：活跃文本、已分配槽、空闲槽。
    pub fn intern_stats(&self) -> (usize, usize, usize) {
        self.interner.stats()
    }

    pub fn user_words(&self) -> Option<&dyn engine::UserLexicon> {
        (self.words.has_visible() || !self.expressions.is_empty())
            .then_some(self as &dyn UserLexicon)
    }

    pub fn epoch(&self) -> u32 {
        self.words.epoch().wrapping_add(self.expressions.epoch())
    }

    /// `min(ln(1 + heat_now), WEIGHT_CAP)`；没见过的文本为 0（spec §8.2）。
    pub fn weight(&self, text: &str, config: &LearnerConfig) -> f32 {
        let Some(id) = self.interner.get(text) else {
            return 0.0;
        };
        let heat = self.counts.heat_now(id, self.tick, config.heat_half_life);
        (1.0 + heat).ln().min(config.weight_cap)
    }

    /// 只用二元：取前文最后一个词（spec §8.2）。前词没见过或没有前词为 None。
    pub fn personal_log_prob(
        &self,
        context: &[&str],
        word: &str,
        config: &LearnerConfig,
    ) -> Option<(f32, f32)> {
        let v = self.interner.get(context.last()?)?;
        self.ngram
            .personal_log_prob(v, self.interner.get(word), config)
    }

    /// 一次正向上屏（spec §8.1–§8.3）：tick 加一、计数、n-gram、建词、容量上限、应用待可见性变更。
    pub fn apply(&mut self, commit: &Commit, config: &LearnerConfig) {
        self.apply_with_admission(commit, config, true);
    }

    pub(crate) fn apply_with_admission(
        &mut self,
        commit: &Commit,
        config: &LearnerConfig,
        admit_expression: bool,
    ) {
        self.tick = self.tick.saturating_add(1);
        if let Some(day) = self.day {
            self.counts.set_day(day, self.tick, config.heat_half_life);
            self.ngram.set_day(day);
            self.expressions.set_day(day, self.tick);
        }
        let mut chain: Vec<u32> = Vec::new();
        // `None` = 句首：链以 `<s>` 起头（spec §8.2，2026-09-24 修订（分期 4，句首上下文））。`<s>` 只驻留、
        // 只作前文，不计数；不合规的前文仍是空链，不当句首。
        let context = match commit.context.as_deref() {
            None => Some(SENTENCE_START),
            Some(text) => Some(text).filter(|t| context_word_ok(t, 0)),
        };
        if let Some(text) = context {
            chain.extend(self.interner.intern(text));
        }
        for segment in &commit.segments {
            self.learn_segment(segment, &mut chain, config);
        }
        for segment in &commit.segments {
            self.preferences
                .refresh_passive(&segment.syllables, &segment.text, self.tick);
        }
        if let Some(expression) = &commit.confirmed {
            self.preferences
                .refresh_passive(&expression.syllables, &expression.text, self.tick);
            if admit_expression {
                self.expressions.confirm(
                    &expression.text,
                    &expression.syllables,
                    self.tick,
                    self.day,
                );
            }
        }
        if commit.confirmed.is_none() {
            self.learn_joined(commit, config);
        }
        self.enforce_caps(config);
        self.interner.reclaim();
    }

    /// `Raw`、`English` 段与不可存文本打断中文 n-gram 链；含空格的文本计数但不进链。
    fn learn_segment(
        &mut self,
        segment: &CommittedSegment,
        chain: &mut Vec<u32>,
        config: &LearnerConfig,
    ) {
        let text = segment.text.as_str();
        if matches!(segment.source, SegmentSource::Raw | SegmentSource::English) || !word_ok(text) {
            chain.clear();
            return;
        }
        let Some(id) = self.interner.intern(text) else {
            chain.clear();
            return;
        };
        let share = if segment.selected {
            config.explicit_selection_weight
        } else {
            1.0
        };
        if self.counts.get(id).is_none() {
            self.interner.retain(id);
        }
        if self.day.is_some() {
            self.counts.add_dated(id, share);
        } else {
            self.counts.add(id, share, self.tick, config.heat_half_life);
        }
        if text.contains(' ') {
            chain.clear();
            return;
        }
        if let [.., v] = chain.as_slice() {
            if self.ngram.bigram(*v, id) == 0 {
                self.interner.retain(*v);
                self.interner.retain(id);
            }
            self.ngram.add_bigram(*v, id, 1);
        }
        if let [.., u, v] = chain.as_slice() {
            if self.ngram.trigram(*u, *v, id) == 0 {
                for key in [*u, *v, id] {
                    self.interner.retain(key);
                }
            }
            self.ngram.add_trigram(*u, *v, id, 1);
        }
        chain.push(id);
    }

    /// 拼接词记显式选择份数；`exists == false` 时插入或重新检查隐藏词的可见性。
    fn learn_joined(&mut self, commit: &Commit, config: &LearnerConfig) {
        let Some(joined) = &commit.joined else {
            return;
        };
        if !word_ok(&joined.text) {
            return;
        }
        let Some(id) = self.interner.intern(&joined.text) else {
            return;
        };
        if self.counts.get(id).is_none() {
            self.interner.retain(id);
        }
        if self.day.is_some() {
            self.counts.add_dated(id, config.explicit_selection_weight);
        } else {
            self.counts.add(
                id,
                config.explicit_selection_weight,
                self.tick,
                config.heat_half_life,
            );
        }
        if joined.exists || !valid_word(&joined.syllables, &joined.text) {
            return;
        }
        let Some(syllables) = SyllableKey::try_from_slice(&joined.syllables) else {
            return;
        };
        let key = WordKey {
            text: id,
            syllables,
        };
        if self.words.insert(key, self.tick) {
            self.interner.retain(id);
        }
    }

    /// 容量上限与待可见性变更；不构建快照。返回丢弃的条目数。
    fn enforce_caps(&mut self, config: &LearnerConfig) -> u32 {
        let (tick, half_life) = (self.tick, config.heat_half_life);
        let mut evicted_count_ids = self.counts.evict_over(config.max_counts, tick, half_life);
        let evicted_counts = evicted_count_ids.len();
        self.words.mark_evicted_counts(&mut evicted_count_ids);
        for id in evicted_count_ids {
            self.interner.release(id);
        }
        let counts = &self.counts;
        let interner = &mut self.interner;
        let evicted_words = self.words.evict_over_with(
            config.max_user_words,
            |id| counts.heat_now(id, tick, half_life),
            |id| {
                interner.release(id);
            },
        );
        let evictions = self
            .ngram
            .evict_over(config.max_transitions, config.max_trigrams);
        let evicted_ngrams = evictions.len();
        for eviction in evictions {
            match eviction {
                NgramEviction::Bigram(v, w) => {
                    self.interner.release(v);
                    self.interner.release(w);
                }
                NgramEviction::Trigram(u, v, w) => {
                    for id in [u, v, w] {
                        self.interner.release(id);
                    }
                }
            }
        }
        if self.words.is_pending() {
            self.apply_visibility(config);
        }
        saturate(evicted_counts + evicted_words + evicted_ngrams)
    }

    /// `persist` 用：只标记待可见性变更，合成中用户词 id 保持有效。
    pub fn mark_pending_rebuild(&mut self, config: &LearnerConfig) {
        let (counts, tick, half_life) = (&self.counts, self.tick, config.heat_half_life);
        self.words.mark_if_changed(
            |id| counts.heat_now(id, tick, half_life),
            config.user_word_hide_heat,
            &self.interner,
        );
    }

    /// 兼容旧 trait 名称；引擎在合成为空时应用可见性，不重建快照。
    pub fn rebuild_if_pending(&mut self, config: &LearnerConfig) {
        if self.words.is_pending() {
            self.apply_visibility(config);
            self.interner.reclaim();
        }
    }

    /// 应用可见性不构建词典；调用者已经清空合成。
    fn apply_visibility(&mut self, config: &LearnerConfig) {
        self.words
            .apply_visibility(&self.counts, self.tick, config, &mut self.interner);
    }

    /// 调用者必须保证合成为空；只合并内存快照，不做 I/O。
    pub fn maintain_snapshot(&mut self, config: &LearnerConfig) -> Result<bool, dict::Error> {
        let merged = self.words.maintain_snapshot(
            &mut self.interner,
            |id| self.counts.heat_now(id, self.tick, config.heat_half_life),
            config.user_word_hide_heat,
        )?;
        let expressions_changed = self.expressions.maintain();
        self.interner.reclaim();
        Ok(merged || expressions_changed)
    }

    /// 全部表按文本排序成 TSV 行（落盘内容确定，便于比对）。
    pub fn to_rows(&self) -> Rows {
        let text = |id: u32| self.interner.text(id).map(str::to_string);
        let mut words: Vec<WordRow> = self
            .words
            .iter()
            .filter_map(|(key, tick)| {
                Some(WordRow {
                    syllables: key.syllables.to_vec(),
                    text: text(key.text)?,
                    tick,
                })
            })
            .collect();
        words.sort_by(|a, b| a.text.cmp(&b.text).then(a.syllables.cmp(&b.syllables)));
        let mut counts: Vec<CountRow> = self
            .counts
            .iter()
            .filter_map(|(id, h)| {
                Some(CountRow {
                    text: text(id)?,
                    heat: h.heat,
                    last_tick: h.last_tick,
                })
            })
            .collect();
        counts.sort_by(|a, b| a.text.cmp(&b.text));
        let mut ngrams = self.ngram_rows();
        ngrams.sort_by(|a, b| a.context.cmp(&b.context).then(a.word.cmp(&b.word)));
        let mut expressions: Vec<_> = self.expressions.rows().cloned().collect();
        expressions.sort_by(|a, b| a.text.cmp(&b.text).then(a.syllables.cmp(&b.syllables)));
        Rows {
            preferences: self.preferences.rows(),
            expressions,
            tick: self.tick,
            words,
            counts,
            ngrams,
            wubi86: self.wubi86.rows(),
            ..Rows::default()
        }
    }

    pub(crate) fn to_dated_rows(&self) -> Rows {
        let mut rows = self.to_rows();
        rows.day = self.day;
        rows.dated_counts = self
            .counts
            .dated_rows()
            .filter_map(|(id, mass, day, last_tick)| {
                Some(crate::tsv::DatedCountRow {
                    text: self.interner.text(id)?.to_string(),
                    mass,
                    day,
                    last_tick,
                })
            })
            .collect();
        rows.dated_counts.sort_by(|a, b| a.text.cmp(&b.text));
        rows.dated_ngrams = self
            .ngram
            .dated_rows()
            .filter_map(|(context, word, count, mass)| {
                Some(crate::tsv::DatedNgramRow {
                    context: context
                        .into_iter()
                        .map(|id| self.interner.text(id).map(str::to_string))
                        .collect::<Option<Vec<_>>>()?,
                    word: self.interner.text(word)?.to_string(),
                    count,
                    mass,
                    day: self.day,
                })
            })
            .collect();
        rows.dated_ngrams
            .sort_by(|a, b| a.context.cmp(&b.context).then(a.word.cmp(&b.word)));
        rows.dated_expressions = self.expressions.dated_rows().collect();
        rows.dated_expressions.sort_by(|a, b| {
            a.expression
                .text
                .cmp(&b.expression.text)
                .then(a.expression.syllables.cmp(&b.expression.syllables))
        });
        rows.dated_preferences = self.preferences.dated_rows();
        rows
    }

    fn ngram_rows(&self) -> Vec<NgramRow> {
        let text = |id: u32| self.interner.text(id).map(str::to_string);
        let bigrams = self.ngram.bigrams().filter_map(|((v, w), count)| {
            Some(NgramRow {
                context: vec![text(v)?],
                word: text(w)?,
                count,
            })
        });
        let trigrams = self.ngram.trigrams().filter_map(|((u, v, w), count)| {
            Some(NgramRow {
                context: vec![text(u)?, text(v)?],
                word: text(w)?,
                count,
            })
        });
        bigrams.chain(trigrams).collect()
    }

    /// 由 TSV 行建表：校验文本/位置、执行容量上限并构建用户词典；返回拒绝行与超限丢弃数。
    pub fn from_rows(rows: Rows, config: &LearnerConfig) -> (Tables, u32) {
        let Rows {
            preferences,
            expressions,
            tick,
            words,
            counts,
            ngrams,
            day,
            dated_counts,
            dated_ngrams,
            dated_expressions,
            dated_preferences,
            wubi86,
        } = rows;
        let mut tables = Tables {
            tick,
            ..Tables::default()
        };
        let mut dropped = 0u32;
        for row in wubi86 {
            dropped = dropped.saturating_add(u32::from(!tables.wubi86.insert(row)));
        }
        if let Some(day) = day {
            tables.set_day(day, config.heat_half_life);
        }
        for row in if dated_preferences.is_empty() {
            preferences
        } else {
            Vec::new()
        } {
            tables.accept_load_row(LoadRow::Preference(row));
        }
        for row in if dated_expressions.is_empty() {
            expressions
        } else {
            Vec::new()
        } {
            dropped = dropped
                .saturating_add(u32::from(!tables.accept_load_row(LoadRow::Expression(row))));
        }
        for row in if dated_counts.is_empty() {
            counts
        } else {
            Vec::new()
        } {
            dropped =
                dropped.saturating_add(u32::from(!tables.accept_load_row(LoadRow::Count(row))));
        }
        for row in words {
            dropped =
                dropped.saturating_add(u32::from(!tables.accept_load_row(LoadRow::Word(row))));
        }
        for row in if dated_ngrams.is_empty() {
            ngrams
        } else {
            Vec::new()
        } {
            dropped =
                dropped.saturating_add(u32::from(!tables.accept_load_row(LoadRow::Ngram(row))));
        }
        for row in dated_counts {
            dropped = dropped
                .saturating_add(u32::from(!tables.accept_load_row(LoadRow::DatedCount(row))));
        }
        for row in dated_ngrams {
            dropped = dropped
                .saturating_add(u32::from(!tables.accept_load_row(LoadRow::DatedNgram(row))));
        }
        for row in dated_expressions {
            dropped = dropped.saturating_add(u32::from(
                !tables.accept_load_row(LoadRow::DatedExpression(row)),
            ));
        }
        for row in dated_preferences {
            tables.accept_load_row(LoadRow::DatedPreference(row));
        }
        dropped = dropped.saturating_add(tables.finish_load(config));
        (tables, dropped)
    }

    pub(crate) fn accept_load_row(&mut self, row: LoadRow) -> bool {
        match row {
            LoadRow::Day(day) => {
                // Generation metadata arrives before its rows; no legacy heat exists yet.
                self.set_day(day, crate::constants::HEAT_HALF_LIFE);
                true
            }
            LoadRow::Wubi86(row) => self.wubi86.insert(row),
            LoadRow::DatedExpression(row) => self.expressions.insert_dated(row),
            LoadRow::DatedPreference(row) => {
                self.preferences.load_dated(row);
                true
            }
            LoadRow::DatedCount(row) => {
                let Some(mass) = crate::calendar::DatedMass::new(row.mass, row.day) else {
                    return false;
                };
                if !word_ok(&row.text) {
                    return false;
                }
                let Some(id) = self.interner.intern(&row.text) else {
                    return false;
                };
                if self.counts.get(id).is_none() {
                    self.interner.retain(id);
                }
                self.counts.insert_dated(id, mass, row.last_tick);
                true
            }
            LoadRow::DatedNgram(row) => {
                let Some(mass) = crate::calendar::DatedMass::new(row.mass, row.day) else {
                    return false;
                };
                let row = NgramRow {
                    context: row.context,
                    word: row.word,
                    count: row.count,
                };
                if !self.load_ngram(&row) {
                    return false;
                }
                let context = row
                    .context
                    .iter()
                    .map(|text| self.interner.get(text))
                    .collect::<Option<Vec<_>>>();
                if let (Some(context), Some(word)) = (context, self.interner.get(&row.word)) {
                    self.ngram.restore_mass(&context, word, mass);
                }
                true
            }
            LoadRow::Expression(row) => self.expressions.insert(row),
            LoadRow::Preference(row) => {
                self.preferences.load(row);
                true
            }
            LoadRow::Tick(tick) => {
                self.tick = self.tick.max(tick);
                true
            }
            LoadRow::Count(row) => {
                if !word_ok(&row.text) {
                    return false;
                }
                if let Some(id) = self.interner.intern(&row.text) {
                    let was_present = self.counts.get(id).is_some();
                    if !self.counts.insert(
                        id,
                        Heat {
                            heat: row.heat,
                            last_tick: row.last_tick,
                        },
                    ) {
                        self.interner.reclaim();
                        return false;
                    }
                    if !was_present {
                        self.interner.retain(id);
                    }
                }
                true
            }
            LoadRow::Word(row) => {
                if !word_ok(&row.text) {
                    return false;
                }
                if let Some(id) = self.interner.intern(&row.text)
                    && valid_word(&row.syllables, &row.text)
                    && let Some(syllables) = SyllableKey::try_from_slice(&row.syllables)
                {
                    let key = WordKey {
                        text: id,
                        syllables,
                    };
                    if self.words.insert(key, row.tick) {
                        self.interner.retain(id);
                    }
                }
                true
            }
            LoadRow::Ngram(row) => self.load_ngram(&row),
        }
    }

    pub(crate) fn finish_load(&mut self, config: &LearnerConfig) -> u32 {
        self.ngram.recount();
        let dropped = self
            .enforce_caps(config)
            .saturating_add(self.preferences.finish_load());
        // 加载允许打包；失败时可见增量仍保留，显式维护可以重试。
        let _ = self.maintain_snapshot(config);
        self.interner.reclaim();
        dropped
    }

    fn load_ngram(&mut self, row: &NgramRow) -> bool {
        if !word_ok(&row.word)
            || !(1..=2).contains(&row.context.len())
            || !row
                .context
                .iter()
                .enumerate()
                .all(|(i, c)| context_word_ok(c, i))
        {
            return false;
        }
        let ids: Option<Vec<u32>> = row
            .context
            .iter()
            .chain(std::iter::once(&row.word))
            .map(|text| self.interner.intern(text))
            .collect();
        match ids.as_deref() {
            Some([v, w]) => {
                if row.count > 0 && self.ngram.bigram(*v, *w) == 0 {
                    self.interner.retain(*v);
                    self.interner.retain(*w);
                }
                self.ngram.add_bigram(*v, *w, row.count);
            }
            Some([u, v, w]) => {
                if row.count > 0 && self.ngram.trigram(*u, *v, *w) == 0 {
                    for id in [*u, *v, *w] {
                        self.interner.retain(id);
                    }
                }
                self.ngram.add_trigram(*u, *v, *w, row.count);
            }
            _ => return false,
        }
        true
    }

    /// 可选压缩驻留槽：空闲条目 > max(活跃 / COMPACT_SLACK_DIVISOR,
    /// COMPACT_MIN_SLACK) 时重编号并同步映射各表；常规文本回收不依赖此方法。
    /// 用户词典对象与 epoch 不动（它的词 id 与驻留 id 无关）。
    pub fn compact_if_bloated(&mut self) -> bool {
        let live = self.live_ids();
        let slack = (live.len() / COMPACT_SLACK_DIVISOR).max(COMPACT_MIN_SLACK);
        if self.interner.len() <= live.len() + slack {
            return false;
        }
        let (interner, map) = self.interner.compacted(&live);
        self.counts.remap(&map);
        self.words.remap(&map);
        self.ngram.remap(&map);
        self.interner = interner;
        true
    }

    fn live_ids(&self) -> Vec<u32> {
        let mut live: HashSet<u32> = HashSet::default();
        live.extend(self.counts.iter().map(|(id, _)| id));
        live.extend(self.words.text_ids());
        // 快照与尚待隐藏的增量词也要保住驻留 id
        live.extend(
            self.words
                .book_keys(&self.interner)
                .into_iter()
                .map(|key| key.text),
        );
        live.extend(self.ngram.ids());
        live.into_iter().collect()
    }
}

impl UserLexicon for Tables {
    fn is_personal_expression(&self, local_id: u32) -> bool {
        self.expressions.get(local_id).is_some_and(|row| {
            row.syllables.len() <= engine::MAX_SYLLABLES
                && self.find(&row.syllables, &row.text) == Some(local_id)
        })
    }

    fn lookup(&self, specs: &[SyllableSpec]) -> Vec<u32> {
        let mut ids = self.words.lookup_delta(specs, &self.interner);
        if let Some(dict) = self.words.dict() {
            ids.extend(
                dict.lookup(specs)
                    .into_iter()
                    .filter(|&id| self.words.snapshot_visible(id)),
            );
        }
        let derived = self.expressions.lookup(specs);
        let derived: Vec<_> = derived
            .into_iter()
            .filter(|&other| {
                !ids.iter().any(|&id| {
                    self.expressions.get(other).is_some_and(|row| {
                        self.text(id) == Some(row.text.as_str())
                            && self.key_of(id).as_deref() == Some(row.syllables.as_slice())
                    })
                })
            })
            .collect();
        ids.extend(derived);
        ids
    }

    fn text(&self, local_id: u32) -> Option<&str> {
        if let Some(row) = self.expressions.get(local_id) {
            return Some(&row.text);
        }
        if let Some(key) = self.words.delta_key(local_id) {
            return self.interner.text(key.text);
        }
        self.words.snapshot_visible(local_id).then_some(())?;
        self.words.dict()?.text(local_id)
    }

    fn key_of(&self, local_id: u32) -> Option<Vec<u16>> {
        if let Some(row) = self.expressions.get(local_id) {
            return Some(row.syllables.clone());
        }
        if let Some(key) = self.words.delta_key(local_id) {
            return Some(key.syllables.to_vec());
        }
        self.words.snapshot_visible(local_id).then_some(())?;
        self.words.dict()?.key_of(local_id)
    }

    fn find(&self, syllables: &[u16], text: &str) -> Option<u32> {
        let specs: Vec<_> = syllables.iter().map(|&s| SyllableSpec::exact(s)).collect();
        self.lookup(&specs)
            .into_iter()
            .find(|&id| self.text(id) == Some(text))
    }
}
