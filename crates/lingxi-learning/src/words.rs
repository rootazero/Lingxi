//! 用户词表（spec §8.2，裁决 R5）：每条存 (规范音节键, 文本, 建词 tick)；热度读计数表，不另存。
//! 可建集合（热度 ≥ 隐藏阈且条目合法）变化时用 `Dictionary::from_entries` 重建 Owned 用户词典，epoch
//! 加一；`persist` 只标记待重建，重建由调用方在合成为空时执行（spec §8.1「id 稳定性」）。
//!
//! 「可建集合是否变化」按条目增量判定（终审 I1）：每条带 `in_book`（上次成功构建时它在不在词典里），
//! 另记 `book_len`（那次构建的条数）。判定只扫一遍词表算「现在该不该在」，与 `in_book` 逐条比较，
//! 再核对仍在词表里的 `in_book` 条数等于 `book_len`（淘汰掉的词典条目靠这一条发现）。不克隆、不排序、
//! 不从词典反查文本；只有集合真的变了才走 `Dictionary::from_entries`。每条多两个布尔，正好填进原先 (键, tick) 桶的对齐空隙，桶大小不变。
//!
//! 「可建集合为空」与「`Dictionary::from_entries` 真的构建失败」是两回事：前者是合法结果（用户词典
//! 变 `None`，epoch 照常加一）；后者（如同键词数超过磁盘布局的 u16 上限）必须原样保留旧词典与
//! `in_book`、不涨 epoch，否则一次偶发的构建失败会悄悄清空全部用户词却看起来跟「真没有可见词」一样。
//! `build()` 因此用 `Result` 区分这两种情况。
use foldhash::HashMap;
use lingxi_engine::{Dictionary, Entry, MAX_SYLLABLES, MAX_TEXT_BYTES, syllable};

use crate::constants::EVICT_BATCH_DIVISOR;
use crate::counts::lowest_first;
use crate::intern::Interner;

/// 用户词的键：文本（驻留 id）与规范音节。同字不同音是两个词。
#[derive(Clone, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct WordKey {
    pub text: u32,
    pub syllables: Vec<u16>,
}

/// 能进用户词典的条目：1–`MAX_SYLLABLES` 个合法音节、非空且 ≤ `MAX_TEXT_BYTES` 字节的文本。
pub fn valid_word(syllables: &[u16], text: &str) -> bool {
    !syllables.is_empty()
        && syllables.len() <= MAX_SYLLABLES
        && syllables.iter().all(|&s| syllable(s).is_some())
        && !text.is_empty()
        && text.len() <= MAX_TEXT_BYTES
}

/// 词表里每条的状态。
#[derive(Clone, Copy, Debug)]
struct WordState {
    /// 建词 tick。
    tick: u32,
    /// 当前用户词典里有它（最近一次成功构建时它在可建集合里）。
    in_book: bool,
    /// 最近一次判定时它在可建集合里；只在 `refresh` 与随后的构建之间有意义。
    wanted: bool,
}

#[derive(Default)]
pub struct UserWords {
    words: HashMap<WordKey, WordState>,
    dict: Option<Dictionary>,
    /// 当前用户词典的条数（构建时的可建集合大小；词典为 `None` 时为 0）。
    book_len: usize,
    epoch: u32,
    pending: bool,
}

impl UserWords {
    pub fn len(&self) -> usize {
        self.words.len()
    }

    pub fn is_empty(&self) -> bool {
        self.words.is_empty()
    }

    /// 新建返回真；已有（同文本同音节）不改建词 tick，返回假。
    pub fn insert(&mut self, key: WordKey, tick: u32) -> bool {
        if self.words.contains_key(&key) {
            return false;
        }
        let state = WordState {
            tick,
            in_book: false,
            wanted: false,
        };
        self.words.insert(key, state);
        true
    }

    pub fn iter(&self) -> impl Iterator<Item = (&WordKey, u32)> + '_ {
        self.words.iter().map(|(key, state)| (key, state.tick))
    }

    pub fn dict(&self) -> Option<&Dictionary> {
        self.dict.as_ref()
    }

    pub fn epoch(&self) -> u32 {
        self.epoch
    }

    pub fn is_pending(&self) -> bool {
        self.pending
    }

    /// 当前用户词典的条目，反查成 (驻留 id, 音节) 并排序；文本已不在驻留表的条目略去。
    /// 只给驻留表压缩（落盘路径）与测试用，上屏路径不调。
    pub fn book_keys(&self, interner: &Interner) -> Vec<WordKey> {
        let Some(dict) = &self.dict else {
            return Vec::new();
        };
        let mut keys: Vec<WordKey> = dict
            .entries()
            .filter_map(|entry| {
                Some(WordKey {
                    text: interner.get(entry.text)?,
                    syllables: dict.key_of(entry.id)?,
                })
            })
            .collect();
        keys.sort();
        keys
    }

    /// `persist` 用：可建集合与当前词典不同就标记待重建，不动词典（合成中用户词 id 保持有效）。
    /// `heat` 给文本 id 的当前热度，热度 ≥ `hide` 的合法条目可建。
    pub fn mark_if_changed(&mut self, heat: impl Fn(u32) -> f32, hide: f32, interner: &Interner) {
        if self.refresh(heat, hide, interner) {
            self.pending = true;
        }
    }

    /// 可建集合变化时重建用户词典并 epoch 加一；返回是否重建。总是清掉待重建标记（即使构建失败，
    /// 也不再需要下次重试同一个可建集合——它会一直失败）。
    /// 真正的构建失败（`build` 返回 `Err`）保留旧词典、不涨 epoch，跟「可建集合为空」区分开。
    pub fn rebuild_if_changed(
        &mut self,
        heat: impl Fn(u32) -> f32,
        hide: f32,
        interner: &Interner,
    ) -> bool {
        self.rebuild_with(heat, hide, interner, build)
    }

    /// `rebuild_if_changed` 的可注入版本：最后一步「可建集合 → 词典」由调用方给。真实路径永远传
    /// `build`；测试借此在不碰 `Dictionary::from_entries` 真实失败条件的前提下，端到端验证构建失败
    /// 分支的三个外部可见保证——旧词典保留、epoch 不涨、返回 `false`（`pending` 仍照常清掉）。
    fn rebuild_with(
        &mut self,
        heat: impl Fn(u32) -> f32,
        hide: f32,
        interner: &Interner,
        build: impl Fn(&[&WordKey], &Interner) -> Result<Option<Dictionary>, BuildFailed>,
    ) -> bool {
        self.pending = false;
        if !self.refresh(heat, hide, interner) {
            return false;
        }
        let buildable: Vec<&WordKey> = self
            .words
            .iter()
            .filter(|(_, state)| state.wanted)
            .map(|(key, _)| key)
            .collect();
        let len = buildable.len();
        match build(&buildable, interner) {
            Ok(dict) => {
                self.dict = dict;
                self.book_len = len;
                for state in self.words.values_mut() {
                    state.in_book = state.wanted;
                }
                self.epoch = self.epoch.wrapping_add(1);
                true
            }
            Err(BuildFailed) => false,
        }
    }

    /// 扫一遍词表，给每条记下「现在是否可建」（`wanted`），返回可建集合是否与当前词典不同：
    /// 有一条 `wanted != in_book`，或仍在词表里的词典条目数不等于 `book_len`（有词典条目已被淘汰）。
    /// 条目键与文本不变，合法性只取决于它们，不必缓存；热度随 tick 衰减，所以每次都要重算。
    fn refresh(&mut self, heat: impl Fn(u32) -> f32, hide: f32, interner: &Interner) -> bool {
        let mut changed = false;
        let mut in_book = 0usize;
        for (key, state) in &mut self.words {
            state.wanted = heat(key.text) >= hide
                && interner
                    .text(key.text)
                    .is_some_and(|text| valid_word(&key.syllables, text));
            changed |= state.wanted != state.in_book;
            in_book += usize::from(state.in_book);
        }
        changed || in_book != self.book_len
    }

    /// 超过 `cap` 时淘汰热度最低者（一次淘汰到上限的 99%，同热度按键升序）；返回淘汰条数。
    /// 已在用户词典里的被淘汰词要等下一次重建才消失。
    pub fn evict_over(&mut self, cap: usize, heat: impl Fn(u32) -> f32) -> usize {
        if self.words.len() <= cap {
            return 0;
        }
        let target = cap - cap / EVICT_BATCH_DIVISOR;
        let excess = self.words.len() - target;
        let mut ranked: Vec<(f32, WordKey)> = self
            .words
            .keys()
            .map(|key| (heat(key.text), key.clone()))
            .collect();
        lowest_first(&mut ranked, excess);
        for (_, key) in ranked.into_iter().take(excess) {
            self.words.remove(&key);
        }
        excess
    }

    /// 词表引用的全部文本 id（驻留表压缩用；当前词典里的文本另由 `book_keys` 给出）。
    pub fn text_ids(&self) -> impl Iterator<Item = u32> + '_ {
        self.words.keys().map(|key| key.text)
    }

    /// 驻留表压缩后的 id 重映射；用户词典对象、`in_book` 与 epoch 不动（词典的词 id 与驻留 id 无关）。
    pub fn remap(&mut self, map: &HashMap<u32, u32>) {
        let words = std::mem::take(&mut self.words);
        self.words = words
            .into_iter()
            .filter_map(|(key, state)| {
                let text = *map.get(&key.text)?;
                Some((WordKey { text, ..key }, state))
            })
            .collect();
    }
}

/// 可建集合 → Owned 用户词典。空集合是合法结果（`Ok(None)`，真的没有可见用户词）；非空集合但
/// `Dictionary::from_entries` 失败是构建失败（`Err`）——`refresh` 已经用 `valid_word` 过滤过一遍，
/// 这里失败只会是磁盘布局层面的限制（如同键词数超过 u16 上限），调用方要把它跟「空」严格分开。
/// 输入顺序无关：`from_entries` 按 (音节, 分数, 文本) 排序，用户词权重全为 1。
fn build(buildable: &[&WordKey], interner: &Interner) -> Result<Option<Dictionary>, BuildFailed> {
    build_with(buildable, interner, Dictionary::from_entries)
}

/// `build()` 的可注入版本：最后一步「条目 → 词典」由调用方给，测试借此在不凑超大 fixture 的前提下
/// 验证「非空但构建失败」分支（真实路径永远传 `Dictionary::from_entries`）。
fn build_with<E>(
    buildable: &[&WordKey],
    interner: &Interner,
    from_entries: impl FnOnce(Vec<Entry>) -> Result<Dictionary, E>,
) -> Result<Option<Dictionary>, BuildFailed> {
    let entries: Vec<Entry> = buildable
        .iter()
        .filter_map(|key| {
            Some(Entry {
                syllables: key.syllables.clone(),
                text: interner.text(key.text)?.to_string(),
                weight: 1,
            })
        })
        .collect();
    if entries.is_empty() {
        return Ok(None);
    }
    from_entries(entries).map(Some).map_err(|_| BuildFailed)
}

/// `build()` 内部的失败标记：不外泄 `lingxi-dict` 的具体错误类型——`lingxi-learning` 不直接依赖
/// `lingxi-dict`，只经 `lingxi-engine` 再导出拿到 `Dictionary` / `Entry`。
struct BuildFailed;

#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_engine::syllable_id;

    fn syl(names: &str) -> Vec<u16> {
        names.split(' ').map(|n| syllable_id(n).unwrap()).collect()
    }

    fn texts(dict: &Dictionary) -> Vec<&str> {
        dict.entries().map(|e| e.text).collect()
    }

    /// 驻留表 + 一个词表；返回每个文本的 id。
    fn setup(rows: &[(&str, &str)]) -> (Interner, UserWords, Vec<u32>) {
        let mut interner = Interner::default();
        let mut words = UserWords::default();
        let mut ids = Vec::new();
        for (text, names) in rows {
            let id = interner.intern(text).unwrap();
            words.insert(
                WordKey {
                    text: id,
                    syllables: syl(names),
                },
                1,
            );
            ids.push(id);
        }
        (interner, words, ids)
    }

    #[test]
    fn visible_words_build_the_book_and_bump_the_epoch() {
        let (interner, mut words, ids) = setup(&[("豪的", "hao de")]);
        assert!(words.dict().is_none());
        assert!(words.rebuild_if_changed(|_| 2.0, 0.05, &interner));
        assert_eq!(words.epoch(), 1);
        assert_eq!(texts(words.dict().unwrap()), ["豪的"]);
        assert_eq!(
            words.book_keys(&interner),
            [WordKey {
                text: ids[0],
                syllables: syl("hao de")
            }]
        );
        // 同一可见集合不重建
        assert!(!words.rebuild_if_changed(|_| 2.0, 0.05, &interner));
        assert_eq!(words.epoch(), 1);
    }

    #[test]
    fn cold_words_are_hidden_and_an_empty_book_is_none() {
        let (interner, mut words, _) = setup(&[("豪的", "hao de")]);
        words.rebuild_if_changed(|_| 2.0, 0.05, &interner);
        assert!(words.rebuild_if_changed(|_| 0.01, 0.05, &interner));
        assert!(words.dict().is_none());
        assert!(words.book_keys(&interner).is_empty());
        assert_eq!(words.epoch(), 2);
        assert_eq!(words.len(), 1, "hidden, not deleted");
    }

    #[test]
    fn a_real_build_failure_is_an_err_not_an_empty_book() {
        // 凑一个让 `Dictionary::from_entries` 真的溢出的 fixture（同键 65536+ 条不同文本）不现实；
        // 用 `build_with` 注入一个失败的「条目 → 词典」步骤，验证非空可建集合走到 `Err`、不会被
        // 误判成「空可见集合」的 `Ok(None)`。
        let (interner, words, _) = setup(&[("豪的", "hao de")]);
        let buildable: Vec<&WordKey> = words.words.keys().collect();
        assert!(!buildable.is_empty());
        let failing = build_with(&buildable, &interner, |_: Vec<Entry>| {
            Err::<Dictionary, ()>(())
        });
        assert!(matches!(failing, Err(BuildFailed)));
        // 对照：空可见集合无论传哪个 `from_entries` 都短路成 `Ok(None)`，闭包根本不会被调用。
        let empty = build_with(&[], &interner, |_: Vec<Entry>| Err::<Dictionary, ()>(()));
        assert!(matches!(empty, Ok(None)));
    }

    #[test]
    fn rebuild_failure_keeps_the_old_book_epoch_and_pending_flag() {
        // 跟上一条测试不同：这条要端到端走公开路径的失败分支（`rebuild_with` 注入失败，模拟
        // `rebuild_if_changed` 内部真的调到 `Err(BuildFailed)` 那条臂），钉住三个外部可见保证：
        // 旧词典原样保留、epoch 不涨、返回 false；顺带钉住 pending 标记仍照常清掉。
        let (mut interner, mut words, _) = setup(&[("豪的", "hao de")]);
        assert!(words.rebuild_if_changed(|_| 1.0, 0.05, &interner));
        assert_eq!(words.epoch(), 1);
        // 存成 owned，跟 `words` 的借用脱钩，后面才能一边比较一边继续可变借用 `words`。
        let before: Vec<String> = texts(words.dict().unwrap())
            .into_iter()
            .map(String::from)
            .collect();
        assert_eq!(before, ["豪的"]);

        // 加一个新词，让可见集合跟当前词典不同——否则 `rebuild_with` 判定「未变化」，根本不会调
        // 到注入的构建函数。
        let extra = interner.intern("好哒").unwrap();
        words.insert(
            WordKey {
                text: extra,
                syllables: syl("hao da"),
            },
            2,
        );
        let rebuilt = words.rebuild_with(
            |_| 1.0,
            0.05,
            &interner,
            |keys, _| {
                assert_eq!(keys.len(), 2, "新词让可建集合变成两条");
                Err(BuildFailed)
            },
        );
        assert!(!rebuilt, "构建失败要返回 false");
        let after: Vec<String> = texts(words.dict().unwrap())
            .into_iter()
            .map(String::from)
            .collect();
        assert_eq!(after, before, "旧词典原样保留");
        assert_eq!(words.epoch(), 1, "epoch 不涨");
        assert!(
            !words.is_pending(),
            "即便构建失败也清掉待重建标记，不然每次调用都白重试一遍必然失败的构建"
        );
    }

    #[test]
    fn evicting_a_word_in_the_book_counts_as_a_change() {
        // 淘汰的词典条目已不在词表里，逐条比较看不见它；靠 `book_len` 与剩余 `in_book` 条数不等发现。
        let (interner, mut words, ids) = setup(&[("甲乙", "jia yi"), ("丙丁", "bing ding")]);
        let heat = |id: u32| if id == ids[1] { 0.1 } else { 1.0 };
        assert!(words.rebuild_if_changed(heat, 0.05, &interner));
        assert_eq!(texts(words.dict().unwrap()).len(), 2);
        assert_eq!(words.evict_over(1, heat), 1);
        assert!(words.rebuild_if_changed(heat, 0.05, &interner));
        assert_eq!(texts(words.dict().unwrap()), ["甲乙"]);
        assert_eq!(words.epoch(), 2);
        assert!(!words.rebuild_if_changed(heat, 0.05, &interner));
    }

    #[test]
    fn a_new_visible_word_is_a_change_and_a_new_hidden_one_is_not() {
        let (mut interner, mut words, _) = setup(&[("豪的", "hao de")]);
        assert!(words.rebuild_if_changed(|_| 1.0, 0.05, &interner));
        let cold = interner.intern("好哒").unwrap();
        let key = WordKey {
            text: cold,
            syllables: syl("hao da"),
        };
        assert!(words.insert(key, 2));
        let heat = |id: u32| if id == cold { 0.01 } else { 1.0 };
        assert!(
            !words.rebuild_if_changed(heat, 0.05, &interner),
            "新词在隐藏阈下"
        );
        assert!(words.rebuild_if_changed(|_| 1.0, 0.05, &interner));
        assert_eq!(texts(words.dict().unwrap()).len(), 2);
        assert_eq!(words.epoch(), 2);
    }

    #[test]
    fn marking_only_flags_pending_and_rebuilding_clears_it() {
        let (interner, mut words, _) = setup(&[("豪的", "hao de")]);
        words.mark_if_changed(|_| 2.0, 0.05, &interner);
        assert!(words.is_pending() && words.dict().is_none());
        words.rebuild_if_changed(|_| 2.0, 0.05, &interner);
        assert!(!words.is_pending());
        words.mark_if_changed(|_| 2.0, 0.05, &interner);
        assert!(!words.is_pending(), "unchanged set does not flag");
    }

    #[test]
    fn invalid_entries_are_filtered_before_building_the_book() {
        let mut interner = Interner::default();
        let mut words = UserWords::default();
        let good = interner.intern("豪的").unwrap();
        let long = interner.intern("好好好好好好好好好").unwrap();
        let empty = interner.intern("空").unwrap();
        let bogus = interner.intern("怪").unwrap();
        words.insert(
            WordKey {
                text: good,
                syllables: syl("hao de"),
            },
            1,
        );
        words.insert(
            WordKey {
                text: long,
                syllables: vec![syl("hao")[0]; 9],
            },
            1,
        );
        words.insert(
            WordKey {
                text: empty,
                syllables: Vec::new(),
            },
            1,
        );
        words.insert(
            WordKey {
                text: bogus,
                syllables: vec![9999],
            },
            1,
        );
        assert_eq!(words.len(), 4);
        assert!(words.rebuild_if_changed(|_| 1.0, 0.05, &interner));
        // 一条不合法就会让 from_entries 整批失败；过滤后合法的照常可查
        assert_eq!(texts(words.dict().unwrap()), ["豪的"]);
        // 不合法条目不算「集合变化」：同一可见集合再来一次不重建、不涨 epoch
        assert!(!words.rebuild_if_changed(|_| 1.0, 0.05, &interner));
        assert_eq!(words.epoch(), 1);
        assert!(!valid_word(&[], "空") && !valid_word(&syl("hao"), ""));
        assert!(valid_word(&syl("hao de"), "豪的"));
    }

    #[test]
    fn insert_reports_new_words_only() {
        let (_, mut words, ids) = setup(&[("豪的", "hao de")]);
        let key = WordKey {
            text: ids[0],
            syllables: syl("hao de"),
        };
        assert!(!words.insert(key.clone(), 9));
        assert_eq!(words.iter().map(|(_, tick)| tick).collect::<Vec<_>>(), [1]);
        // 同字不同音是另一个词
        assert!(words.insert(
            WordKey {
                text: ids[0],
                syllables: syl("hao di")
            },
            9
        ));
    }

    #[test]
    fn evicts_the_coldest_words_over_capacity() {
        let (_, mut words, ids) =
            setup(&[("甲乙", "jia yi"), ("丙丁", "bing ding"), ("戊己", "wu ji")]);
        let heat = |id: u32| if id == ids[1] { 0.1 } else { 1.0 };
        assert_eq!(words.evict_over(2, heat), 1);
        assert_eq!(words.len(), 2);
        assert!(words.iter().all(|(key, _)| key.text != ids[1]));
        assert_eq!(words.evict_over(2, heat), 0);
    }

    #[test]
    fn remap_keeps_the_book_and_epoch_and_renames_keys() {
        let (interner, mut words, ids) = setup(&[("豪的", "hao de"), ("好哒", "hao da")]);
        words.rebuild_if_changed(|_| 1.0, 0.05, &interner);
        let (fresh, map) = interner.compacted(&ids);
        words.remap(&map);
        assert_eq!(words.epoch(), 1);
        assert_eq!(texts(words.dict().unwrap()).len(), 2);
        let mut after: Vec<u32> = words.text_ids().collect();
        after.sort_unstable();
        let mut expected: Vec<u32> = ids.iter().map(|id| map[id]).collect();
        expected.sort_unstable();
        assert_eq!(after, expected);
        // 换了驻留表之后，同一可见集合仍判定为「未变化」
        assert!(!words.rebuild_if_changed(|_| 1.0, 0.05, &fresh));
        assert_eq!(words.epoch(), 1);
    }
}
