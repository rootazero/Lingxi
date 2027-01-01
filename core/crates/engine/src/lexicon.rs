//! base / 领域词 / 用户词只读视图的统一查询入口（spec §7.5）。用户词本地下标的次高位
//! 区分打包快照与增量索引；领域词用自己的独立标记位；引擎只负责包装和分派 id。
use std::collections::HashSet;

use dict::{Dictionary, MAX_SYLLABLES, WordId};
use pinyin::SyllableSpec;

/// 用户词 id 的高位标记。
pub const USER_WORD_TAG: u32 = 0x8000_0000;
/// 用户词本地下标中的增量层标记。
pub const DELTA_USER_TAG: u32 = 0x4000_0000;
/// 领域词 id 的高位标记（可选的独立 `domain.lx`）。与用户词标记互斥：用户标记是
/// bit31，这个标记是 bit29；base 词条数与用户下标都远小于 2²⁹，不会撞上。
pub const DOMAIN_WORD_TAG: u32 = 0x2000_0000;

/// 学习层提供的当前可见用户词视图。本地 id 不带 `USER_WORD_TAG`；快照下标小于
/// `DELTA_USER_TAG`，增量下标加上 `DELTA_USER_TAG`。调用者统一包装 user 高位。
///
/// 合成非空时，可见性与已发布 id 的文本/规范键必须保持稳定；隐藏、删除、槽复用或
/// 合并使旧 id 失效时，提供方须推进 learner epoch，让引擎在合成清空后重解析上下文。
pub trait UserLexicon {
    /// True only for a currently visible derived expression alias; legacy providers keep ownership.
    fn is_personal_expression(&self, _local_id: u32) -> bool {
        false
    }
    /// 返回逐位匹配的可见 id；同音同字只返回一个，增量版本优先。
    fn lookup(&self, specs: &[SyllableSpec]) -> Vec<u32>;
    /// 仅解析当前可见的本地 id；无效或隐藏 id 返回 None。
    fn text(&self, local_id: u32) -> Option<&str>;
    /// 返回当前可见词的完整规范音节键。
    fn key_of(&self, local_id: u32) -> Option<Vec<u16>>;
    /// 同时匹配规范音节与文本，遵守 lookup 的可见性与去重规则。
    fn find(&self, syllables: &[u16], text: &str) -> Option<u32>;
}

impl UserLexicon for Dictionary {
    fn lookup(&self, specs: &[SyllableSpec]) -> Vec<u32> {
        Dictionary::lookup(self, specs)
    }

    fn text(&self, local_id: u32) -> Option<&str> {
        Dictionary::text(self, local_id)
    }

    fn key_of(&self, local_id: u32) -> Option<Vec<u16>> {
        Dictionary::key_of(self, local_id)
    }

    fn find(&self, syllables: &[u16], text: &str) -> Option<u32> {
        if syllables.is_empty() || syllables.len() > MAX_SYLLABLES {
            return None;
        }
        let specs: Vec<_> = syllables.iter().map(|&s| SyllableSpec::exact(s)).collect();
        Dictionary::lookup(self, &specs)
            .into_iter()
            .find(|&id| Dictionary::text(self, id) == Some(text))
    }
}

pub fn is_user(id: WordId) -> bool {
    id & USER_WORD_TAG != 0
}

pub fn is_delta_user(id: WordId) -> bool {
    is_user(id) && id & DELTA_USER_TAG != 0
}

/// 用户词 id 在用户词典里的下标。
pub fn user_index(id: WordId) -> u32 {
    id & !USER_WORD_TAG
}

/// 用户词典下标 → 用户词 id。
pub fn user_id(index: u32) -> WordId {
    USER_WORD_TAG | index
}

pub fn is_domain(id: WordId) -> bool {
    !is_user(id) && id & DOMAIN_WORD_TAG != 0
}

/// 领域词 id 在领域词典里的下标。
pub fn domain_index(id: WordId) -> u32 {
    id & !DOMAIN_WORD_TAG
}

/// 领域词典下标 → 领域词 id。
pub fn domain_id(index: u32) -> WordId {
    DOMAIN_WORD_TAG | index
}

/// base、可选领域词典与统一用户词视图。
#[derive(Clone, Copy)]
pub struct Lexicon<'a> {
    pub base: &'a Dictionary,
    /// 可选领域词典：独立 `domain.lx`，词 id 一律带 [`DOMAIN_WORD_TAG`]。
    pub domain: Option<&'a Dictionary>,
    pub user: Option<&'a dyn UserLexicon>,
}

impl<'a> Lexicon<'a> {
    /// 只有 base + 用户词（没有领域词典）的视图；旧调用点保持原语义。
    pub fn new(base: &'a Dictionary, user: Option<&'a dyn UserLexicon>) -> Lexicon<'a> {
        Lexicon {
            base,
            domain: None,
            user,
        }
    }

    /// base + 可选领域词典 + 用户词的完整视图。
    pub fn with_domain(
        base: &'a Dictionary,
        domain: Option<&'a Dictionary>,
        user: Option<&'a dyn UserLexicon>,
    ) -> Lexicon<'a> {
        Lexicon { base, domain, user }
    }

    pub(crate) fn is_personal_expression(&self, id: WordId) -> bool {
        is_user(id)
            && self
                .user
                .is_some_and(|view| view.is_personal_expression(user_index(id)))
    }

    /// 按 (一元降序, id 升序) 取基础候选，再用扩展候选补足 `base_limit`。
    /// 用户词全部追加，不参与静态预算。前缀候选通过 `unranked_hits` 单独排序。
    pub fn lookup(&self, specs: &[SyllableSpec], base_limit: usize) -> Vec<WordId> {
        self.lookup_hits(specs, Some(base_limit))
    }

    /// Prefix ranking computes its own total order. Only bounded lookups need the unigram sort.
    pub(crate) fn unranked_hits(&self, specs: &[SyllableSpec]) -> Vec<WordId> {
        self.lookup_hits(specs, None)
    }

    fn lookup_hits(&self, specs: &[SyllableSpec], ranked_limit: Option<usize>) -> Vec<WordId> {
        let base_limit = ranked_limit.unwrap_or(usize::MAX);
        let mut base: Vec<(WordId, f32)> = self
            .base
            .lookup(specs)
            .into_iter()
            .filter_map(|id| self.base.logp(id).map(|logp| (id, logp)))
            .collect();
        let by_score =
            |a: &(WordId, f32), b: &(WordId, f32)| b.1.total_cmp(&a.1).then(a.0.cmp(&b.0));
        if base.len() > base_limit {
            base.select_nth_unstable_by(base_limit, by_score);
            base.truncate(base_limit);
        }
        if ranked_limit.is_some() {
            base.sort_unstable_by(by_score);
        }
        let mut out: Vec<WordId> = base.into_iter().map(|(id, _)| id).collect();
        let remaining = base_limit - out.len();
        if let Some(domain) = self.domain.filter(|_| remaining > 0)
            && let ids = domain.lookup(specs)
            && !ids.is_empty()
        {
            // A nonempty remainder means every scored base hit is still present.
            let seen: HashSet<&str> = out.iter().filter_map(|&id| self.base.text(id)).collect();
            let mut hits: Vec<(WordId, f32)> = ids
                .into_iter()
                // 下标必须落在领域标记位之外，否则 `domain_id` 会与别的标记撞车。
                .filter(|&index| index & DOMAIN_WORD_TAG == 0)
                .filter_map(|index| {
                    let text = domain.text(index)?;
                    (!seen.contains(text)).then_some((domain_id(index), domain.logp(index)?))
                })
                .collect();
            if hits.len() > remaining {
                hits.select_nth_unstable_by(remaining, by_score);
                hits.truncate(remaining);
            }
            if ranked_limit.is_some() {
                hits.sort_unstable_by(by_score);
            }
            out.extend(hits.into_iter().map(|(id, _)| id));
        }
        if let Some(user) = self.user {
            out.extend(
                user.lookup(specs)
                    .into_iter()
                    .filter(|&index| index < USER_WORD_TAG)
                    .map(user_id),
            );
        }
        out
    }

    /// Bounded prefix pool: at most `limit` from each enabled static source. The completion
    /// scorer applies the unchanged total budget after comparing context scores and extra syllables.
    pub fn lookup_prefix(&self, specs: &[SyllableSpec], limit: usize) -> Vec<WordId> {
        let mut out = self.base.lookup_prefix(specs, limit);
        if let Some(domain) = self.domain {
            out.extend(
                domain
                    .lookup_prefix(specs, limit)
                    .into_iter()
                    .filter(|index| index & DOMAIN_WORD_TAG == 0)
                    .map(domain_id),
            );
        }
        let mut seen = HashSet::new();
        out.retain(|&id| seen.insert((self.key_of(id), self.text(id))));
        out
    }

    pub fn text(&self, id: WordId) -> Option<&'a str> {
        if is_user(id) {
            self.user?.text(user_index(id))
        } else if is_domain(id) {
            self.domain?.text(domain_index(id))
        } else {
            self.base.text(id)
        }
    }

    /// 规范音节键（按 id 高位分派到对应词典的 `key_of`）。
    pub fn key_of(&self, id: WordId) -> Option<Vec<u16>> {
        if is_user(id) {
            self.user?.key_of(user_index(id))
        } else if is_domain(id) {
            self.domain?.key_of(domain_index(id))
        } else {
            self.base.key_of(id)
        }
    }

    /// 词的一元对数概率：base / 领域词各自查自己的词典；用户词没有静态一元。
    pub fn logp(&self, id: WordId) -> Option<f32> {
        if is_user(id) {
            None
        } else if is_domain(id) {
            self.domain?.logp(domain_index(id))
        } else {
            self.base.logp(id)
        }
    }

    /// 按规范音节键与文本在两本词典里找同音同字词（先 base 后 user）：建词护栏与末词 id 重解析用。
    /// 用户词典下标与 `lookup` 一样只认 `< USER_WORD_TAG` 的：带高位的下标经 `user_id` 会与别的
    /// 下标撞 id（实际词典远到不了 2³¹ 条，这里只是与 `lookup` 保持同一条规则）。
    pub fn find(&self, syllables: &[u16], text: &str) -> Option<WordId> {
        if syllables.is_empty() || syllables.len() > MAX_SYLLABLES {
            return None;
        }
        let specs: Vec<SyllableSpec> = syllables.iter().map(|&s| SyllableSpec::exact(s)).collect();
        let in_base = self
            .base
            .lookup(&specs)
            .into_iter()
            .find(|&id| self.base.text(id) == Some(text));
        in_base
            .or_else(|| self.find_domain(&specs, text))
            .or_else(|| self.find_user(syllables, text))
    }

    /// 只在领域词典里按规范音节与文本查找；不回退到 base / 用户词典。
    pub fn find_domain(&self, specs: &[SyllableSpec], text: &str) -> Option<WordId> {
        let domain = self.domain?;
        domain
            .lookup(specs)
            .into_iter()
            .filter(|&index| index & DOMAIN_WORD_TAG == 0)
            .find(|&index| domain.text(index) == Some(text))
            .map(domain_id)
    }

    /// 只在当前可见用户词典中按规范音节与文本查找；不回退到 base。
    pub fn find_user(&self, syllables: &[u16], text: &str) -> Option<WordId> {
        if syllables.is_empty() || syllables.len() > MAX_SYLLABLES {
            return None;
        }
        let index = self.user?.find(syllables, text)?;
        (index < USER_WORD_TAG).then(|| user_id(index))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testkit::sample_dictionary;
    use dict::Entry;
    use pinyin::{prefix_range, syllable_id};

    fn book(rows: &[(&str, &str)]) -> Dictionary {
        Dictionary::from_entries(
            rows.iter()
                .map(|(text, pinyin)| Entry::new(text, pinyin, 1).unwrap())
                .collect(),
        )
        .unwrap()
    }

    fn syl(names: &str) -> Vec<u16> {
        names.split(' ').map(|n| syllable_id(n).unwrap()).collect()
    }

    fn exact(names: &str) -> Vec<SyllableSpec> {
        syl(names).into_iter().map(SyllableSpec::exact).collect()
    }

    #[test]
    fn user_ids_carry_the_high_bit() {
        assert!(is_user(user_id(3)) && !is_user(3));
        assert_eq!(user_index(user_id(3)), 3);
        assert_eq!(user_id(0), 0x8000_0000);
    }

    #[test]
    fn user_view_preserves_base_and_snapshot_ids() {
        let base = sample_dictionary();
        let user = book(&[("豪的", "hao de")]);
        let view: &dyn UserLexicon = &user;
        let lexicon = Lexicon::new(&base, Some(view));
        let plain = Lexicon::new(&base, None);
        assert_eq!(
            lexicon.lookup(&exact("hao"), 2),
            plain.lookup(&exact("hao"), 2)
        );
        assert_eq!(lexicon.find_user(&syl("hao de"), "豪的"), Some(user_id(0)));
        assert_eq!(lexicon.text(user_id(0)), Some("豪的"));
        assert_eq!(lexicon.key_of(user_id(0)), Some(syl("hao de")));
        assert_eq!(lexicon.find_user(&[], "豪的"), None);
        assert_eq!(lexicon.find_user(&[0; MAX_SYLLABLES + 1], "豪的"), None);
        assert_eq!(lexicon.find_user(&[u16::MAX], "豪的"), None);
    }

    #[test]
    fn delta_tag_never_collides_with_snapshot() {
        let snapshot = user_id(7);
        let delta = user_id(DELTA_USER_TAG | 7);
        assert_ne!(snapshot, delta);
        assert_eq!(user_index(delta), DELTA_USER_TAG | 7);
        assert!(!is_delta_user(snapshot));
        assert!(is_delta_user(delta));
    }

    #[test]
    fn lookup_truncates_base_and_appends_every_user_word() {
        let base = sample_dictionary();
        let user = book(&[("昊", "hao"), ("蒿", "hao"), ("豪的", "hao de")]);
        let lexicon = Lexicon::new(&base, Some(&user));
        let ids = lexicon.lookup(&exact("hao"), 2);
        let texts: Vec<&str> = ids.iter().map(|&id| lexicon.text(id).unwrap()).collect();
        // base 一元最高的两个：好 8000、号 2000；用户词全部追加、不截断
        assert_eq!(&texts[..2], ["好", "号"]);
        assert_eq!(texts.len(), 4);
        assert!(ids[..2].iter().all(|&id| !is_user(id)));
        assert!(ids[2..].iter().all(|&id| is_user(id)));
        // 没有用户词典时就是 base
        let plain = Lexicon::new(&base, None);
        assert_eq!(plain.lookup(&exact("hao"), 2), ids[..2]);
    }

    #[test]
    fn lookup_orders_base_by_logp_then_id() {
        let base = sample_dictionary();
        let (lo, hi) = prefix_range("x").unwrap();
        let ids = Lexicon::new(&base, None).lookup(&[SyllableSpec::range(lo, hi)], 3);
        let names: Vec<&str> = ids.iter().map(|&id| base.text(id).unwrap()).collect();
        // 先 4000 与 行(xing) 4000 并列最高，按 id 升序；第三是 想 3500
        assert!(
            names[..2].contains(&"先") && names[..2].contains(&"行"),
            "{names:?}"
        );
        assert_eq!(names[2], "想");
    }

    #[test]
    fn lookup_breaks_logp_ties_by_ascending_id_before_truncating() {
        // 权重全为 1：一元全部相同，只剩 id 决定顺序与截断
        let base = book(&[("蒿", "hao"), ("昊", "hao"), ("豪", "hao"), ("浩", "hao")]);
        let lexicon = Lexicon::new(&base, None);
        let all = lexicon.lookup(&exact("hao"), usize::MAX);
        assert_eq!(all.len(), 4);
        assert!(all.windows(2).all(|w| w[0] < w[1]), "{all:?}");
        let logp: Vec<f32> = all.iter().map(|&id| base.logp(id).unwrap()).collect();
        assert!(logp.iter().all(|&l| l == logp[0]), "{logp:?}");
        assert_eq!(lexicon.lookup(&exact("hao"), 2), all[..2]);
        assert_eq!(
            lexicon.lookup(&exact("hao"), 0),
            [],
            "base_limit 0 keeps no base word"
        );
    }

    #[test]
    fn lookup_prefix_only_queries_base() {
        let base = sample_dictionary();
        let user = book(&[("中华小吃", "zhong hua xiao chi")]);
        let lexicon = Lexicon::new(&base, Some(&user));
        let ids = lexicon.lookup_prefix(&exact("zhong hua"), 4);
        let texts: Vec<&str> = ids.iter().map(|&id| lexicon.text(id).unwrap()).collect();
        assert_eq!(texts, ["中华人民共和国"]);
    }

    #[test]
    fn text_and_key_dispatch_on_the_tag() {
        let base = sample_dictionary();
        let user = book(&[("豪的", "hao de")]);
        let lexicon = Lexicon::new(&base, Some(&user));
        assert_eq!(lexicon.text(0), Some("啊"));
        assert_eq!(lexicon.text(user_id(0)), Some("豪的"));
        assert_eq!(lexicon.key_of(user_id(0)), Some(syl("hao de")));
        assert_eq!(lexicon.text(user_id(9)), None);
        assert_eq!(Lexicon::new(&base, None).text(user_id(0)), None);
        assert_eq!(Lexicon::new(&base, None).key_of(user_id(0)), None);
    }

    #[test]
    fn find_matches_syllables_and_text_in_either_book() {
        let base = sample_dictionary();
        let user = book(&[("豪的", "hao de")]);
        let lexicon = Lexicon::new(&base, Some(&user));
        let haode = base.entries().find(|e| e.text == "好的").unwrap().id;
        assert_eq!(lexicon.find(&syl("hao de"), "好的"), Some(haode));
        assert_eq!(lexicon.find(&syl("hao de"), "豪的"), Some(user_id(0)));
        // 同字不同音、同音不同字、空键、超长键都找不到
        assert_eq!(lexicon.find(&syl("hao di"), "好的"), None);
        assert_eq!(lexicon.find(&syl("hao de"), "号的"), None);
        assert_eq!(lexicon.find(&[], "好的"), None);
        assert_eq!(lexicon.find(&[1; 9], "好的"), None);
    }

    #[test]
    fn find_user_only_reads_visible_user_book() {
        let base = sample_dictionary();
        let key = syl("hao de");
        let plain = Lexicon::new(&base, None);
        assert_eq!(plain.find_user(&key, "好的"), None);

        let user = book(&[("好的", "hao de")]);
        let lexicon = Lexicon::new(&base, Some(&user));
        assert_eq!(lexicon.find_user(&key, "好的"), Some(user_id(0)));
        assert_eq!(lexicon.find_user(&syl("hao di"), "好的"), None);
        assert_eq!(lexicon.find_user(&key, "豪的"), None);
        assert_eq!(lexicon.find_user(&[], "好的"), None);
        assert_eq!(lexicon.find_user(&[1; 9], "好的"), None);
    }

    #[test]
    fn domain_ids_use_bit29_and_never_look_like_user_ids() {
        assert!(is_domain(domain_id(0)) && !is_domain(0));
        assert_eq!(domain_id(0), 0x2000_0000);
        assert_eq!(domain_index(domain_id(5)), 5);
        assert!(!is_domain(user_id(5)), "user tag wins over domain tag");
        assert!(!is_user(domain_id(5)));
        assert!(!is_delta_user(domain_id(5)));
        // 两个标记位不同，同一个下标不会生成相同的 id
        assert_ne!(domain_id(5), user_id(5));
        assert_ne!(domain_id(5), user_id(DELTA_USER_TAG | 5));
    }

    #[test]
    fn new_and_with_domain_only_differ_by_the_domain_book() {
        let base = sample_dictionary();
        let domain = book(&[("蒿", "hao")]);
        let legacy = Lexicon::new(&base, None);
        assert!(legacy.domain.is_none());
        assert!(Lexicon::with_domain(&base, None, None).domain.is_none());
        assert!(
            Lexicon::with_domain(&base, Some(&domain), None)
                .domain
                .is_some()
        );
        let full = Lexicon::with_domain(&base, Some(&domain), None);
        assert_eq!(full.base.len(), legacy.base.len());
        // 旧构造与显式传 None 的领域词典逐位等价
        assert_eq!(
            full.lookup(&exact("hao"), 3),
            legacy.lookup(&exact("hao"), 3)
        );
        assert_eq!(
            full.lookup_prefix(&exact("hao"), 4),
            legacy.lookup_prefix(&exact("hao"), 4)
        );
    }

    #[test]
    fn lookup_appends_domain_words_only_into_remaining_slots() {
        let base = sample_dictionary();
        let domain = book(&[("蒿", "hao"), ("昊", "hao")]);
        let lexicon = Lexicon::with_domain(&base, Some(&domain), None);
        let domain_order: Vec<&str> = domain.entries().map(|e| e.text).collect();
        assert_eq!(domain_order.len(), 2);

        let base_texts: Vec<&str> = Lexicon::new(&base, None)
            .lookup(&exact("hao"), usize::MAX)
            .into_iter()
            .map(|id| base.text(id).unwrap())
            .collect();
        assert_eq!(base_texts, ["好", "号", "豪", "浩", "耗"]);

        // 不限槽位：base 全部在前，领域词按 (logp 降序, id 升序) 追加在后
        let ids = lexicon.lookup(&exact("hao"), usize::MAX);
        let texts: Vec<&str> = ids.iter().map(|&id| lexicon.text(id).unwrap()).collect();
        assert_eq!(&texts[..base_texts.len()], &base_texts[..]);
        assert_eq!(&texts[base_texts.len()..], &domain_order[..]);
        assert!(ids[..base_texts.len()].iter().all(|&id| !is_domain(id)));
        assert!(ids[base_texts.len()..].iter().all(|&id| is_domain(id)));
        assert_eq!(ids[base_texts.len()], domain_id(0));

        // 槽位刚好用完时，领域词一个也进不来
        let no_room = lexicon.lookup(&exact("hao"), base_texts.len());
        assert_eq!(no_room.len(), base_texts.len());
        assert!(no_room.iter().all(|&id| !is_domain(id)));

        // 只剩一个槽位：只补领域词里的第一个
        let one_room = lexicon.lookup(&exact("hao"), base_texts.len() + 1);
        assert_eq!(one_room.len(), base_texts.len() + 1);
        assert_eq!(one_room.last(), Some(&domain_id(0)));

        // 每格只取 base_limit 个词：base 自己就占满时与无领域词典完全一致
        let plain = Lexicon::new(&base, None);
        assert_eq!(
            lexicon.lookup(&exact("hao"), 3),
            plain.lookup(&exact("hao"), 3)
        );
    }

    #[test]
    fn lookup_drops_domain_words_that_base_already_has() {
        let base = sample_dictionary();
        // 单个词条的领域词典 logp 是 0.0，比 base 的一元都高；文本撞车仍要被丢掉
        let domain = book(&[("耗", "hao"), ("蒿", "hao")]);
        let lexicon = Lexicon::with_domain(&base, Some(&domain), None);
        let ids = lexicon.lookup(&exact("hao"), usize::MAX);
        let texts: Vec<&str> = ids.iter().map(|&id| lexicon.text(id).unwrap()).collect();
        assert_eq!(texts, ["好", "号", "豪", "浩", "耗", "蒿"]);
        // 撞车的 耗 只剩 base 那一个；蒿 在 base 里没有同形词，以领域 id 追加在后
        let hao_domain: Vec<WordId> = ids.iter().copied().filter(|&id| is_domain(id)).collect();
        assert_eq!(hao_domain.len(), 1, "{ids:?}");
        assert_eq!(lexicon.text(hao_domain[0]), Some("蒿"));

        // 领域词典里与 base 撞车的词即使排第一也不出现
        let only_dup = book(&[("耗", "hao")]);
        let lexicon = Lexicon::with_domain(&base, Some(&only_dup), None);
        let ids = lexicon.lookup(&exact("hao"), usize::MAX);
        assert!(ids.iter().all(|&id| !is_domain(id)), "{ids:?}");
    }

    #[test]
    fn lookup_keeps_nothing_when_base_limit_is_zero() {
        let base = sample_dictionary();
        let domain = book(&[("蒿", "hao")]);
        let lexicon = Lexicon::with_domain(&base, Some(&domain), None);
        // base_limit 是整条结果的槽位上限：0 时领域词也没有位置
        assert_eq!(lexicon.lookup(&exact("hao"), 0), []);
    }

    #[test]
    fn all_hits_before_ranking_match_sorted_lookup_with_overlaps() {
        let base = sample_dictionary();
        let domain = book(&[("好", "hao"), ("昊", "hao")]);
        let user = book(&[("豪", "hao")]);
        let lexicon = Lexicon::with_domain(&base, Some(&domain), Some(&user));
        for reading in ["hao", "ni", "hao de"] {
            let key = exact(reading);
            let mut expected = lexicon.lookup(&key, usize::MAX);
            let mut actual = lexicon.unranked_hits(&key);
            expected.sort_unstable();
            actual.sort_unstable();
            assert_eq!(actual, expected);
        }
    }

    #[test]
    fn lookup_orders_base_then_domain_then_user() {
        let base = sample_dictionary();
        let domain = book(&[("昊", "hao")]);
        let user = book(&[("豪的", "hao de"), ("昊昊", "hao hao")]);
        let lexicon = Lexicon::with_domain(&base, Some(&domain), Some(&user));
        let ids = lexicon.lookup(&exact("hao"), usize::MAX);
        let base_count = ids
            .iter()
            .filter(|&&id| !is_user(id) && !is_domain(id))
            .count();
        let domain_count = ids.iter().filter(|&&id| is_domain(id)).count();
        assert_eq!(base_count, 5);
        assert_eq!(domain_count, 1);
        assert_eq!(ids[base_count], domain_id(0));
        // 用户词只匹配 "hao" 的没有（"豪的"/"昊昊" 键更长），所以尾部没有用户词
        assert_eq!(ids.len(), 6, "{ids:?}");
        assert!(
            lexicon
                .lookup(&exact("hao"), 2)
                .iter()
                .all(|&id| !is_user(id))
        );
    }

    #[test]
    fn text_key_and_logp_dispatch_to_the_domain_book() {
        let base = sample_dictionary();
        let domain = book(&[("渊海子平", "yuan hai zi ping")]);
        let lexicon = Lexicon::with_domain(&base, Some(&domain), None);
        let id = domain_id(0);
        assert_eq!(lexicon.text(id), Some("渊海子平"));
        assert_eq!(lexicon.key_of(id), Some(syl("yuan hai zi ping")));
        assert_eq!(lexicon.logp(id), domain.logp(0));
        assert!(lexicon.logp(id).is_some());
        // base 词仍走 base
        let base_id = base.entries().find(|e| e.text == "好").unwrap().id;
        assert_eq!(lexicon.text(base_id), Some("好"));
        assert_eq!(lexicon.logp(base_id), base.logp(base_id));

        // 越界与缺失的领域词典都返回 None，不回退到 base
        assert_eq!(lexicon.text(domain_id(7)), None);
        assert_eq!(lexicon.key_of(domain_id(7)), None);
        assert_eq!(lexicon.logp(domain_id(7)), None);
        let plain = Lexicon::new(&base, None);
        assert_eq!(plain.text(id), None);
        assert_eq!(plain.key_of(id), None);
        assert_eq!(plain.logp(id), None);
    }

    #[test]
    fn user_words_have_no_static_unigram_logp() {
        let base = sample_dictionary();
        let user = book(&[("豪的", "hao de")]);
        let lexicon = Lexicon::with_domain(&base, None, Some(&user));
        assert_eq!(lexicon.logp(user_id(0)), None);
    }

    #[test]
    fn find_domain_only_searches_the_domain_book() {
        let base = sample_dictionary();
        let domain = book(&[("渊海子平", "yuan hai zi ping")]);
        let lexicon = Lexicon::with_domain(&base, Some(&domain), None);
        assert_eq!(
            lexicon.find_domain(&exact("yuan hai zi ping"), "渊海子平"),
            Some(domain_id(0))
        );
        // 音不对、字不对都不命中，也不回退到 base
        assert_eq!(
            lexicon.find_domain(&exact("yuan hai zi ping"), "渊海子"),
            None
        );
        assert_eq!(
            lexicon.find_domain(&exact("yuan hai zi ping"), "袁海子坪"),
            None
        );
        assert_eq!(lexicon.find_domain(&exact("yuan hai"), "渊海子平"), None);
        let base_only = base.entries().find(|e| e.text == "好的").unwrap().id;
        assert_eq!(base.text(base_only), Some("好的"));
        assert_eq!(lexicon.find_domain(&exact("hao de"), "好的"), None);
        // 没有领域词典时恒为 None
        assert_eq!(
            Lexicon::new(&base, None).find_domain(&exact("yuan hai zi ping"), "渊海子平"),
            None
        );
    }

    #[test]
    fn find_prefers_base_then_domain_then_user() {
        let base = sample_dictionary();
        let domain = book(&[("好的", "hao de"), ("豪的", "hao de")]);
        let user = book(&[("豪的", "hao de")]);
        let lexicon = Lexicon::with_domain(&base, Some(&domain), Some(&user));
        let haode = base.entries().find(|e| e.text == "好的").unwrap().id;
        // base 与领域词典同形，取 base
        assert_eq!(lexicon.find(&syl("hao de"), "好的"), Some(haode));
        // 领域词典优先于用户词典
        let domain_haode = lexicon.find(&syl("hao de"), "豪的");
        assert!(domain_haode.is_some_and(is_domain), "{domain_haode:?}");
        assert_eq!(lexicon.find_user(&syl("hao de"), "豪的"), Some(user_id(0)));
        // 边界与 base/user 一致
        assert_eq!(lexicon.find(&[], "好的"), None);
        assert_eq!(lexicon.find(&[1; MAX_SYLLABLES + 1], "好的"), None);
        assert_eq!(lexicon.find(&syl("hao de"), "没有这个词"), None);
    }
}
