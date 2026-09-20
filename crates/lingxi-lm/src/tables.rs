//! 内存里的语言模型表：从行列表构建（排序、去重、量化）并写进 `.lx`。
use lingxi_format::Writer;
use lingxi_format::le::{U16, U32};
use lingxi_format::quant::encode_logp;

use crate::error::Error;
use crate::record::{Successor, TAG_BOFF, TAG_BSUC, TAG_SSUC};

pub struct LmTables {
    /// 长度 = 词数 + 1；`offsets[v]..offsets[v+1]` 是词 v 的后继段。
    pub offsets: Vec<U32>,
    pub successors: Vec<Successor>,
    /// 句首 `<s>` 的后继段，按 `next` 升序。
    pub start: Vec<Successor>,
}

impl LmTables {
    /// `rows[v]` 是词 v 的 `(next, logp)` 列表，顺序任意；同 `next` 重复取最大 logp。
    /// `start` 是 `<s>` 的后继。`next` 必须小于词数，logp 不能是 NaN。
    pub fn from_rows(
        rows: Vec<Vec<(u32, f32)>>,
        start: Vec<(u32, f32)>,
    ) -> Result<LmTables, Error> {
        let word_count = rows.len();
        let mut offsets = Vec::with_capacity(word_count + 1);
        let mut successors = Vec::new();
        offsets.push(U32::new(0));
        for (row_index, row) in rows.into_iter().enumerate() {
            successors.extend(encode_row(row, row_index, word_count)?);
            let end = u32::try_from(successors.len()).map_err(|_| Error::BadRow {
                row: row_index,
                msg: "more than u32::MAX successors".into(),
            })?;
            offsets.push(U32::new(end));
        }
        let start = encode_row(start, usize::MAX, word_count)?;
        Ok(LmTables {
            offsets,
            successors,
            start,
        })
    }

    pub fn word_count(&self) -> usize {
        self.offsets.len().saturating_sub(1)
    }

    pub fn write(&self, writer: &mut Writer) {
        writer
            .add_table(TAG_BOFF, &self.offsets)
            .add_table(TAG_BSUC, &self.successors)
            .add_table(TAG_SSUC, &self.start);
    }
}

/// 按 `next` 升序、同 `next` 按 logp 降序排好后去重，只留每个 `next` 的第一条。
fn encode_row(
    mut row: Vec<(u32, f32)>,
    row_index: usize,
    word_count: usize,
) -> Result<Vec<Successor>, Error> {
    for &(next, logp) in &row {
        if logp.is_nan() {
            return Err(Error::BadRow {
                row: row_index,
                msg: format!("logp for next {next} is NaN"),
            });
        }
        if next as usize >= word_count {
            return Err(Error::BadRow {
                row: row_index,
                msg: format!("next {next} is not below word count {word_count}"),
            });
        }
    }
    row.sort_by(|a, b| a.0.cmp(&b.0).then(b.1.total_cmp(&a.1)));
    row.dedup_by_key(|entry| entry.0);
    Ok(row
        .into_iter()
        .map(|(next, logp)| Successor {
            next: U32::new(next),
            logp_q: U16::new(encode_logp(logp)),
        })
        .collect())
}

#[cfg(test)]
mod tests {
    use super::*;
    use lingxi_format::quant::decode_logp;

    #[test]
    fn rows_are_sorted_by_next_and_quantised() {
        let tables = LmTables::from_rows(
            vec![vec![(2, -1.0), (0, -0.5)], vec![], vec![(1, -3.0)]],
            vec![(2, -0.25)],
        )
        .unwrap();
        assert_eq!(tables.word_count(), 3);
        let offsets: Vec<u32> = tables.offsets.iter().map(|o| o.get()).collect();
        assert_eq!(offsets, vec![0, 2, 2, 3]);
        let nexts: Vec<u32> = tables.successors.iter().map(|s| s.next.get()).collect();
        assert_eq!(nexts, vec![0, 2, 1]);
        assert!((decode_logp(tables.successors[0].logp_q.get()) + 0.5).abs() < 0.001);
        assert_eq!(tables.start.len(), 1);
        assert_eq!(tables.start[0].next.get(), 2);
    }

    #[test]
    fn duplicate_next_keeps_the_larger_logp() {
        let tables = LmTables::from_rows(vec![vec![(0, -4.0), (0, -1.0)]], vec![]).unwrap();
        assert_eq!(tables.successors.len(), 1);
        assert!((decode_logp(tables.successors[0].logp_q.get()) + 1.0).abs() < 0.001);
    }

    #[test]
    fn rejects_nan_and_next_out_of_range() {
        assert!(matches!(
            LmTables::from_rows(vec![vec![(0, f32::NAN)]], vec![]),
            Err(Error::BadRow { row: 0, .. })
        ));
        assert!(matches!(
            LmTables::from_rows(vec![vec![(7, -1.0)]], vec![]),
            Err(Error::BadRow { row: 0, .. })
        ));
        assert!(matches!(
            LmTables::from_rows(vec![vec![]], vec![(3, -1.0)]),
            Err(Error::BadRow {
                row: usize::MAX,
                ..
            })
        ));
    }
}
