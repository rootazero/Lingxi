//! 只读语言模型：`Owned`（从表构建，测试与工具用）与 `Mapped`（mmap）同一套查询代码。
use std::sync::Arc;

use format::le::U32;
use format::quant::decode_logp;
use format::{Container, Table};

use crate::character::CharacterModel;
use crate::error::Error;
use crate::record::{Successor, TAG_BOFF, TAG_BSUC, TAG_SSUC};
use crate::tables::LmTables;

pub struct LanguageModel {
    offsets: Table<U32>,
    successors: Table<Successor>,
    start: Table<Successor>,
    character: Option<CharacterModel>,
}

impl LanguageModel {
    pub fn from_tables(tables: LmTables) -> LanguageModel {
        LanguageModel {
            offsets: Table::owned(tables.offsets),
            successors: Table::owned(tables.successors),
            start: Table::owned(tables.start),
            character: None,
        }
    }

    /// 校验三节存在、`BOFF` 非空且单调不减且末值等于 `BSUC` 长度。
    /// 不扫描 `BSUC` 段内是否有序：那会在打开时触碰整节；乱序只导致查不到，不会 panic。
    pub fn from_container(container: Arc<Container>) -> Result<LanguageModel, Error> {
        let model = LanguageModel {
            offsets: Table::mapped(Arc::clone(&container), TAG_BOFF)?,
            successors: Table::mapped(Arc::clone(&container), TAG_BSUC)?,
            start: Table::mapped(Arc::clone(&container), TAG_SSUC)?,
            character: CharacterModel::from_container(container)?,
        };
        model.validate_offsets()?;
        Ok(model)
    }

    fn validate_offsets(&self) -> Result<(), Error> {
        let len = self.successors.len();
        let mut previous = 0u32;
        if self.offsets.is_empty() {
            return Err(Error::EmptyOffsets);
        }
        for (index, offset) in self.offsets.iter().enumerate() {
            let value = offset.get();
            if value < previous || value as usize > len {
                return Err(Error::BadOffset { index, value, len });
            }
            previous = value;
        }
        if previous as usize != len {
            return Err(Error::BadOffset {
                index: self.offsets.len() - 1,
                value: previous,
                len,
            });
        }
        Ok(())
    }

    pub fn word_count(&self) -> usize {
        self.offsets.len().saturating_sub(1)
    }

    pub fn pair_count(&self) -> usize {
        self.successors.len()
    }

    /// 词 `prev` 的后继段；`prev` 越界返回空切片。
    fn row(&self, prev: u32) -> &[Successor] {
        let index = prev as usize;
        let start = self.offsets.get(index).map(|o| o.get() as usize);
        let end = self.offsets.get(index + 1).map(|o| o.get() as usize);
        match (start, end) {
            (Some(start), Some(end)) if start <= end => {
                self.successors.get(start..end).unwrap_or(&[])
            }
            _ => &[],
        }
    }

    pub fn bigram(&self, prev: u32, next: u32) -> Option<f32> {
        lookup(self.row(prev), next)
    }

    pub fn start_bigram(&self, next: u32) -> Option<f32> {
        lookup(&self.start, next)
    }

    pub fn character_start(&self, c: char) -> Option<f32> {
        self.character.as_ref()?.start_backoff(c)
    }

    pub fn character_pair(&self, previous: char, next: char) -> Option<f32> {
        self.character.as_ref()?.pair_backoff(previous, next)
    }

    pub fn character_triple(&self, first: char, second: char, third: char) -> Option<f32> {
        self.character
            .as_ref()?
            .triple_backoff(first, second, third)
    }

    pub fn character_transition(
        &self,
        previous: char,
        next: char,
        third: Option<char>,
        fixed: f32,
    ) -> Option<f32> {
        Some(
            self.character
                .as_ref()?
                .transition_backoff(previous, next, third, fixed),
        )
    }

    /// 返回按概率降序、同概率按 word id 升序的有界静态 successors。
    /// `prev = None` 查询句首行；调用方负责把 `limit` 解释为候选数量上限。
    /// 该接口不合并个人 n-gram，也不承担宿主侧的异步调度。
    pub fn successors(&self, prev: Option<u32>, limit: usize) -> Vec<(u32, f32)> {
        let row = match prev {
            Some(prev) => self.row(prev),
            None => &self.start,
        };
        let mut out: Vec<(u32, f32)> = row
            .iter()
            .map(|s| (s.next.get(), decode_logp(s.logp_q.get())))
            .collect();
        out.sort_by(|a, b| b.1.total_cmp(&a.1).then(a.0.cmp(&b.0)));
        out.truncate(limit);
        out
    }
}

fn lookup(row: &[Successor], next: u32) -> Option<f32> {
    let index = row.binary_search_by_key(&next, |s| s.next.get()).ok()?;
    row.get(index).map(|s| decode_logp(s.logp_q.get()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tables::LmTables;
    use format::le::{U16, U32};
    use format::{Container, Kind, Writer};

    fn tables() -> LmTables {
        // 词 0..3；0 → {1: -0.5, 2: -2.0}，1 → {}，2 → {0: -1.0}；<s> → {0: -0.3, 2: -1.5}
        LmTables::from_rows(
            vec![vec![(1, -0.5), (2, -2.0)], vec![], vec![(0, -1.0)]],
            vec![(0, -0.3), (2, -1.5)],
        )
        .unwrap()
    }

    fn container(kind: Kind, tables: &LmTables) -> Arc<Container> {
        let mut writer = Writer::new(kind, 1, 0);
        tables.write(&mut writer);
        Arc::new(Container::from_vec(writer.finish()).unwrap())
    }

    fn near(actual: Option<f32>, expected: f32) -> bool {
        actual.is_some_and(|v| (v - expected).abs() < 0.001)
    }

    #[test]
    fn mapped_and_owned_agree() {
        let owned = LanguageModel::from_tables(tables());
        let mapped = LanguageModel::from_container(container(Kind::Base, &tables())).unwrap();
        for model in [&owned, &mapped] {
            assert_eq!(model.word_count(), 3);
            assert_eq!(model.pair_count(), 3);
            assert!(near(model.bigram(0, 1), -0.5));
            assert!(near(model.bigram(0, 2), -2.0));
            assert!(near(model.bigram(2, 0), -1.0));
            assert_eq!(model.bigram(1, 0), None);
            assert_eq!(model.bigram(0, 0), None);
            assert_eq!(model.bigram(9, 0), None);
            assert!(near(model.start_bigram(0), -0.3));
            assert_eq!(model.start_bigram(1), None);
        }
    }

    #[test]
    fn successors_are_ranked_and_limited() {
        let model = LanguageModel::from_tables(tables());
        let top = model.successors(Some(0), 5);
        assert_eq!(top.len(), 2);
        assert_eq!(top[0].0, 1);
        assert_eq!(top[1].0, 2);
        assert_eq!(model.successors(Some(0), 1).len(), 1);
        assert!(model.successors(Some(1), 5).is_empty());
        assert!(model.successors(Some(42), 5).is_empty());
        let start = model.successors(None, 5);
        assert_eq!(start.iter().map(|s| s.0).collect::<Vec<_>>(), vec![0, 2]);
    }

    #[test]
    fn rejects_bad_offsets() {
        let mut writer = Writer::new(Kind::Base, 1, 0);
        writer
            .add_table(TAG_BOFF, &[U32::new(0), U32::new(5)])
            .add_table(TAG_BSUC, &tables().successors)
            .add_table(TAG_SSUC, &tables().start);
        let bad = Arc::new(Container::from_vec(writer.finish()).unwrap());
        assert!(matches!(
            LanguageModel::from_container(bad),
            Err(Error::BadOffset {
                index: 1,
                value: 5,
                len: 3
            })
        ));
        let mut writer = Writer::new(Kind::Base, 1, 0);
        writer
            .add_table::<U32>(TAG_BOFF, &[])
            .add_table(TAG_BSUC, &tables().successors)
            .add_table(TAG_SSUC, &tables().start);
        let empty = Arc::new(Container::from_vec(writer.finish()).unwrap());
        assert!(matches!(
            LanguageModel::from_container(empty),
            Err(Error::EmptyOffsets)
        ));
        let mut writer = Writer::new(Kind::Base, 1, 0);
        writer.add_table(TAG_BOFF, &[U32::new(0)]);
        let missing = Arc::new(Container::from_vec(writer.finish()).unwrap());
        assert!(matches!(
            LanguageModel::from_container(missing),
            Err(Error::Format(format::Error::MissingSection(TAG_BSUC)))
        ));
    }

    #[test]
    fn unsorted_row_on_disk_does_not_panic() {
        // 磁盘数据不可信：段内乱序只会查不到，不会 panic。
        let mut writer = Writer::new(Kind::Base, 1, 0);
        let row = [
            Successor {
                next: U32::new(9),
                logp_q: U16::new(1),
            },
            Successor {
                next: U32::new(1),
                logp_q: U16::new(1),
            },
        ];
        writer
            .add_table(TAG_BOFF, &[U32::new(0), U32::new(2)])
            .add_table(TAG_BSUC, &row)
            .add_table::<Successor>(TAG_SSUC, &[]);
        let model =
            LanguageModel::from_container(Arc::new(Container::from_vec(writer.finish()).unwrap()))
                .unwrap();
        let _ = model.bigram(0, 1);
        let _ = model.bigram(0, 9);
        assert_eq!(model.successors(Some(0), 10).len(), 2);
    }
}
