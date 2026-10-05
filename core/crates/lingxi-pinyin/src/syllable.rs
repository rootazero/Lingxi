//! 无声调音节表：按字母序排列，下标即音节 id。字母序让同声母、同前缀的音节 id 连续，
//! 于是简拼「h」和半音节「ha」都能表示为一个 id 闭区间。
//! 含口语音节 biang、cei、den、fiao、kei、lo、nou、rua、tei、yo、zhei；ü 一律写 v（lv、nve）。

pub const SYLLABLE_COUNT: usize = 414;

pub const SYLLABLES: [&str; SYLLABLE_COUNT] = [
    "a", "ai", "an", "ang", "ao", "ba", "bai", "ban", "bang", "bao", "bei", "ben", "beng", "bi",
    "bian", "biang", "biao", "bie", "bin", "bing", "bo", "bu", "ca", "cai", "can", "cang", "cao",
    "ce", "cei", "cen", "ceng", "cha", "chai", "chan", "chang", "chao", "che", "chen", "cheng",
    "chi", "chong", "chou", "chu", "chua", "chuai", "chuan", "chuang", "chui", "chun", "chuo",
    "ci", "cong", "cou", "cu", "cuan", "cui", "cun", "cuo", "da", "dai", "dan", "dang", "dao",
    "de", "dei", "den", "deng", "di", "dia", "dian", "diao", "die", "ding", "diu", "dong", "dou",
    "du", "duan", "dui", "dun", "duo", "e", "ei", "en", "eng", "er", "fa", "fan", "fang", "fei",
    "fen", "feng", "fiao", "fo", "fou", "fu", "ga", "gai", "gan", "gang", "gao", "ge", "gei",
    "gen", "geng", "gong", "gou", "gu", "gua", "guai", "guan", "guang", "gui", "gun", "guo", "ha",
    "hai", "han", "hang", "hao", "he", "hei", "hen", "heng", "hong", "hou", "hu", "hua", "huai",
    "huan", "huang", "hui", "hun", "huo", "ji", "jia", "jian", "jiang", "jiao", "jie", "jin",
    "jing", "jiong", "jiu", "ju", "juan", "jue", "jun", "ka", "kai", "kan", "kang", "kao", "ke",
    "kei", "ken", "keng", "kong", "kou", "ku", "kua", "kuai", "kuan", "kuang", "kui", "kun", "kuo",
    "la", "lai", "lan", "lang", "lao", "le", "lei", "leng", "li", "lia", "lian", "liang", "liao",
    "lie", "lin", "ling", "liu", "lo", "long", "lou", "lu", "luan", "lun", "luo", "lv", "lve",
    "ma", "mai", "man", "mang", "mao", "me", "mei", "men", "meng", "mi", "mian", "miao", "mie",
    "min", "ming", "miu", "mo", "mou", "mu", "na", "nai", "nan", "nang", "nao", "ne", "nei", "nen",
    "neng", "ni", "nian", "niang", "niao", "nie", "nin", "ning", "niu", "nong", "nou", "nu",
    "nuan", "nuo", "nv", "nve", "o", "ou", "pa", "pai", "pan", "pang", "pao", "pei", "pen", "peng",
    "pi", "pian", "piao", "pie", "pin", "ping", "po", "pou", "pu", "qi", "qia", "qian", "qiang",
    "qiao", "qie", "qin", "qing", "qiong", "qiu", "qu", "quan", "que", "qun", "ran", "rang", "rao",
    "re", "ren", "reng", "ri", "rong", "rou", "ru", "rua", "ruan", "rui", "run", "ruo", "sa",
    "sai", "san", "sang", "sao", "se", "sen", "seng", "sha", "shai", "shan", "shang", "shao",
    "she", "shei", "shen", "sheng", "shi", "shou", "shu", "shua", "shuai", "shuan", "shuang",
    "shui", "shun", "shuo", "si", "song", "sou", "su", "suan", "sui", "sun", "suo", "ta", "tai",
    "tan", "tang", "tao", "te", "tei", "teng", "ti", "tian", "tiao", "tie", "ting", "tong", "tou",
    "tu", "tuan", "tui", "tun", "tuo", "wa", "wai", "wan", "wang", "wei", "wen", "weng", "wo",
    "wu", "xi", "xia", "xian", "xiang", "xiao", "xie", "xin", "xing", "xiong", "xiu", "xu", "xuan",
    "xue", "xun", "ya", "yan", "yang", "yao", "ye", "yi", "yin", "ying", "yo", "yong", "you", "yu",
    "yuan", "yue", "yun", "za", "zai", "zan", "zang", "zao", "ze", "zei", "zen", "zeng", "zha",
    "zhai", "zhan", "zhang", "zhao", "zhe", "zhei", "zhen", "zheng", "zhi", "zhong", "zhou", "zhu",
    "zhua", "zhuai", "zhuan", "zhuang", "zhui", "zhun", "zhuo", "zi", "zong", "zou", "zu", "zuan",
    "zui", "zun", "zuo",
];

/// 声母表；`y`、`w` 作为拼写声母计入，供简拼使用。
pub const INITIALS: [&str; 23] = [
    "b", "p", "m", "f", "d", "t", "n", "l", "g", "k", "h", "j", "q", "x", "zh", "ch", "sh", "r",
    "z", "c", "s", "y", "w",
];

/// `table_hash()` 的钉死值；`.lx` Header 的 `syllable_hash` 必须等于它。
pub const TABLE_HASH: u64 = 0x1409_9500_b496_da8d;

pub fn syllable_id(text: &str) -> Option<u16> {
    SYLLABLES
        .binary_search(&text)
        .ok()
        .map(|index| index as u16)
}

pub fn syllable(id: u16) -> Option<&'static str> {
    SYLLABLES.get(usize::from(id)).copied()
}

pub fn is_initial(text: &str) -> bool {
    INITIALS.contains(&text)
}

/// 以 `prefix` 开头的所有音节的 id 闭区间；没有则 None。
pub fn prefix_range(prefix: &str) -> Option<(u16, u16)> {
    if prefix.is_empty() {
        return None;
    }
    let lo = SYLLABLES.partition_point(|s| *s < prefix);
    let hi = SYLLABLES.partition_point(|s| *s < prefix || s.starts_with(prefix));
    (lo < hi).then(|| (lo as u16, (hi - 1) as u16))
}

/// 音节表的文本形式，每行一个，写进 `.lx` 的 `SYLL` 节给人看。
pub fn table_text() -> String {
    let mut out = String::with_capacity(SYLLABLE_COUNT * 5);
    for syllable in SYLLABLES {
        out.push_str(syllable);
        out.push('\n');
    }
    out
}

/// FNV-1a 64 位哈希，输入是 `table_text()` 的字节。
pub fn table_hash() -> u64 {
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for byte in table_text().bytes() {
        hash ^= u64::from(byte);
        hash = hash.wrapping_mul(0x0100_0000_01b3);
    }
    hash
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn table_is_sorted_and_unique() {
        assert_eq!(SYLLABLES.len(), SYLLABLE_COUNT);
        for pair in SYLLABLES.windows(2) {
            assert!(pair[0] < pair[1], "{} >= {}", pair[0], pair[1]);
        }
    }

    #[test]
    fn known_ids() {
        assert_eq!(syllable_id("a"), Some(0));
        assert_eq!(syllable_id("de"), Some(63));
        assert_eq!(syllable_id("hao"), Some(119));
        assert_eq!(syllable_id("ni"), Some(221));
        assert_eq!(syllable_id("zuo"), Some(413));
        assert_eq!(syllable_id("lve"), Some(192));
        assert_eq!(syllable_id("lue"), None);
        assert_eq!(syllable_id(""), None);
        assert_eq!(syllable(119), Some("hao"));
        assert_eq!(syllable(414), None);
    }

    #[test]
    fn prefix_ranges_are_contiguous() {
        assert_eq!(prefix_range("h"), Some((115, 133)));
        assert_eq!(prefix_range("ha"), Some((115, 119)));
        assert_eq!(prefix_range("hao"), Some((119, 119)));
        assert_eq!(prefix_range("zh"), Some((386, 405)));
        assert_eq!(prefix_range("z"), Some((377, 413)));
        assert_eq!(prefix_range("x"), Some((348, 361)));
        assert_eq!(prefix_range("xian"), Some((350, 351)));
        assert_eq!(prefix_range("i"), None);
        assert_eq!(prefix_range(""), None);
    }

    #[test]
    fn hash_is_pinned() {
        assert_eq!(table_hash(), TABLE_HASH);
        assert!(table_text().starts_with("a\nai\nan\n"));
        assert!(table_text().ends_with("zuo\n"));
    }

    #[test]
    fn initials() {
        assert!(is_initial("zh"));
        assert!(is_initial("w"));
        assert!(!is_initial("a"));
        assert!(!is_initial("i"));
        assert_eq!(INITIALS.len(), 23);
    }
}
