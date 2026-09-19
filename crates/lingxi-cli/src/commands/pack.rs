//! `lingxi pack`：TSV → .lx，构建 id 取 TSV 内容的 FNV-1a。真正的 lx-build 在计划 2。
use std::path::Path;

use lingxi_dict::Dictionary;

use super::CommandResult;

pub fn run(tsv: &Path, out: &Path) -> CommandResult {
    let src = std::fs::read_to_string(tsv)?;
    let dict = Dictionary::parse_tsv(&src)?;
    let build_id = fnv1a(src.as_bytes());
    dict.save(out, build_id)?;
    println!(
        "wrote {} entries ({} keys) to {} with build id {build_id:#018x}",
        dict.len(),
        dict.key_count(),
        out.display()
    );
    Ok(())
}

pub fn fnv1a(bytes: &[u8]) -> u64 {
    let mut hash: u64 = 0xcbf2_9ce4_8422_2325;
    for &byte in bytes {
        hash ^= u64::from(byte);
        hash = hash.wrapping_mul(0x0100_0000_01b3);
    }
    hash
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fnv1a_matches_reference_vectors() {
        assert_eq!(fnv1a(b""), 0xcbf2_9ce4_8422_2325);
        assert_eq!(fnv1a(b"a"), 0xaf63_dc4c_8601_ec8c);
    }

    #[test]
    fn pack_rejects_bad_tsv() {
        let dir = tempfile::tempdir().unwrap();
        let tsv = dir.path().join("bad.tsv");
        std::fs::write(&tsv, "你\tzzz\n").unwrap();
        assert!(run(&tsv, &dir.path().join("out.lx")).is_err());
    }
}
