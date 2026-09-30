//! 从规范读音派生按键；教学来源与 typed keys 保持分离。
use super::records::RowRecord;
use super::{encode, perturb};
use lingxi_pinyin::{FUZZY_RULES, FuzzyMask, fuzzy_of};
use perturb::{Perturb, SplitMix64};

pub fn render(
    data_row: usize,
    sentence: &str,
    ids: &[u16],
    mode: Option<Perturb>,
    scheme: &str,
    rng: &mut SplitMix64,
) -> Option<(String, RowRecord)> {
    let (quanpin, xiaohe) = encode(ids)?;
    let mut row = RowRecord {
        data_row,
        canonical_quanpin: quanpin.clone(),
        canonical_xiaohe: xiaohe.clone(),
        typed_quanpin: quanpin,
        typed_xiaohe: xiaohe,
        offsets: Vec::new(),
        offset_kind: "none",
        rule_bits: Vec::new(),
        changed: false,
        dropped: false,
    };
    match mode {
        None => {}
        Some(Perturb::Neighbor { .. }) => apply_neighbor(&mut row, scheme, rng),
        Some(Perturb::Fuzzy(mask)) => apply_fuzzy(&mut row, ids, mask)?,
    }
    row.changed =
        row.typed_quanpin != row.canonical_quanpin || row.typed_xiaohe != row.canonical_xiaohe;
    let mut line = format!("{sentence}\t{}\t{}", row.typed_quanpin, row.typed_xiaohe);
    if mode.is_some() {
        line.push('\t');
        line.push_str(
            &row.offsets
                .iter()
                .map(usize::to_string)
                .collect::<Vec<_>>()
                .join(","),
        );
    }
    Some((line, row))
}

fn apply_neighbor(row: &mut RowRecord, scheme: &str, rng: &mut SplitMix64) {
    let slot = if scheme == "xiaohe" {
        &mut row.typed_xiaohe
    } else {
        &mut row.typed_quanpin
    };
    if let Some((typed, offset)) = perturb::neighbor_keys(slot, rng) {
        *slot = typed;
        row.offsets.push(offset);
    }
    row.offset_kind = "key";
}

fn apply_fuzzy(row: &mut RowRecord, ids: &[u16], mask: FuzzyMask) -> Option<()> {
    let (rewritten, offsets) = perturb::fuzzy(ids, mask);
    let (quanpin, xiaohe) = encode(&rewritten)?;
    row.typed_quanpin = quanpin;
    row.typed_xiaohe = xiaohe;
    row.rule_bits = offsets
        .iter()
        .map(|&i| required_rules(ids[i], rewritten[i], mask))
        .collect();
    row.offsets = offsets;
    row.offset_kind = "syllable";
    Some(())
}

/// 实际关系至多需要声母与韵母两位；查询运行时接口寻找最小足够掩码。
fn required_rules(from: u16, to: u16, enabled: FuzzyMask) -> u16 {
    let mut masks: Vec<u16> = (1u16..2048)
        .filter(|bits| bits & !enabled.bits() == 0 && bits.count_ones() <= 2)
        .collect();
    masks.sort_by_key(|bits| (bits.count_ones(), *bits));
    masks
        .into_iter()
        .find(|&bits| {
            let mask = FUZZY_RULES
                .into_iter()
                .enumerate()
                .fold(FuzzyMask::NONE, |m, (i, r)| m.with(r, bits & (1 << i) != 0));
            fuzzy_of(from, mask).any(|id| id == to)
        })
        .unwrap_or(0)
}

pub fn dropped(data_row: usize) -> RowRecord {
    RowRecord {
        data_row,
        canonical_quanpin: String::new(),
        canonical_xiaohe: String::new(),
        typed_quanpin: String::new(),
        typed_xiaohe: String::new(),
        offsets: Vec::new(),
        offset_kind: "none",
        rule_bits: Vec::new(),
        changed: false,
        dropped: true,
    }
}
