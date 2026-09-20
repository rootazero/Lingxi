//! 流式 FNV-1a 64：构建 id 由输入文件与参数决定，同输入同参数同 id。
use std::io::Read;
use std::path::Path;

use crate::error::{Result, io_error};

pub struct Fnv1a(u64);

impl Default for Fnv1a {
    fn default() -> Self {
        Fnv1a::new()
    }
}

impl Fnv1a {
    pub fn new() -> Fnv1a {
        Fnv1a(0xcbf2_9ce4_8422_2325)
    }

    pub fn update(&mut self, bytes: &[u8]) {
        for &byte in bytes {
            self.0 ^= u64::from(byte);
            self.0 = self.0.wrapping_mul(0x0100_0000_01b3);
        }
    }

    pub fn finish(&self) -> u64 {
        self.0
    }
}

/// 流式读文件累进 `hasher`，避免把大语料一次性读进内存。
pub fn hash_file(path: &Path, hasher: &mut Fnv1a) -> Result<()> {
    let mut file = std::fs::File::open(path).map_err(|e| io_error(path, e))?;
    let mut buf = vec![0u8; 1 << 20];
    loop {
        let n = file.read(&mut buf).map_err(|e| io_error(path, e))?;
        if n == 0 {
            return Ok(());
        }
        hasher.update(&buf[..n]);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn matches_reference_vectors_incrementally() {
        let mut h = Fnv1a::new();
        assert_eq!(h.finish(), 0xcbf2_9ce4_8422_2325);
        h.update(b"a");
        assert_eq!(h.finish(), 0xaf63_dc4c_8601_ec8c);
        let mut split = Fnv1a::new();
        split.update(b"foo");
        split.update(b"bar");
        let mut whole = Fnv1a::new();
        whole.update(b"foobar");
        assert_eq!(split.finish(), whole.finish());
    }

    #[test]
    fn hashes_files() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("f");
        std::fs::write(&path, b"a").unwrap();
        let mut h = Fnv1a::new();
        hash_file(&path, &mut h).unwrap();
        assert_eq!(h.finish(), 0xaf63_dc4c_8601_ec8c);
        assert!(hash_file(&dir.path().join("missing"), &mut h).is_err());
    }
}
