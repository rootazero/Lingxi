//! Dictionaries for the unit tests that need a working native engine.
//!
//! The tests check host behavior, not dictionary quality, so by default they run on a few invented
//! rows. Set `LINGXI_REQUIRE_REAL_RESOURCES=1` to run them on `core/data/out` instead; a missing
//! file is then a failure.
use crate::ResourcePaths;
use dict::Dictionary;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

/// text, pinyin, relative weight
const BASE: &str = "\
你\tni\t9000
妮\tni\t300
泥\tni\t200
好\thao\t8000
号\thao\t2000
你好\tni hao\t9500
拟好\tni hao\t100
里\tli\t6000
理\tli\t3000
力\tli\t2000
为\twei\t5000
偎\twei\t50
以\tyi\t5000
倚\tyi\t50
在\tzai\t8000
我\two\t9500
怀\thuai\t800
怀里\thuai li\t400
";
const DOMAIN: &str = "灵犀\tling xi\t100\n";
const ENGLISH: &str = "\
# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories
hello\thello\t-\trank-fallback\tesdb\tesdb-60
";
const EMOJI: &str = "# lingxi-emoji-resource-v1 word emoji\n你好\t👋\n";
const EMOJI_SEARCH: &str = "\
# lingxi-emoji-search-resource-v1 id category zh en aliases text
1f44b\temoji\t你好|挥手\thello|wave\t\t👋
";
const LEVELS: &str = include_str!("../../../core/data/levels/levels-en.tsv");

pub(crate) fn resources() -> ResourcePaths {
    let root = if std::env::var_os("LINGXI_REQUIRE_REAL_RESOURCES").is_some() {
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../..")
    } else {
        invented_root().to_owned()
    };
    ResourcePaths::resolve_development(&root).unwrap()
}

/// Lives beside the test executable, so it is reused between runs and removed with the build.
fn invented_root() -> &'static Path {
    static ROOT: OnceLock<PathBuf> = OnceLock::new();
    ROOT.get_or_init(|| {
        let root = std::env::current_exe()
            .unwrap()
            .with_file_name("lingxi-test-dictionaries");
        let out = root.join("core/data/out");
        let levels = root.join("core/data/levels");
        fs::create_dir_all(&out).unwrap();
        fs::create_dir_all(&levels).unwrap();
        for (name, rows) in [("base.lx", BASE), ("domain.lx", DOMAIN)] {
            Dictionary::parse_tsv(rows)
                .unwrap()
                .save(&out.join(name), 1)
                .unwrap();
        }
        for (path, text) in [
            (out.join("english-words.tsv"), ENGLISH),
            (out.join("emoji-annotations.tsv"), EMOJI),
            (out.join("emoji-search.tsv"), EMOJI_SEARCH),
            (out.join("levels-en.tsv"), LEVELS),
            (levels.join("levels-en.tsv"), LEVELS),
        ] {
            fs::write(path, text).unwrap();
        }
        root
    })
}
