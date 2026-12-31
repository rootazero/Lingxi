use super::*;

#[test]
fn exact_readings_distinguish_missing_and_alternate_pronunciations() {
    let rows = parse_vocabulary("青松云\tqing song yun\t1\n云画集\tyun hua ji\t1");
    let dict = dict::Dictionary::from_entries(
        dict::tsv::parse_tsv("青松云\tqing song yun\t1\n青松云\tqing song yin\t2").unwrap(),
    )
    .unwrap();
    assert_eq!(reading_counts(&dict, &rows), [(2, 1), (0, 0)]);
}

#[test]
fn invalid_vocabulary_does_not_echo_input() {
    for source in ["", "PRIVATE\tbogus\t1", "PRIVATE\t\t1"] {
        let error = std::panic::catch_unwind(|| parse_vocabulary(source))
            .err()
            .unwrap();
        let message = error
            .downcast_ref::<String>()
            .map(String::as_str)
            .or_else(|| error.downcast_ref::<&str>().copied())
            .unwrap();
        assert!(!message.contains("PRIVATE") && !message.contains("bogus"));
    }
}

fn parse_vocabulary(source: &str) -> Vec<dict::Entry> {
    // The TSV parser can include private input in its diagnostic.
    let rows = dict::tsv::parse_tsv(source).unwrap_or_else(|_| panic!("invalid vocabulary TSV"));
    assert!(!rows.is_empty(), "empty vocabulary");
    for (i, row) in rows.iter().enumerate() {
        assert!(
            !row.syllables.is_empty(),
            "missing reading at row {}",
            i + 1
        );
    }
    rows
}

fn vocabulary() -> Vec<dict::Entry> {
    let path =
        std::env::var_os("LINGXI_ACCURACY_VOCAB").expect("set LINGXI_ACCURACY_VOCAB to a TSV file");
    parse_vocabulary(&std::fs::read_to_string(path).expect("cannot read vocabulary TSV"))
}

fn reading_counts(dictionary: &dict::Dictionary, rows: &[dict::Entry]) -> Vec<(usize, usize)> {
    let mut indices = std::collections::HashMap::new();
    for (i, row) in rows.iter().enumerate() {
        indices
            .entry(row.text.as_str())
            .or_insert_with(Vec::new)
            .push(i);
    }
    let mut counts = vec![(0, 0); rows.len()];
    for entry in dictionary.entries() {
        if let Some(indices) = indices.get(entry.text) {
            for &i in indices {
                counts[i].0 += 1;
                counts[i].1 += usize::from(entry.key == rows[i].syllables);
            }
        }
    }
    counts
}

#[test]
#[ignore = "requires LINGXI_ACCURACY_DICT and LINGXI_ACCURACY_VOCAB"]
fn exact_readings() {
    let root = archive_path();
    let rows = vocabulary();
    for layer in ["base", "domain"] {
        let dictionary = dict::Dictionary::open(&root.join(format!("{layer}.lx"))).unwrap();
        for (i, (total, matches)) in reading_counts(&dictionary, &rows).into_iter().enumerate() {
            println!("EXACT {layer} row-{} {total} {matches}", i + 1);
        }
    }
}

fn configurations(root: &Path) -> impl Iterator<Item = Archive<'_>> {
    [false, true].into_iter().flat_map(move |domain| {
        (0..=BuiltinDoublePinyin::ALL.len()).map(move |scheme| Archive {
            root,
            domain,
            scheme,
        })
    })
}

#[test]
#[ignore = "requires LINGXI_ACCURACY_DICT with base.lx and domain.lx"]
fn focus() {
    let root = archive_path();
    for archive in configurations(&root) {
        for (case, reading, target) in ARCHIVE_CASES.into_iter().chain([
            ("adverb", "dao shi", "倒是"),
            ("time_word", "dao shi", "到时"),
        ]) {
            let cold = observe(
                &archive,
                &archive.open(None),
                case,
                "cold",
                reading,
                target,
                &[],
            );
            let replay = |host: &HostHandle, mode| {
                observe(&archive, host, case, mode, reading, target, &cold)
            };
            for (mode, prefix, choice) in [("you", "ni", "你"), ("notify", "tong zhi", "通知")] {
                let host = archive.open(None);
                prime(&host, &archive.keys(prefix), choice);
                replay(&host, mode);
            }
            let dir = tempfile::tempdir().unwrap();
            let host = archive.open(Some(dir.path()));
            explicit_pick(&host, &archive.keys("qi shou"), "起手");
            save_learning(&host);
            assert_eq!(learning_rows(dir.path()).preferences.len(), 1);
            replay(&host, "learned");
            drop(host);
            replay(&archive.open(Some(dir.path())), "reopen");
        }
    }
}

#[test]
#[ignore = "requires LINGXI_ACCURACY_DICT and LINGXI_ACCURACY_VOCAB"]
fn selectable() {
    let root = archive_path();
    let rows = vocabulary();
    for archive in configurations(&root) {
        for (i, row) in rows.iter().enumerate() {
            let case = format!("row-{}", i + 1);
            let reading = row
                .syllables
                .iter()
                .map(|&id| syllable::syllable(id).unwrap())
                .collect::<Vec<_>>()
                .join(" ");
            assert!(reading.len() >= 2, "replay needs two keys at {case}");
            observe(
                &archive,
                &archive.open(None),
                &case,
                "cold",
                &reading,
                &row.text,
                &[],
            );
        }
    }
}
