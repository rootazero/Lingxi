//! 拼音加加双拼。翘舌声母在 `v` / `u` / `i`（zh / ch / sh），`ing` 在 `q`，`üe` / `ue` /
//! `uai` 同在 `x`。
//!
//! # 映射来源与许可
//!
//! 本表是按公开发布的键位说明**独立重写的功能事实表**，未复制任何 GPL 实现、码表文件或
//! 注释。许可记录见 `core/assets/licenses/shuangpin/SOURCE.md`。核验来源：
//!
//! - Rime `double_pinyin_pyjj.schema.yaml`（佛振，GPL-3.0-or-later，仅作功能事实交叉核对）：
//!   `zh→V`、`ch→U`、`sh→I`、`ao→D`、`[iu]a→B`、`uan→C`、`iang|uang→H`、`ian→J`、
//!   `iao→K`、`in→L`、`ie→M`、`iu→N`、`uo→O`、`ou→P`、`er|ing→Q`、`en→R`、`ai→S`、
//!   `eng→T`、`ui|v→V`、`ei→W`、`[uv]e|uai→X`、`i?ong→Y`、`un→Z`；
//!   零声母 `^([ae])(.*)$ → $1$1$2`（双写首字母），另有 `^o(.*)$ → $1`（`o` 前缀兼容）。
//! - fcitx5 `libime` 的 pyjj 表与 <https://github.com/fcitx/fcitx5-table-other> 中
//!   「拼音加加」描述一致；
//! - `/Volumes/TBU4/Github/qingjian`（GPL-3.0-or-later，仅作功能事实交叉核对，未复制）
//!   的加加表与本表逐键一致。
//!
//! 与 InputKing 图的冲突（如实记录）：<https://inputking.com/chinese/document.php> 的
//! 「双拼 (拼音加加方案1)」表与同页「中文之星」表完全相同（`q = er/ing`、`w = ei`、
//! `r = en`、`u = ch`、`i = sh`、`v = zh/ui/ü`、`x = uai/ue`、`z = un`），与本表不同。
//! 「方案1」只是加加的若干候选键位之一，且该页两表重复更像是录入错误；本表取 Rime /
//! libime / 青简三方一致的那一版。
//!
//! 反直觉但三方一致的两处：`en` 写作 `er`（`r` 键对应的韵母是 `en`，零声母据此双写为
//! `e`+`r`），`er` 写作 `eq`（`q` 键是 `er|ing`，零声母双写成 `e`+`q`）——从零声母规则
//! `^([ae])(.*)$ → $1$1$2` 可推导，不是笔误。
use super::scheme::Scheme;

pub static JIAJIA: Scheme = Scheme {
    name: "jiajia",
    initial_keys: &[(b'v', "zh"), (b'u', "ch"), (b'i', "sh")],
    final_keys: &[
        (b'a', &["a"]),
        (b'b', &["ia", "ua"]),
        (b'c', &["uan"]),
        (b'd', &["ao"]),
        (b'e', &["e"]),
        (b'f', &["an"]),
        (b'g', &["ang"]),
        (b'h', &["iang", "uang"]),
        (b'i', &["i"]),
        (b'j', &["ian"]),
        (b'k', &["iao"]),
        (b'l', &["in"]),
        (b'm', &["ie"]),
        (b'n', &["iu"]),
        (b'o', &["uo", "o"]),
        (b'p', &["ou"]),
        (b'q', &["er", "ing"]),
        (b'r', &["en"]),
        (b's', &["ai"]),
        (b't', &["eng"]),
        (b'u', &["u"]),
        (b'v', &["ui", "v"]),
        (b'w', &["ei"]),
        (b'x', &["ve", "ue", "uai"]),
        (b'y', &["iong", "ong"]),
        (b'z', &["un"]),
    ],
    extra_keys: &[],
    zero_initial: &[
        // 加加主写法：双写首个字母（`en` / `er` 见模块文档）。
        (*b"aa", "a"),
        (*b"as", "ai"),
        (*b"af", "an"),
        (*b"ag", "ang"),
        (*b"ad", "ao"),
        (*b"ee", "e"),
        (*b"ew", "ei"),
        (*b"er", "en"),
        (*b"et", "eng"),
        (*b"eq", "er"),
        (*b"oo", "o"),
        (*b"op", "ou"),
        // `o` 前缀兼容写法（Rime `^o(.*)$ → $1`）。
        (*b"oa", "a"),
        (*b"os", "ai"),
        (*b"of", "an"),
        (*b"og", "ang"),
        (*b"od", "ao"),
        (*b"oe", "e"),
        (*b"ow", "ei"),
        (*b"or", "en"),
        (*b"ot", "eng"),
        (*b"oq", "er"),
        (*b"ou", "ou"),
    ],
};

#[cfg(test)]
mod tests {
    use super::JIAJIA;
    use crate::syllable::syllable;

    fn decode(pair: &str) -> Option<&'static str> {
        let bytes = pair.as_bytes();
        JIAJIA.decode_pair(bytes[0], bytes[1]).and_then(syllable)
    }

    #[test]
    fn keymap_matches_published_table() {
        assert_eq!(JIAJIA.initial_for(b'v'), Some("zh"));
        assert_eq!(JIAJIA.initial_for(b'u'), Some("ch"));
        assert_eq!(JIAJIA.initial_for(b'i'), Some("sh"));
        assert_eq!(JIAJIA.finals_for(b'q'), &["er", "ing"]);
        assert_eq!(JIAJIA.finals_for(b'x'), &["ve", "ue", "uai"]);
        assert_eq!(JIAJIA.finals_for(b'v'), &["ui", "v"]);
        assert!(!JIAJIA.uses_semicolon());
    }

    /// 区分性：`u` / `i` / `v` 既是声母键又是韵母键，零声母靠双写 / `o` 前缀区分。
    #[test]
    fn decodes_distinctive_pairs() {
        let cases = [
            ("va", "zha"),  // v = zh
            ("ua", "cha"),  // u = ch（不是零声母 u）
            ("ia", "sha"),  // i = sh
            ("mq", "ming"), // ing 在 q
            ("yq", "ying"),
            ("ln", "liu"),
            ("uc", "chuan"),
            ("ih", "shuang"), // h = iang/uang，shiang 不成立 → shuang
            ("vz", "zhun"),
            ("vv", "zhui"), // v = ui
            ("jx", "jue"),  // üe / ue 在 x
            ("lx", "lve"),
            ("vx", "zhuai"), // x = uai
            ("jj", "jian"),
            ("nv", "nv"), // ü 在 v
        ];
        for (keys, expected) in cases {
            assert_eq!(decode(keys), Some(expected), "{keys}");
        }

        let zero = [
            ("aa", "a"),
            ("as", "ai"),
            ("af", "an"),
            ("ag", "ang"),
            ("ad", "ao"),
            ("ee", "e"),
            ("ew", "ei"),
            ("er", "en"), // 加加 en = er（见模块文档）
            ("et", "eng"),
            ("eq", "er"), // 加加 er = eq
            ("oo", "o"),
            ("op", "ou"),
            ("oa", "a"),
            ("os", "ai"),
            ("of", "an"),
            ("og", "ang"),
            ("od", "ao"),
            ("oe", "e"),
            ("ow", "ei"),
            ("or", "en"),
            ("ot", "eng"),
            ("oq", "er"),
            ("ou", "ou"),
        ];
        for (keys, expected) in zero {
            assert_eq!(decode(keys), Some(expected), "{keys}");
        }
    }

    #[test]
    fn rejects_impossible_pairs() {
        assert_eq!(decode("cq"), None); // uan + ing
        assert_eq!(decode("ax"), None); // a + uai
        assert_eq!(JIAJIA.decode_pair(b'1', b'a'), None);
        assert_eq!(JIAJIA.decode_pair(b' ', b'a'), None);
        assert_eq!(JIAJIA.decode_pair(b'a', b';'), None);
    }
}
