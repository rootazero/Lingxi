use format::Table;
use format::le::U32;

use crate::error::Error;
use crate::record::CharPair;

fn pair_key(first: u32, second: u32) -> u64 {
    (u64::from(first) << 21) | u64::from(second)
}

fn hash_key(key: u64) -> u64 {
    let mut hash = key;
    hash ^= hash >> 33;
    hash = hash.wrapping_mul(0xff51afd7ed558ccd);
    hash ^= hash >> 33;
    hash = hash.wrapping_mul(0xc4ceb9fe1a85ec53);
    hash ^ (hash >> 33)
}

fn capacity(rows: usize) -> Result<usize, Error> {
    let target = rows
        .checked_mul(4)
        .and_then(|value| value.checked_add(2))
        .map(|value| value / 3)
        .ok_or(Error::BadRow {
            row: rows,
            msg: "too many character pairs".into(),
        })?;
    target.checked_next_power_of_two().ok_or(Error::BadRow {
        row: rows,
        msg: "too many character pairs".into(),
    })
}

pub fn build(pairs: &[(u32, u32, f32)]) -> Result<Vec<U32>, Error> {
    let capacity = capacity(pairs.len())?;
    let mut table = vec![U32::new(u32::MAX); capacity];
    for (index, pair) in pairs.iter().enumerate() {
        let mut slot = hash_key(pair_key(pair.0, pair.1)) as usize & (capacity - 1);
        while table[slot].get() != u32::MAX {
            slot = (slot + 1) & (capacity - 1);
        }
        table[slot] = U32::new(u32::try_from(index).map_err(|_| Error::BadRow {
            row: index,
            msg: "too many character pairs".into(),
        })?);
    }
    Ok(table)
}

pub fn lookup(
    table: &Table<U32>,
    pairs: &Table<CharPair>,
    previous: u32,
    next: u32,
) -> Option<usize> {
    let mask = table.len().checked_sub(1)?;
    let key = pair_key(previous, next);
    let mut slot = hash_key(key) as usize & mask;
    for _ in 0..table.len() {
        let row = table.get(slot)?.get();
        if row == u32::MAX {
            return None;
        }
        let index = row as usize;
        let pair = pairs.get(index)?;
        if (pair.previous.get(), pair.next.get()) == (previous, next) {
            return Some(index);
        }
        slot = (slot + 1) & mask;
    }
    None
}

pub fn validate(table: &Table<U32>, pairs: &Table<CharPair>) -> Result<bool, Error> {
    Ok(capacity(pairs.len())? == table.len()
        && table.iter().filter(|row| row.get() != u32::MAX).count() == pairs.len()
        && table
            .iter()
            .all(|row| row.get() == u32::MAX || (row.get() as usize) < pairs.len())
        && pairs.iter().enumerate().all(|(index, pair)| {
            lookup(table, pairs, pair.previous.get(), pair.next.get()) == Some(index)
        }))
}
