use format::Table;
use format::le::U32;

use crate::record::{CharPair, CharTriple};

pub fn validate_offsets(
    triples: &Table<CharTriple>,
    pairs: &Table<CharPair>,
    offsets: &Table<U32>,
) -> bool {
    offsets.len() == pairs.len() * 2
        && pairs.iter().enumerate().all(|(index, pair)| {
            let (Some(start), Some(end)) = (offsets.get(index * 2), offsets.get(index * 2 + 1))
            else {
                return false;
            };
            let (start, end) = (start.get() as usize, end.get() as usize);
            let pair_prefix = (pair.previous.get(), pair.next.get());
            start <= end
                && index
                    .checked_sub(1)
                    .and_then(|previous| offsets.get(previous * 2 + 1))
                    .is_none_or(|previous_end| previous_end.get() as usize <= start)
                && triples.get(start..end).is_some_and(|rows| {
                    rows.iter().all(|row| {
                        let key = row.key.get();
                        (key >> 42) as u32 == pair.previous.get()
                            && ((key >> 21) & 0x1f_ffff) as u32 == pair.next.get()
                    })
                })
                && (start == 0
                    || triples.get(start - 1).is_some_and(|row| {
                        let key = row.key.get();
                        ((key >> 42) as u32, ((key >> 21) & 0x1f_ffff) as u32) < pair_prefix
                    }))
                && (end == triples.len()
                    || triples.get(end).is_some_and(|row| {
                        let key = row.key.get();
                        ((key >> 42) as u32, ((key >> 21) & 0x1f_ffff) as u32) > pair_prefix
                    }))
        })
}
