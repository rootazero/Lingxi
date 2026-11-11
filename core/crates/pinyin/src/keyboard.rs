//! QWERTY adjacency. The original same-row API remains for double pinyin and tools.
//! Full-pinyin correction also uses adjacent rows on a staggered physical keyboard.

/// 三排字母，从左到右。邻键表由它手写展开，测试逐项核对。
pub const ROWS: [&[u8]; 3] = [b"qwertyuiop", b"asdfghjkl", b"zxcvbnm"];

/// 下标 = 键 - b'a'。
const NEIGHBORS: [&[u8]; 26] = [
    b"s",  // a
    b"vn", // b
    b"xv", // c
    b"sf", // d
    b"wr", // e
    b"dg", // f
    b"fh", // g
    b"gj", // h
    b"uo", // i
    b"hk", // j
    b"jl", // k
    b"k",  // l
    b"n",  // m
    b"bm", // n
    b"ip", // o
    b"o",  // p
    b"w",  // q
    b"et", // r
    b"ad", // s
    b"ry", // t
    b"yi", // u
    b"cb", // v
    b"qe", // w
    b"zc", // x
    b"tu", // y
    b"x",  // z
];

/// `key` 的同排左右邻键；非小写字母返回空。
pub fn neighbors(key: u8) -> &'static [u8] {
    key.checked_sub(b'a')
        .and_then(|index| NEIGHBORS.get(usize::from(index)))
        .copied()
        .unwrap_or(&[])
}

// Row offsets are 0, 0.25 and 0.75 key widths; adjacent keys differ by at most
// one row and one key width. Alphabetic ordering keeps enumeration deterministic.
const PHYSICAL_NEIGHBORS: [&[u8]; 26] = [
    b"qswz", b"ghnv", b"dfvx", b"cefrsx", b"drsw", b"cdgrtv", b"bfhtvy", b"bgjnuy", b"jkou",
    b"hikmnu", b"ijlmo", b"kop", b"jkn", b"bhjm", b"iklp", b"lo", b"aw", b"deft", b"adewxz",
    b"fgry", b"hijy", b"bcfg", b"aeqs", b"cdsz", b"ghtu", b"asx",
];

pub fn physical_neighbors(key: u8) -> &'static [u8] {
    key.checked_sub(b'a')
        .and_then(|index| PHYSICAL_NEIGHBORS.get(usize::from(index)))
        .copied()
        .unwrap_or(&[])
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 从 ROWS 现算的邻键，与手写表逐项对照。
    fn from_rows(key: u8) -> Vec<u8> {
        for row in ROWS {
            if let Some(i) = row.iter().position(|&k| k == key) {
                let left = i.checked_sub(1).and_then(|l| row.get(l));
                let right = row.get(i + 1);
                return left.into_iter().chain(right).copied().collect();
            }
        }
        Vec::new()
    }

    #[test]
    fn physical_neighbors_are_symmetric_and_keep_same_row_neighbors() {
        for key in b'a'..=b'z' {
            assert!(!physical_neighbors(key).contains(&key));
            assert!(
                neighbors(key)
                    .iter()
                    .all(|neighbor| physical_neighbors(key).contains(neighbor))
            );
            for &neighbor in physical_neighbors(key) {
                assert!(physical_neighbors(neighbor).contains(&key));
            }
        }
        assert!(physical_neighbors(b'n').contains(&b'j'));
        assert!(!neighbors(b'n').contains(&b'j'));
        assert!(!physical_neighbors(b'n').contains(&b'o'));
    }

    #[test]
    fn table_matches_rows() {
        for key in b'a'..=b'z' {
            let mut expected = from_rows(key);
            let mut actual = neighbors(key).to_vec();
            expected.sort_unstable();
            actual.sort_unstable();
            assert_eq!(actual, expected, "key {}", char::from(key));
        }
    }

    #[test]
    fn relation_is_symmetric_and_excludes_self() {
        for key in b'a'..=b'z' {
            for &n in neighbors(key) {
                assert_ne!(n, key);
                assert!(
                    neighbors(n).contains(&key),
                    "{} -> {}",
                    key as char,
                    n as char
                );
            }
        }
    }

    #[test]
    fn edges_of_rows_and_non_letters() {
        assert_eq!(neighbors(b'q'), b"w");
        assert_eq!(neighbors(b'g'), b"fh");
        assert_eq!(neighbors(b'm'), b"n");
        assert!(neighbors(b'\'').is_empty());
        assert!(neighbors(b'A').is_empty());
        assert!(neighbors(b'{').is_empty());
        assert!(neighbors(0).is_empty());
    }
}
