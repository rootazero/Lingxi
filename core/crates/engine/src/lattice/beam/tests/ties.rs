use super::*;

#[test]
fn tied_paths_keep_the_same_syllable_bounds_before_pruning() {
    let mut earlier = path(1.0, (0, 0), arc(0, Some(1), false));
    let a = earlier.arc.as_mut().unwrap();
    a.end = 4;
    a.bounds = vec![1, 4];
    let mut later = earlier.clone();
    later.arc.as_mut().unwrap().bounds = vec![2, 4];
    for candidates in [
        vec![later.clone(), earlier.clone()],
        vec![earlier.clone(), later],
    ] {
        assert_eq!(node(candidates, 1).paths, [earlier.clone()]);
    }
}

#[test]
#[allow(clippy::type_complexity)]
fn ordering_is_deterministic_on_ties() {
    let node = node(
        vec![
            path(-1.0, (0, 1), arc(0, Some(5), false)),
            path(-1.0, (0, 0), arc(0, Some(5), false)),
            path(-1.0, (0, 0), arc(0, Some(4), false)),
        ],
        8,
    );
    let keys: Vec<(Option<WordId>, Option<(usize, usize)>)> = node
        .paths
        .iter()
        .map(|p| (p.arc.as_ref().unwrap().word, p.back))
        .collect();
    assert_eq!(keys, vec![(Some(4), Some((0, 0))), (Some(5), Some((0, 0)))]);
}

#[test]
fn exact_keys_break_score_ties_before_word_id() {
    let mut fewer = path(-1.0, (0, 0), arc(0, Some(1), false));
    fewer.exact_keys = 1;
    let mut more = path(-1.0, (0, 1), arc(0, Some(9), false));
    more.exact_keys = 3;
    let better = path(-0.5, (0, 2), arc(0, Some(5), false));
    let node = node(vec![fewer, more, better], 8);
    let words: Vec<Option<WordId>> = node
        .paths
        .iter()
        .map(|p| p.arc.as_ref().unwrap().word)
        .collect();
    // 分数优先；同分 -1.0 时精确键多的（9）先于词 id 小的（1）
    assert_eq!(words, vec![Some(5), Some(9), Some(1)]);
}
