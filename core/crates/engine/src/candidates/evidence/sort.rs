//! Stable ordering of large evidence records without moving them during comparisons.
use std::cmp::Ordering;

pub(super) fn by_reference<T>(entries: &mut [T], mut compare: impl FnMut(&T, &T) -> Ordering) {
    let mut order: Vec<_> = (0..entries.len()).collect();
    order.sort_by(|&a, &b| compare(&entries[a], &entries[b]));
    // Convert destination→source to source→destination, then settle each permutation cycle.
    let mut destination = vec![0; entries.len()];
    for (to, from) in order.into_iter().enumerate() {
        destination[from] = to;
    }
    for from in 0..entries.len() {
        while destination[from] != from {
            let to = destination[from];
            entries.swap(from, to);
            destination.swap(from, to);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Debug)]
    struct Row {
        id: usize,
        key: usize,
        payload: [u8; 192],
    }

    fn rows(len: usize) -> Vec<Row> {
        (0..len)
            .map(|id| Row {
                id,
                key: (id * 73 + 19) % 11,
                payload: [id as u8; 192],
            })
            .collect()
    }

    #[test]
    fn comparisons_borrow_rows_at_their_original_locations() {
        let mut entries = rows(128);
        let addresses: Vec<_> = entries.iter().map(|row| row as *const Row).collect();
        by_reference(&mut entries, |a, b| {
            assert_eq!(a as *const Row, addresses[a.id], "comparison moved row a");
            assert_eq!(b as *const Row, addresses[b.id], "comparison moved row b");
            a.key.cmp(&b.key)
        });
        assert!(entries.is_sorted_by_key(|row| row.key));
    }

    #[test]
    fn stable_order_matches_standard_sort_for_empty_unique_and_tied_keys() {
        for len in 0..130 {
            let mut entries = rows(len);
            let table = entries.as_ptr();
            let mut expected: Vec<_> = entries.iter().map(|row| (row.id, row.key)).collect();
            expected.sort_by_key(|row| row.1);
            by_reference(&mut entries, |a, b| a.key.cmp(&b.key));
            assert_eq!(entries.as_ptr(), table);
            assert_eq!(
                entries.iter().map(|row| row.id).collect::<Vec<_>>(),
                expected.iter().map(|row| row.0).collect::<Vec<_>>()
            );
            assert!(entries.iter().all(|row| row.payload == [row.id as u8; 192]));
        }
    }
}
