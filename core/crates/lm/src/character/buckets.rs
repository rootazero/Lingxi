use format::Table;
use format::le::U32;

use crate::error::Error;
use crate::record::CharStart;

const BUCKET_SHIFT: u32 = 4;
const BUCKET_COUNT: usize = (char::MAX as usize >> BUCKET_SHIFT) + 1;

pub fn build(start: &[(u32, f32)]) -> Result<Vec<U32>, Error> {
    let mut offsets = Vec::with_capacity(BUCKET_COUNT + 1);
    let mut cursor = 0usize;
    for bucket in 0..=BUCKET_COUNT {
        let boundary = (bucket as u32) << BUCKET_SHIFT;
        while start.get(cursor).is_some_and(|row| row.0 < boundary) {
            cursor += 1;
        }
        offsets.push(U32::new(u32::try_from(cursor).map_err(|_| {
            Error::BadRow {
                row: cursor,
                msg: "too many character starts".into(),
            }
        })?));
    }
    Ok(offsets)
}

pub fn range(offsets: &Table<U32>, codepoint: u32) -> Option<(usize, usize)> {
    let bucket = (codepoint >> BUCKET_SHIFT) as usize;
    let start = offsets.get(bucket)?.get() as usize;
    let end = offsets.get(bucket + 1)?.get() as usize;
    Some((start, end))
}

pub fn validate(offsets: &Table<U32>, rows: &[CharStart]) -> bool {
    offsets.len() == BUCKET_COUNT + 1
        && offsets
            .windows(2)
            .all(|row| row[0].get() <= row[1].get() && row[1].get() as usize <= rows.len())
        && offsets.windows(2).enumerate().all(|(bucket, row)| {
            rows.get(row[0].get() as usize..row[1].get() as usize)
                .is_some_and(|slice| {
                    slice
                        .iter()
                        .all(|record| (record.codepoint.get() >> BUCKET_SHIFT) as usize == bucket)
                })
        })
        && rows.iter().enumerate().all(|(index, record)| {
            range(offsets, record.codepoint.get())
                .is_some_and(|(start, end)| start <= index && index < end)
        })
}
