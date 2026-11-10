//! Optional character-boundary backoff tables, keyed by Unicode scalar value.
mod buckets;
mod pair_hash;
mod triples;

use std::sync::Arc;

use format::le::{U16, U32, U64};
use format::quant::{decode_logp, encode_logp};
use format::{Container, Table, Writer};

use crate::error::Error;
use crate::record::{
    CharPair, CharStart, CharTriple, TAG_CHBH, TAG_CHBI, TAG_CHSI, TAG_CHST, TAG_CHTO, TAG_CHTR,
};

/// Three 21-bit Unicode scalars in the same order as the original tuple.
fn char_triple_key(first: u32, second: u32, third: u32) -> u64 {
    (u64::from(first) << 42) | (u64::from(second) << 21) | u64::from(third)
}

pub struct CharTables {
    start: Vec<CharStart>,
    start_buckets: Vec<U32>,
    pairs: Vec<CharPair>,
    pair_hash: Vec<U32>,
    triples: Option<Vec<CharTriple>>,
    triple_offsets: Option<Vec<U32>>,
}

impl CharTables {
    pub fn from_rows(
        start: Vec<(u32, f32)>,
        pairs: Vec<(u32, u32, f32)>,
    ) -> Result<CharTables, Error> {
        Self::from_rows_with_triples(start, pairs, Vec::new()).map(|mut tables| {
            tables.triples = None;
            tables.triple_offsets = None;
            tables
        })
    }

    pub fn from_rows_with_triples(
        mut start: Vec<(u32, f32)>,
        mut pairs: Vec<(u32, u32, f32)>,
        mut triples: Vec<(u32, u32, u32, f32)>,
    ) -> Result<CharTables, Error> {
        for (index, &(_, backoff)) in start.iter().enumerate() {
            validate_scalar(start[index].0)?;
            validate_backoff(index, backoff)?;
        }
        for (index, &(previous, next, backoff)) in pairs.iter().enumerate() {
            validate_scalar(previous)?;
            validate_scalar(next)?;
            validate_backoff(index, backoff)?;
        }
        for (index, &(first, second, third, backoff)) in triples.iter().enumerate() {
            validate_scalar(first)?;
            validate_scalar(second)?;
            validate_scalar(third)?;
            validate_backoff(index, backoff)?;
        }
        start.sort_by(|a, b| a.0.cmp(&b.0).then(b.1.total_cmp(&a.1)));
        start.dedup_by_key(|entry| entry.0);
        pairs.sort_by(|a, b| (a.0, a.1).cmp(&(b.0, b.1)).then(b.2.total_cmp(&a.2)));
        pairs.dedup_by_key(|entry| (entry.0, entry.1));
        triples.sort_by(|a, b| {
            (a.0, a.1, a.2)
                .cmp(&(b.0, b.1, b.2))
                .then(b.3.total_cmp(&a.3))
        });
        triples.dedup_by_key(|entry| (entry.0, entry.1, entry.2));
        let start_buckets = buckets::build(&start)?;
        let pair_hash = pair_hash::build(&pairs)?;
        let mut triple_offsets = Vec::with_capacity(pairs.len() * 2);
        let mut cursor = 0usize;
        for pair in &pairs {
            while triples
                .get(cursor)
                .is_some_and(|triple| (triple.0, triple.1) < (pair.0, pair.1))
            {
                cursor += 1;
            }
            let start = cursor;
            while triples
                .get(cursor)
                .is_some_and(|triple| (triple.0, triple.1) == (pair.0, pair.1))
            {
                cursor += 1;
            }
            for offset in [start, cursor] {
                triple_offsets.push(U32::new(u32::try_from(offset).map_err(|_| {
                    Error::BadRow {
                        row: offset,
                        msg: "too many character triples".into(),
                    }
                })?));
            }
        }
        Ok(CharTables {
            start: start
                .into_iter()
                .map(|(codepoint, backoff)| CharStart {
                    codepoint: U32::new(codepoint),
                    backoff_q: U16::new(encode_logp(backoff)),
                })
                .collect(),
            start_buckets,
            pairs: pairs
                .into_iter()
                .map(|(previous, next, backoff)| CharPair {
                    previous: U32::new(previous),
                    next: U32::new(next),
                    backoff_q: U16::new(encode_logp(backoff)),
                })
                .collect(),
            pair_hash,
            triples: Some(
                triples
                    .into_iter()
                    .map(|(first, second, third, backoff)| CharTriple {
                        key: U64::new(char_triple_key(first, second, third)),
                        backoff_q: U16::new(encode_logp(backoff)),
                    })
                    .collect(),
            ),
            triple_offsets: Some(triple_offsets),
        })
    }

    pub fn write(&self, writer: &mut Writer) {
        writer
            .add_table(TAG_CHST, &self.start)
            .add_table(TAG_CHSI, &self.start_buckets)
            .add_table(TAG_CHBI, &self.pairs)
            .add_table(TAG_CHBH, &self.pair_hash);
        if let Some(triples) = &self.triples {
            writer.add_table(TAG_CHTR, triples);
        }
        if let Some(offsets) = &self.triple_offsets {
            writer.add_table(TAG_CHTO, offsets);
        }
    }
}

fn validate_scalar(value: u32) -> Result<(), Error> {
    char::from_u32(value)
        .map(|_| ())
        .ok_or(Error::InvalidCharacter("invalid Unicode scalar"))
}

fn validate_backoff(row: usize, backoff: f32) -> Result<(), Error> {
    if backoff.is_finite() && (-4.0..=0.0).contains(&backoff) {
        return Ok(());
    }
    Err(Error::BadRow {
        row,
        msg: format!("character backoff {backoff} is outside [-4, 0]"),
    })
}

pub struct CharacterModel {
    start: Table<CharStart>,
    start_buckets: Option<Table<U32>>,
    pairs: Table<CharPair>,
    pair_hash: Option<Table<U32>>,
    triples: Option<Table<CharTriple>>,
    triple_offsets: Option<Table<U32>>,
}

impl CharacterModel {
    pub fn from_tables(tables: &CharTables) -> CharacterModel {
        CharacterModel {
            start: Table::owned(tables.start.clone()),
            start_buckets: Some(Table::owned(tables.start_buckets.clone())),
            pairs: Table::owned(tables.pairs.clone()),
            pair_hash: Some(Table::owned(tables.pair_hash.clone())),
            triples: tables
                .triples
                .as_ref()
                .map(|rows| Table::owned(rows.clone())),
            triple_offsets: tables
                .triple_offsets
                .as_ref()
                .map(|rows| Table::owned(rows.clone())),
        }
    }

    pub fn from_container(container: Arc<Container>) -> Result<Option<CharacterModel>, Error> {
        match (
            container.section(TAG_CHST).is_some(),
            container.section(TAG_CHBI).is_some(),
            container.section(TAG_CHTR).is_some(),
            container.section(TAG_CHTO).is_some(),
            container.section(TAG_CHBH).is_some(),
            container.section(TAG_CHSI).is_some(),
        ) {
            (false, false, false, false, false, false) => return Ok(None),
            (true, true, _, _, _, _) => {}
            _ => {
                return Err(Error::InvalidCharacter(
                    "CHST/CHBI are required and CHTR/CHTO/CHBH/CHSI cannot stand alone",
                ));
            }
        }
        let model = CharacterModel {
            start: Table::mapped(Arc::clone(&container), TAG_CHST)?,
            start_buckets: container
                .section(TAG_CHSI)
                .is_some()
                .then(|| Table::mapped(Arc::clone(&container), TAG_CHSI))
                .transpose()?,
            pairs: Table::mapped(Arc::clone(&container), TAG_CHBI)?,
            pair_hash: container
                .section(TAG_CHBH)
                .is_some()
                .then(|| Table::mapped(Arc::clone(&container), TAG_CHBH))
                .transpose()?,
            triples: container
                .section(TAG_CHTR)
                .is_some()
                .then(|| Table::mapped(Arc::clone(&container), TAG_CHTR))
                .transpose()?,
            triple_offsets: container
                .section(TAG_CHTO)
                .is_some()
                .then(|| Table::mapped(container, TAG_CHTO))
                .transpose()?,
        };
        model.validate()?;
        Ok(Some(model))
    }

    fn validate(&self) -> Result<(), Error> {
        if self
            .start
            .windows(2)
            .any(|row| row[0].codepoint.get() >= row[1].codepoint.get())
            || self.pairs.windows(2).any(|row| {
                (row[0].previous.get(), row[0].next.get())
                    >= (row[1].previous.get(), row[1].next.get())
            })
            || self.triples.as_ref().is_some_and(|rows| {
                rows.windows(2)
                    .any(|row| row[0].key.get() >= row[1].key.get())
            })
        {
            return Err(Error::InvalidCharacter("records are not strictly ordered"));
        }
        if self
            .start
            .iter()
            .map(|row| row.backoff_q.get())
            .chain(self.pairs.iter().map(|row| row.backoff_q.get()))
            .chain(
                self.triples
                    .as_ref()
                    .into_iter()
                    .flat_map(|rows| rows.iter().map(|row| row.backoff_q.get())),
            )
            .any(|q| !(-4.0001..=0.0).contains(&decode_logp(q)))
        {
            return Err(Error::InvalidCharacter("backoff is outside [-4, 0]"));
        }
        if let Some(offsets) = &self.start_buckets
            && !buckets::validate(offsets, &self.start)
        {
            return Err(Error::InvalidCharacter(
                "invalid CHSI offsets or bucket ownership",
            ));
        }
        if let Some(hash) = &self.pair_hash
            && !pair_hash::validate(hash, &self.pairs)?
        {
            return Err(Error::InvalidCharacter(
                "invalid CHBH slots or pair ownership",
            ));
        }
        if self.triple_offsets.is_some() && self.triples.is_none() {
            return Err(Error::InvalidCharacter("CHTO requires CHTR"));
        }
        if let (Some(triples), Some(offsets)) = (&self.triples, &self.triple_offsets)
            && !triples::validate_offsets(triples, &self.pairs, offsets)
        {
            return Err(Error::InvalidCharacter(
                "invalid CHTO offsets or pair ownership",
            ));
        }
        Ok(())
    }

    pub fn start_backoff(&self, c: char) -> Option<f32> {
        let index = if let Some(offsets) = &self.start_buckets {
            let (start, end) = buckets::range(offsets, c as u32)?;
            let rows = self.start.get(start..end)?;
            rows.binary_search_by_key(&(c as u32), |row| row.codepoint.get())
                .ok()?
                + start
        } else {
            self.start
                .binary_search_by_key(&(c as u32), |row| row.codepoint.get())
                .ok()?
        };
        self.start
            .get(index)
            .map(|row| decode_logp(row.backoff_q.get()))
    }

    fn pair_index(&self, previous: u32, next: u32) -> Option<usize> {
        if let Some(hash) = &self.pair_hash {
            return pair_hash::lookup(hash, &self.pairs, previous, next);
        }
        self.pairs
            .binary_search_by_key(&(previous, next), |row| {
                (row.previous.get(), row.next.get())
            })
            .ok()
    }

    pub fn pair_backoff(&self, previous: char, next: char) -> Option<f32> {
        let index = self.pair_index(previous as u32, next as u32)?;
        self.pairs
            .get(index)
            .map(|row| decode_logp(row.backoff_q.get()))
    }

    /// None means v1 has no trigram model; v2 returns -4 for an absent entry.
    pub fn triple_backoff(&self, first: char, second: char, third: char) -> Option<f32> {
        let rows = self.triples.as_ref()?;
        let key = char_triple_key(first as u32, second as u32, third as u32);
        let index = rows.binary_search_by_key(&key, |row| row.key.get()).ok();
        Some(
            index
                .and_then(|index| rows.get(index))
                .map_or(-4.0, |row| decode_logp(row.backoff_q.get())),
        )
    }

    pub fn transition_backoff(
        &self,
        previous: char,
        next: char,
        third: Option<char>,
        fixed: f32,
    ) -> f32 {
        let pair_index = self.pair_index(previous as u32, next as u32);
        let pair = pair_index
            .and_then(|index| self.pairs.get(index))
            .map_or(fixed, |row| decode_logp(row.backoff_q.get()));
        let Some(third) = third else {
            return pair;
        };
        let Some(triples) = self.triples.as_ref() else {
            return pair;
        };
        let indexed = self.triple_offsets.as_ref().and_then(|offsets| {
            let index = pair_index?;
            let start = offsets.get(index * 2)?.get() as usize;
            let end = offsets.get(index * 2 + 1)?.get() as usize;
            let rows = triples.get(start..end)?;
            rows.binary_search_by_key(&(third as u64), |row| row.key.get() & 0x1f_ffff)
                .ok()
                .and_then(|index| rows.get(index))
        });
        let triple = indexed
            .map(|row| decode_logp(row.backoff_q.get()))
            .or_else(|| {
                (self.triple_offsets.is_none() || pair_index.is_none())
                    .then(|| self.triple_backoff(previous, next, third))
                    .flatten()
            })
            .unwrap_or(-4.0);
        pair + triple
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Arc;

    use format::{Container, Kind, Writer};
    use zerocopy::IntoBytes;

    use super::{CharTables, CharacterModel, char_triple_key};
    use crate::record::{CharPair, CharStart, CharTriple, TAG_CHBI, TAG_CHST, TAG_CHTO, TAG_CHTR};
    use format::le::{U16, U32, U64};

    fn tables() -> CharTables {
        CharTables::from_rows(
            vec![(u32::from('B'), -2.0), (u32::from('A'), -0.25)],
            vec![
                (u32::from('B'), u32::from('A'), -3.0),
                (u32::from('A'), u32::from('B'), -2.0),
                (u32::from('A'), u32::from('B'), -1.0),
            ],
        )
        .unwrap()
    }

    #[test]
    fn records_have_fixed_little_endian_layouts() {
        let start = CharStart {
            codepoint: U32::new(0x0102_0304),
            backoff_q: U16::new(0x0506),
        };
        assert_eq!(start.as_bytes(), &[4, 3, 2, 1, 6, 5]);
        let pair = CharPair {
            previous: U32::new(0x0102_0304),
            next: U32::new(0x0506_0708),
            backoff_q: U16::new(0x090a),
        };
        assert_eq!(pair.as_bytes(), &[4, 3, 2, 1, 8, 7, 6, 5, 10, 9]);
        let triple = CharTriple {
            key: U64::new((1_u64 << 42) | (2_u64 << 21) | 3),
            backoff_q: U16::new(0x090a),
        };
        assert_eq!(size_of::<CharTriple>(), 10);
        assert_eq!(triple.as_bytes(), &[3, 0, 64, 0, 0, 4, 0, 0, 10, 9]);
    }

    #[test]
    fn packed_triple_keys_preserve_unicode_lexicographic_order() {
        let rows = [
            (0, 0, 0),
            (0, 0, 0x10ffff),
            (0, 1, 0),
            (1, 0, 0),
            (0x10ffff, 0x10ffff, 0x10ffff),
        ];
        let keys = rows.map(|(first, second, third)| char_triple_key(first, second, third));
        assert!(keys.windows(2).all(|row| row[0] < row[1]));
        assert_eq!(keys.len(), 5);
    }

    #[test]
    fn owned_and_mapped_models_sort_dedup_and_quantize() {
        let tables = tables();
        let owned = CharacterModel::from_tables(&tables);
        let mut writer = Writer::new(Kind::Base, 1, 0);
        tables.write(&mut writer);
        let container = Arc::new(Container::from_vec(writer.finish()).unwrap());
        let mapped = CharacterModel::from_container(container).unwrap().unwrap();
        for model in [&owned, &mapped] {
            assert!((model.start_backoff('A').unwrap() + 0.25).abs() < 0.001);
            assert!((model.start_backoff('B').unwrap() + 2.0).abs() < 0.001);
            assert!((model.pair_backoff('A', 'B').unwrap() + 1.0).abs() < 0.001);
            assert!((model.pair_backoff('B', 'A').unwrap() + 3.0).abs() < 0.001);
            assert_eq!(model.start_backoff('C'), None);
            assert_eq!(model.pair_backoff('A', 'C'), None);
        }
    }

    #[test]
    fn pair_hash_index_preserves_scores_and_validates_slots() {
        let after = char::from_u32(0x20000).unwrap();
        let tables = CharTables::from_rows(
            vec![(u32::from('A'), -0.25)],
            vec![
                (u32::from(after), u32::from('A'), -0.5),
                (u32::from('二'), u32::from('A'), -0.4),
                (u32::from('一'), u32::from('丁'), -0.3),
                (u32::from('A'), u32::from('C'), -2.0),
                (u32::from('A'), u32::from('B'), -1.0),
            ],
        )
        .unwrap();
        let mut writer = Writer::new(Kind::Base, 1, 0);
        tables.write(&mut writer);
        let container = Arc::new(Container::from_vec(writer.finish()).unwrap());
        assert!(container.section(*b"CHBH").is_some());
        assert_eq!(container.section(*b"CHBH").unwrap().len(), 32);
        let indexed = CharacterModel::from_container(container).unwrap().unwrap();

        let mut legacy_writer = Writer::new(Kind::Base, 1, 0);
        legacy_writer.add_table(TAG_CHST, &tables.start);
        legacy_writer.add_table(TAG_CHBI, &tables.pairs);
        let legacy = CharacterModel::from_container(Arc::new(
            Container::from_vec(legacy_writer.finish()).unwrap(),
        ))
        .unwrap()
        .unwrap();
        for model in [&indexed, &legacy] {
            assert!((model.pair_backoff('A', 'B').unwrap() + 1.0).abs() < 0.001);
            assert!((model.pair_backoff('A', 'C').unwrap() + 2.0).abs() < 0.001);
            assert!((model.pair_backoff('一', '丁').unwrap() + 0.3).abs() < 0.001);
            assert!((model.pair_backoff('二', 'A').unwrap() + 0.4).abs() < 0.001);
            assert!((model.pair_backoff(after, 'A').unwrap() + 0.5).abs() < 0.001);
            assert_eq!(model.pair_backoff('一', '二'), None);
            assert!((model.transition_backoff('一', '丁', None, -4.0) + 0.3).abs() < 0.001);
            assert_eq!(model.transition_backoff('一', '二', None, -4.0), -4.0);
        }

        let mut invalid_writer = Writer::new(Kind::Base, 1, 0);
        invalid_writer.add_table(TAG_CHST, &tables.start);
        invalid_writer.add_table(TAG_CHBI, &tables.pairs);
        invalid_writer.add_table(*b"CHBH", &[U32::new(u32::MAX); 8]);
        let invalid = Arc::new(Container::from_vec(invalid_writer.finish()).unwrap());
        assert!(CharacterModel::from_container(invalid).is_err());

        let mut orphan_writer = Writer::new(Kind::Base, 1, 0);
        orphan_writer.add_table(*b"CHBH", &[U32::new(u32::MAX)]);
        let orphan = Arc::new(Container::from_vec(orphan_writer.finish()).unwrap());
        assert!(CharacterModel::from_container(orphan).is_err());
    }

    #[test]
    fn start_bucket_index_preserves_scores_and_validates_ranges() {
        let after = char::from_u32(0x20000).unwrap();
        let tables = CharTables::from_rows(
            vec![
                (u32::from(after), -0.125),
                (u32::from('二'), -1.0),
                (u32::from('一'), -0.5),
                (u32::from('B'), -2.0),
                (u32::from('丁'), -0.75),
                (u32::from('A'), -0.25),
            ],
            Vec::new(),
        )
        .unwrap();
        let mut writer = Writer::new(Kind::Base, 1, 0);
        tables.write(&mut writer);
        let container = Arc::new(Container::from_vec(writer.finish()).unwrap());
        assert_eq!(container.section(*b"CHSI").unwrap().len(), 278_532);
        let indexed = CharacterModel::from_container(container).unwrap().unwrap();

        let mut legacy_writer = Writer::new(Kind::Base, 1, 0);
        legacy_writer.add_table(TAG_CHST, &tables.start);
        legacy_writer.add_table(TAG_CHBI, &tables.pairs);
        let legacy = CharacterModel::from_container(Arc::new(
            Container::from_vec(legacy_writer.finish()).unwrap(),
        ))
        .unwrap()
        .unwrap();
        for model in [&indexed, &legacy] {
            assert!((model.start_backoff('A').unwrap() + 0.25).abs() < 0.001);
            assert!((model.start_backoff('B').unwrap() + 2.0).abs() < 0.001);
            assert!((model.start_backoff('一').unwrap() + 0.5).abs() < 0.001);
            assert!((model.start_backoff('丁').unwrap() + 0.75).abs() < 0.001);
            assert!((model.start_backoff('二').unwrap() + 1.0).abs() < 0.001);
            assert!((model.start_backoff(after).unwrap() + 0.125).abs() < 0.001);
            assert_eq!(model.start_backoff('C'), None);
        }

        let mut invalid_writer = Writer::new(Kind::Base, 1, 0);
        invalid_writer.add_table(TAG_CHST, &tables.start);
        invalid_writer.add_table(TAG_CHBI, &tables.pairs);
        invalid_writer.add_table(*b"CHSI", &vec![U32::new(0); 69_633]);
        let invalid = Arc::new(Container::from_vec(invalid_writer.finish()).unwrap());
        assert!(CharacterModel::from_container(invalid).is_err());

        let mut orphan_writer = Writer::new(Kind::Base, 1, 0);
        orphan_writer.add_table(*b"CHSI", &[U32::new(0)]);
        let orphan = Arc::new(Container::from_vec(orphan_writer.finish()).unwrap());
        assert!(CharacterModel::from_container(orphan).is_err());
    }

    #[test]
    fn trigram_model_is_explicit_and_v1_stays_unchanged() {
        let v1 = tables();
        let v1_model = CharacterModel::from_tables(&v1);
        assert_eq!(v1_model.triple_backoff('A', 'B', 'C'), None);

        let v2 = CharTables::from_rows_with_triples(
            vec![(u32::from('A'), -0.25)],
            vec![(u32::from('A'), u32::from('B'), -1.0)],
            vec![(u32::from('A'), u32::from('B'), u32::from('C'), -0.5)],
        )
        .unwrap();
        let owned = CharacterModel::from_tables(&v2);
        assert!((owned.triple_backoff('A', 'B', 'C').unwrap() + 0.5).abs() < 0.001);
        assert_eq!(owned.triple_backoff('A', 'B', 'D'), Some(-4.0));

        let mut writer = Writer::new(Kind::Base, 1, 0);
        v2.write(&mut writer);
        let mapped =
            CharacterModel::from_container(Arc::new(Container::from_vec(writer.finish()).unwrap()))
                .unwrap()
                .unwrap();
        assert!((mapped.triple_backoff('A', 'B', 'C').unwrap() + 0.5).abs() < 0.001);

        let mut invalid = Writer::new(Kind::Base, 1, 0);
        invalid.add_table(TAG_CHTR, v2.triples.as_ref().unwrap());
        assert!(
            CharacterModel::from_container(Arc::new(
                Container::from_vec(invalid.finish()).unwrap(),
            ))
            .is_err()
        );
    }

    #[test]
    fn indexed_transition_lookup_preserves_every_score() {
        let tables = CharTables::from_rows_with_triples(
            vec![(u32::from('A'), -0.25)],
            vec![(u32::from('A'), u32::from('B'), -1.0)],
            vec![
                (u32::from('A'), u32::from('B'), u32::from('C'), -0.5),
                (u32::from('A'), u32::from('B'), u32::from('D'), -1.5),
            ],
        )
        .unwrap();
        let mut writer = Writer::new(Kind::Base, 1, 0);
        tables.write(&mut writer);
        let bytes = writer.finish();
        let container = Arc::new(Container::from_vec(bytes).unwrap());
        assert!(container.section(TAG_CHTO).is_some());
        let model = CharacterModel::from_container(container).unwrap().unwrap();
        assert!((model.transition_backoff('A', 'B', Some('C'), -4.0) + 1.5).abs() < 0.001);
        assert!((model.transition_backoff('A', 'B', Some('D'), -4.0) + 2.5).abs() < 0.001);
        assert!((model.transition_backoff('A', 'B', Some('X'), -4.0) + 5.0).abs() < 0.001);
        assert!((model.transition_backoff('A', 'B', None, -4.0) + 1.0).abs() < 0.001);
        assert!((model.transition_backoff('X', 'Y', Some('Z'), -4.0) + 8.0).abs() < 0.001);
    }

    #[test]
    fn orphan_triple_prefixes_use_pair_owned_slices_and_full_fallback() {
        let (a, b, c, d, x) = (
            u32::from('A'),
            u32::from('B'),
            u32::from('C'),
            u32::from('D'),
            u32::from('X'),
        );
        let tables = CharTables::from_rows_with_triples(
            vec![(a, -0.25)],
            vec![(a, a, -1.0), (a, c, -2.0)],
            vec![
                (a, d, x, -0.75),
                (a, c, d, -1.5),
                (a, b, x, -0.25),
                (a, a, c, -0.5),
                (a, 0, x, -0.125),
            ],
        )
        .unwrap();
        let offsets: Vec<u32> = tables
            .triple_offsets
            .as_ref()
            .unwrap()
            .iter()
            .map(|offset| offset.get())
            .collect();
        assert_eq!(offsets, vec![1, 2, 3, 4]);

        let owned = CharacterModel::from_tables(&tables);
        let mut writer = Writer::new(Kind::Base, 1, 0);
        tables.write(&mut writer);
        let container = Arc::new(Container::from_vec(writer.finish()).unwrap());
        assert!(container.section(TAG_CHTO).is_some());
        let mapped = CharacterModel::from_container(container).unwrap().unwrap();
        let cases = [
            ('A', 'A', Some('C'), -1.5),
            ('A', 'A', Some('X'), -5.0),
            ('A', 'B', Some('X'), -4.25),
            ('A', 'C', Some('D'), -3.5),
            ('A', 'C', Some('X'), -6.0),
            ('A', 'D', Some('X'), -4.75),
            ('A', 'A', None, -1.0),
            ('X', 'Y', Some('Z'), -8.0),
        ];
        for model in [&owned, &mapped] {
            for (previous, next, third, expected) in cases {
                let actual = model.transition_backoff(previous, next, third, -4.0);
                assert!(
                    (actual - expected).abs() < 0.001,
                    "{previous}{next}{third:?}: {actual} != {expected}"
                );
            }
        }
    }

    #[test]
    fn mismatched_chto_pair_ownership_fails_loading() {
        let tables = CharTables::from_rows_with_triples(
            vec![(u32::from('A'), -0.25)],
            vec![
                (u32::from('A'), u32::from('A'), -1.0),
                (u32::from('A'), u32::from('B'), -2.0),
            ],
            vec![
                (u32::from('A'), u32::from('A'), u32::from('X'), -0.5),
                (u32::from('A'), u32::from('B'), u32::from('Y'), -1.5),
            ],
        )
        .unwrap();
        let mut writer = Writer::new(Kind::Base, 1, 0);
        writer.add_table(TAG_CHST, &tables.start);
        writer.add_table(TAG_CHBI, &tables.pairs);
        writer.add_table(TAG_CHTR, tables.triples.as_ref().unwrap());
        writer.add_table(
            TAG_CHTO,
            &[U32::new(0), U32::new(2), U32::new(0), U32::new(2)],
        );
        let container = Arc::new(Container::from_vec(writer.finish()).unwrap());
        assert!(CharacterModel::from_container(container).is_err());
    }

    #[test]
    fn incomplete_chto_pair_coverage_fails_loading() {
        let tables = CharTables::from_rows_with_triples(
            vec![(u32::from('A'), -0.25)],
            vec![(u32::from('A'), u32::from('B'), -1.0)],
            vec![
                (u32::from('A'), u32::from('B'), u32::from('C'), -0.5),
                (u32::from('A'), u32::from('B'), u32::from('D'), -1.5),
            ],
        )
        .unwrap();
        for offsets in [[0, 0], [0, 1], [1, 2]] {
            let mut writer = Writer::new(Kind::Base, 1, 0);
            writer.add_table(TAG_CHST, &tables.start);
            writer.add_table(TAG_CHBI, &tables.pairs);
            writer.add_table(TAG_CHTR, tables.triples.as_ref().unwrap());
            writer.add_table(TAG_CHTO, &offsets.map(U32::new));
            let container = Arc::new(Container::from_vec(writer.finish()).unwrap());
            assert!(
                CharacterModel::from_container(container).is_err(),
                "incomplete CHTO offsets {offsets:?} must fail"
            );
        }

        let mut valid_writer = Writer::new(Kind::Base, 1, 0);
        valid_writer.add_table(TAG_CHST, &tables.start);
        valid_writer.add_table(TAG_CHBI, &tables.pairs);
        valid_writer.add_table(TAG_CHTR, tables.triples.as_ref().unwrap());
        valid_writer.add_table(TAG_CHTO, &[U32::new(0), U32::new(2)]);
        let valid = Arc::new(Container::from_vec(valid_writer.finish()).unwrap());
        assert!(CharacterModel::from_container(valid).is_ok());
    }

    #[test]
    fn chto_without_any_character_model_fails_loading() {
        let mut writer = Writer::new(Kind::Base, 1, 0);
        writer.add_table(TAG_CHTO, &[U32::new(0)]);
        let container = Arc::new(Container::from_vec(writer.finish()).unwrap());
        assert!(CharacterModel::from_container(container).is_err());
    }

    #[test]
    fn absent_sections_are_compatible_but_a_partial_model_fails() {
        let empty = Arc::new(Container::from_vec(Writer::new(Kind::Base, 1, 0).finish()).unwrap());
        assert!(CharacterModel::from_container(empty).unwrap().is_none());

        let tables = tables();
        let mut writer = Writer::new(Kind::Base, 1, 0);
        writer.add_table(TAG_CHST, &tables.start);
        let partial = Arc::new(Container::from_vec(writer.finish()).unwrap());
        assert!(CharacterModel::from_container(partial).is_err());
    }

    #[test]
    fn malformed_order_and_out_of_range_values_fail_closed() {
        let start = vec![
            CharStart {
                codepoint: U32::new(u32::from('B')),
                backoff_q: U16::new(1),
            },
            CharStart {
                codepoint: U32::new(u32::from('A')),
                backoff_q: U16::new(1),
            },
        ];
        let pairs = vec![CharPair {
            previous: U32::new(u32::from('A')),
            next: U32::new(u32::from('B')),
            backoff_q: U16::new(0),
        }];
        let mut writer = Writer::new(Kind::Base, 1, 0);
        writer
            .add_table(TAG_CHST, &start)
            .add_table(TAG_CHBI, &pairs);
        let malformed = Arc::new(Container::from_vec(writer.finish()).unwrap());
        assert!(CharacterModel::from_container(malformed).is_err());

        assert!(CharTables::from_rows(vec![(u32::from('A'), -5.0)], vec![]).is_err());
        assert!(CharTables::from_rows(vec![(0x11_0000, -1.0)], vec![]).is_err());
        assert!(CharTables::from_rows(vec![(u32::from('A'), f32::NAN)], vec![]).is_err());
    }
}
