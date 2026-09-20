//! `report`：读回一个 .lx，打印 META、分节体积、词数、二元对数与某词的后继。
use std::path::Path;
use std::sync::Arc;

use lingxi_dict::Dictionary;
use lingxi_format::{Container, META_TAG};
use lingxi_lm::{LanguageModel, TAG_BOFF};

use crate::error::Result;

pub fn run(path: &Path, word: Option<&str>, top: usize) -> Result<()> {
    let container = Arc::new(Container::open(path)?);
    if let Some(meta) = container.section(META_TAG) {
        println!("{}", String::from_utf8_lossy(meta));
    }
    println!("sections:");
    for s in container.sections() {
        println!(
            "  {} {} bytes",
            String::from_utf8_lossy(&s.tag),
            s.len.get()
        );
    }
    let dict = Dictionary::from_container(Arc::clone(&container))?;
    println!("entries: {}, keys: {}", dict.len(), dict.key_count());
    if container.section(TAG_BOFF).is_none() {
        println!("no language model sections");
        return Ok(());
    }
    let model = LanguageModel::from_container(container)?;
    println!(
        "lm words: {}, pairs: {}",
        model.word_count(),
        model.pair_count()
    );
    if let Some(word) = word {
        print_successors(&dict, &model, word, top);
    }
    Ok(())
}

fn print_successors(dict: &Dictionary, model: &LanguageModel, word: &str, top: usize) {
    for entry in dict.entries().filter(|e| e.text == word) {
        println!("{word} (id {}, logp {:.3}):", entry.id, entry.logp);
        for (next, logp) in model.successors(Some(entry.id), top) {
            println!("  {} {:.3}", dict.text(next).unwrap_or("?"), logp);
        }
    }
}
