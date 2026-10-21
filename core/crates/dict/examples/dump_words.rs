//! 一次性诊断工具（不入库）：把 .lx 里的所有词条文本逐行打印出来，用于校验词库层级嵌套关系。
//! 用法：cargo run --release -p dict --example dump_words -- data/out/seed.lx > /tmp/seed-words.txt

use std::path::PathBuf;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let path: PathBuf = std::env::args()
        .nth(1)
        .ok_or("usage: dump_words <file.lx>")?
        .into();
    let dict = dict::Dictionary::open(&path)?;
    let mut out = String::new();
    for entry in dict.entries() {
        out.push_str(entry.text);
        out.push('\n');
    }
    print!("{out}");
    Ok(())
}
