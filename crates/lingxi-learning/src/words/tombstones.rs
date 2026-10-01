//! 快照词 id 只在当前快照内有效；位图按局部 id 标记隐藏词。

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(super) struct Tombstones {
    bits: Vec<u64>,
    len: usize,
}

impl Tombstones {
    pub(super) fn with_capacity(ids: usize) -> Self {
        Self {
            bits: vec![0; ids.div_ceil(64)],
            len: 0,
        }
    }

    pub(super) fn insert(&mut self, id: u32) -> bool {
        let index = id as usize / 64;
        if index >= self.bits.len() {
            self.bits.resize(index + 1, 0);
        }
        let mask = 1_u64 << (id % 64);
        let fresh = self.bits[index] & mask == 0;
        if fresh {
            self.bits[index] |= mask;
            self.len += 1;
        }
        fresh
    }

    pub(super) fn contains(&self, id: &u32) -> bool {
        self.bits
            .get(*id as usize / 64)
            .is_some_and(|word| word & (1_u64 << (*id % 64)) != 0)
    }

    #[cfg(test)]
    pub(super) fn len(&self) -> usize {
        self.len
    }

    pub(super) fn is_empty(&self) -> bool {
        self.len == 0
    }

    #[cfg(test)]
    pub(super) fn clear(&mut self) {
        self.bits.fill(0);
        self.len = 0;
    }

    #[cfg(test)]
    pub(super) fn storage_bytes(&self) -> usize {
        self.bits.capacity() * std::mem::size_of::<u64>()
    }
}
