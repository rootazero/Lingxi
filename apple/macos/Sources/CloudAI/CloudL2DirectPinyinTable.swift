import Foundation

// Cloud L2 Direct 拼音静态表（Task 1）。
//
//  - 与 Rust `core/crates/pinyin/src/syllable.rs::SYLLABLES` 1:1（414 条；ü 写 v：lv / nve / lve）。
//  - 运行时不读 Rust 源；本表由本文件内静态数组提供，CI 时刻与 Rust 表头尾/索引一致。
//  - 0 基索引；id = `UInt16` 范围 `0..<414`，越界返回 nil。
//  - 不暴露 `(text, id)` 元组；只暴露 `entries: [String]` 数组本身，便于 Swift 严格下标访问。
//  - L2 Direct 服务端只能传「规范无调拼音」；本表负责把规范字符串映射为内部 `UInt16`，
//    任何越界/非法读音由 ``CloudL2DirectCodec`` 端到端拒绝。

public enum CloudL2DirectPinyinTable {

    /// 与 Rust `core/crates/pinyin/src/syllable.rs::SYLLABLES` 同步；运行时不读 Rust 源；0 基 id。
    static let raw: [String] = [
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
    ]

    /// 与 Rust `core/crates/pinyin/src/syllable.rs::SYLLABLES` 同步；运行时不读 Rust 源；0 基 id。
    public static let entries: [String] = raw

    /// 规范无调拼音 → 0 基 id；非法/未知/空返回 nil。
    public static func id(forCanonical text: String) -> UInt16? {
        guard !text.isEmpty else { return nil }
        // Rust 表按字典序升序排列；`String` 字典序与 `&str` 一致，可直接二分。
        // 用 `firstIndex(of:)` 是 O(n)，但 414 项内可接受；语义稳定且不依赖 Locale。
        guard let index = raw.firstIndex(of: text) else { return nil }
        let value = UInt16(index)
        // firstIndex(of:) 一定落在 0..<414；显式越界检查只用于防御编译器优化。
        return value < UInt16(raw.count) ? value : nil
    }

    /// 0 基 id → 规范无调拼音；越界返回 nil。
    public static func text(forID id: UInt16) -> String? {
        let index = Int(id)
        return raw.indices.contains(index) ? raw[index] : nil
    }
}
