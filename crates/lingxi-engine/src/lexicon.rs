//! base 与用户词只读视图的统一查询入口（spec §7.5）。用户词本地下标的次高位区分
//! 打包快照与增量索引；引擎只负责包装和分派 id。
use lingxi_dict::{Dictionary, MAX_SYLLABLES, WordId};
use lingxi_pinyin::SyllableSpec;

/// 用户词 id 的高位标记。
pub const USER_WORD_TAG: u32 = 0x8000_0000;
/// 用户词本地下标中的增量层标记。
pub const DELTA_USER_TAG: u32 = 0x4000_0000;

/// 学习层提供的当前可见用户词视图。本地 id 不带 `USER_WORD_TAG`；快照下标小于
/// `DELTA_USER_TAG`，增量下标加上 `DELTA_USER_TAG`。调用者统一包装 user 高位。
///
/// 合成非空时，可见性与已发布 id 的文本/规范键必须保持稳定；隐藏、删除、槽复用或
/// 合并使旧 id 失效时，提供方须推进 learner epoch，让引擎在合成清空后重解析上下文。
pub trait UserLexicon {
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

/// base 与统一用户词视图。
#[derive(Clone, Copy)]
pub struct Lexicon<'a> {
    pub base: &'a Dictionary,
    pub user: Option<&'a dyn UserLexicon>,
}

impl<'a> Lexicon<'a> {
    pub fn new(base: &'a Dictionary, user: Option<&'a dyn UserLexicon>) -> Lexicon<'a> {
        Lexicon { base, user }
    }

    /// base 部分按 (一元降序, id 升序) 取前 `base_limit`（每格取词数，spec §7.2），user 部分全部
    /// 追加、不参与截断。前缀候选传 `usize::MAX`。`base_limit == 0` 时 base 部分为空、只剩用户词；
    /// 引擎不会传 0（`span_candidates` / `abbrev_span_candidates` 经 `EngineConfig::set` 拒绝 0）。
    pub fn lookup(&self, specs: &[SyllableSpec], base_limit: usize) -> Vec<WordId> {
        let mut base: Vec<(WordId, f32)> = self
            .base
            .lookup(specs)
            .into_iter()
            .filter_map(|id| self.base.logp(id).map(|logp| (id, logp)))
            .collect();
        base.sort_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(&b.0)));
        base.truncate(base_limit);
        let mut out: Vec<WordId> = base.into_iter().map(|(id, _)| id).collect();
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

    /// 词补全只查 base（v1，spec §7.3）。
    pub fn lookup_prefix(&self, specs: &[SyllableSpec], limit: usize) -> Vec<WordId> {
        self.base.lookup_prefix(specs, limit)
    }

    pub fn text(&self, id: WordId) -> Option<&'a str> {
        if is_user(id) {
            self.user?.text(user_index(id))
        } else {
            self.base.text(id)
        }
    }

    /// 规范音节键（按 id 高位分派到对应词典的 `key_of`）。
    pub fn key_of(&self, id: WordId) -> Option<Vec<u16>> {
        if is_user(id) {
            self.user?.key_of(user_index(id))
        } else {
            self.base.key_of(id)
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
        in_base.or_else(|| self.find_user(syllables, text))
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
    use lingxi_dict::Entry;
    use lingxi_pinyin::{prefix_range, syllable_id};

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
}
