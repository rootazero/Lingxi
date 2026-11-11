use super::*;
use crate::testkit::current_table;
use engine::syllable_id;

#[test]
fn unknown_version_is_preserved_in_place() {
    let dir = tempfile::tempdir().unwrap();
    let bytes = b"# learning v2 tick=99\nprivate learning\n";
    std::fs::write(current_table(dir.path(), WORDS_FILE), bytes).unwrap();
    let (_, report) = load(dir.path());
    assert!(report.corrupt_files.is_empty());
    assert_eq!(
        std::fs::read(current_table(dir.path(), WORDS_FILE)).unwrap(),
        bytes
    );
}

#[test]
fn read_failure_is_not_quarantined() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::create_dir(current_table(dir.path(), WORDS_FILE)).unwrap();
    let (_, report) = load(dir.path());
    assert!(report.corrupt_files.is_empty());
    assert!(current_table(dir.path(), WORDS_FILE).is_dir());
}

fn put(dir: &Path, name: &str, body: &str) {
    std::fs::write(dir.join(name), body).unwrap();
}

#[test]
fn a_missing_directory_loads_empty_without_complaints() {
    let root = tempfile::tempdir().unwrap();
    let (rows, report) = load(&root.path().join("nope"));
    assert_eq!(rows, Rows::default());
    assert_eq!(report, LoadReport::default());
}

#[test]
fn reads_rows_and_takes_the_largest_tick() {
    let dir = tempfile::tempdir().unwrap();
    let d = dir.path();
    put(d, WORDS_FILE, "# learning v1 tick=3\nhao de\t豪的\t2\n\n");
    put(d, COUNTS_FILE, "# learning v1 tick=7\n豪的\t2.5\t6\n");
    put(
        d,
        NGRAM_FILE,
        "# learning v1 tick=5\n我\t爱\t4\n我 爱\t北京\t1\n",
    );
    let (rows, report) = load(d);
    assert_eq!(report, LoadReport::default());
    assert_eq!(rows.tick, 7);
    assert_eq!(
        rows.words,
        [WordRow {
            syllables: vec![syllable_id("hao").unwrap(), syllable_id("de").unwrap()],
            text: "豪的".into(),
            tick: 2,
        }]
    );
    assert_eq!(rows.counts[0].heat, 2.5);
    assert_eq!(rows.ngrams.len(), 2);
    assert_eq!(rows.ngrams[1].context, ["我", "爱"]);
}

#[test]
fn bad_lines_are_skipped_and_counted() {
    let dir = tempfile::tempdir().unwrap();
    let d = dir.path();
    put(
        d,
        WORDS_FILE,
        "# learning v1 tick=1\nxx de\t怪\t1\nhao de\t\t1\nhao de\t豪的\n\t豪的\t1\nhao de\t豪的\t1\n",
    );
    put(
        d,
        COUNTS_FILE,
        "# learning v1 tick=1\n豪的\tnan\t1\n豪的\t-1\t1\n豪的\t1\t1\textra\n",
    );
    put(
        d,
        NGRAM_FILE,
        "# learning v1 tick=1\n我 爱 你\t们\t1\n我\t爱\t0\n\t爱\t1\n我\t爱\t2\n",
    );
    let (rows, report) = load(d);
    assert_eq!(report.skipped_lines, 4 + 3 + 3);
    assert!(report.corrupt_files.is_empty());
    assert_eq!(
        (rows.words.len(), rows.counts.len(), rows.ngrams.len()),
        (1, 0, 1)
    );
}

#[test]
fn the_sentence_marker_is_only_accepted_as_the_first_context() {
    let dir = tempfile::tempdir().unwrap();
    let d = dir.path();
    put(
        d,
        NGRAM_FILE,
        "# learning v1 tick=1\n<s>\t我\t2\n<s> 我\t爱\t1\n我\t<s>\t1\n我 <s>\t爱\t1\n",
    );
    let (rows, report) = load(d);
    assert_eq!(report.skipped_lines, 2);
    assert!(report.corrupt_files.is_empty());
    let contexts: Vec<&[String]> = rows
        .ngrams
        .iter()
        .map(|row| row.context.as_slice())
        .collect();
    assert_eq!(
        contexts,
        [
            &["<s>".to_string()][..],
            &["<s>".to_string(), "我".to_string()][..]
        ]
    );
}

#[test]
fn the_sentence_marker_is_rejected_in_words_and_counts() {
    let dir = tempfile::tempdir().unwrap();
    let d = dir.path();
    put(
        d,
        WORDS_FILE,
        "# learning v1 tick=1\nhao\t<s>\t1\nhao de\t豪的\t1\n",
    );
    put(
        d,
        COUNTS_FILE,
        "# learning v1 tick=1\n<s>\t1\t1\n豪的\t2\t1\n",
    );
    let (rows, report) = load(d);
    assert_eq!(report.skipped_lines, 2);
    assert!(report.corrupt_files.is_empty());
    assert_eq!(
        rows.words,
        [WordRow {
            syllables: vec![syllable_id("hao").unwrap(), syllable_id("de").unwrap()],
            text: "豪的".into(),
            tick: 1,
        }]
    );
    assert_eq!(
        rows.counts,
        [CountRow {
            text: "豪的".into(),
            heat: 2.0,
            last_tick: 1,
        }]
    );
}

#[test]
fn a_bad_header_is_quarantined_and_other_tables_still_load() {
    let dir = tempfile::tempdir().unwrap();
    let d = dir.path();
    put(d, WORDS_FILE, "# learning v1 tick=2\nhao de\t豪的\t1\n");
    put(d, COUNTS_FILE, "hello\n豪的\t1\t1\n");
    let (rows, report) = load(d);
    assert_eq!(report.corrupt_files, ["counts.tsv"]);
    assert!(rows.counts.is_empty());
    assert_eq!(rows.words.len(), 1);
    assert!(!current_table(d, "counts.tsv").exists());
    assert_eq!(
        std::fs::read_to_string(d.join("counts.tsv.corrupt")).unwrap(),
        "hello\n豪的\t1\t1\n"
    );
}

#[test]
fn non_utf8_file_is_quarantined_not_overwritten() {
    let dir = tempfile::tempdir().unwrap();
    let d = dir.path();
    let bytes = [0xff, 0xfe, b'\n', 0x80];
    std::fs::write(current_table(d, WORDS_FILE), bytes).unwrap();
    put(d, NGRAM_FILE, "");
    let (rows, report) = load(d);
    assert_eq!(rows, Rows::default());
    assert_eq!(report.corrupt_files, ["words.tsv", "ngram.tsv"]);
    // 原字节保留在 .corrupt 里，原名空出来，之后的 persist 不会覆盖用户数据
    assert_eq!(std::fs::read(d.join("words.tsv.corrupt")).unwrap(), bytes);
    assert!(!current_table(d, WORDS_FILE).exists() && d.join("ngram.tsv.corrupt").exists());
}

#[test]
fn repeated_quarantines_keep_earlier_copies() {
    let dir = tempfile::tempdir().unwrap();
    let d = dir.path();
    put(d, COUNTS_FILE, "first\n");
    load(d);
    put(d, COUNTS_FILE, "second\n");
    let (_, report) = load(d);
    assert_eq!(report.corrupt_files, ["counts.tsv"]);
    assert_eq!(
        std::fs::read_to_string(d.join("counts.tsv.corrupt")).unwrap(),
        "first\n"
    );
    assert_eq!(
        std::fs::read_to_string(d.join("counts.tsv.corrupt.1")).unwrap(),
        "second\n"
    );
}

#[test]
fn a_third_quarantine_takes_the_next_free_suffix() {
    let dir = tempfile::tempdir().unwrap();
    let d = dir.path();
    for body in ["first\n", "second\n", "third\n"] {
        put(d, COUNTS_FILE, body);
        load(d);
    }
    assert_eq!(
        std::fs::read_to_string(d.join("counts.tsv.corrupt.2")).unwrap(),
        "third\n"
    );
    assert!(!d.join("counts.tsv.corrupt.3").exists());
}

#[test]
fn a_failed_quarantine_rename_is_reported_and_the_file_left_in_place() {
    let dir = tempfile::tempdir().unwrap();
    put(dir.path(), WORDS_FILE, "garbage\n");
    let (_, report) = load_with(dir.path(), &mut |p| std::fs::read(p), &mut |_, _| {
        Err(std::io::Error::from(ErrorKind::PermissionDenied))
    });
    assert!(report.corrupt_files.is_empty());
    assert_eq!(
        report.blocked_files[0].reason,
        LoadBlockReason::Quarantine(ErrorKind::PermissionDenied)
    );
    assert_eq!(
        std::fs::read(current_table(dir.path(), WORDS_FILE)).unwrap(),
        b"garbage\n"
    );
}

#[test]
fn a_header_only_file_is_an_empty_table_and_tick_zero_is_valid() {
    let dir = tempfile::tempdir().unwrap();
    let d = dir.path();
    put(d, WORDS_FILE, "# learning v1 tick=0\n");
    put(d, COUNTS_FILE, "# learning v1 tick=0");
    let (rows, report) = load(d);
    assert_eq!(report, LoadReport::default());
    assert_eq!(rows, Rows::default());
    assert!(current_table(d, WORDS_FILE).exists() && current_table(d, COUNTS_FILE).exists());
    assert_eq!(parse_header("# learning v1 tick=0\n"), Some(0));
}

#[test]
fn headers_parse_strictly() {
    assert_eq!(parse_header("# learning v1 tick=12\nx"), Some(12));
    assert_eq!(parse_header("# learning v1 tick=\n"), None);
    assert_eq!(parse_header("# learning v2 tick=1\n"), None);
    // `str::lines` 把 \r\n 当一个行尾：CRLF 文件照常读
    assert_eq!(parse_header("# learning v1 tick=1\r\n"), Some(1));
    assert_eq!(parse_header(""), None);
}

#[test]
fn read_errors_block_without_quarantine() {
    for name in [WORDS_FILE, COUNTS_FILE, NGRAM_FILE] {
        for kind in [
            ErrorKind::PermissionDenied,
            ErrorKind::Other,
            ErrorKind::InvalidData,
        ] {
            let dir = tempfile::tempdir().unwrap();
            put(
                dir.path(),
                WORDS_FILE,
                "# learning v1 tick=3\nhao de\t豪的\t2\n",
            );
            put(
                dir.path(),
                COUNTS_FILE,
                "# learning v1 tick=7\n豪的\t2\t6\n",
            );
            put(dir.path(), NGRAM_FILE, "# learning v1 tick=5\n我\t你\t2\n");
            let (rows, report) = load_with(
                dir.path(),
                &mut |p| {
                    if p.file_name().unwrap() == name {
                        Err(std::io::Error::from(kind))
                    } else {
                        std::fs::read(p)
                    }
                },
                &mut |_, _| panic!("read errors must not isolate"),
            );
            assert!(report.corrupt_files.is_empty());
            assert_eq!(report.blocked_files.len(), 1);
            assert_eq!(report.blocked_files[0].file, name);
            assert_eq!(report.blocked_files[0].reason, LoadBlockReason::Read(kind));
            assert_eq!(rows.words.len(), usize::from(name != WORDS_FILE));
            assert_eq!(rows.counts.len(), usize::from(name != COUNTS_FILE));
            assert_eq!(rows.ngrams.len(), usize::from(name != NGRAM_FILE));
        }
    }
}

#[test]
fn header_versions_are_classified_without_integer_conversion() {
    for (header, version, corrupt) in [
        ("# learning v1 tick=7", None, false),
        ("# learning v1 tick=x", None, true),
        ("# learning v1 tick=4294967296", None, true),
        ("# learning v2", Some("2"), false),
        ("# learning v2 anything", Some("2"), false),
        ("# learning v01 tick=1", Some("01"), false),
        (
            "# learning v999999999999999999999999999999",
            Some("999999999999999999999999999999"),
            false,
        ),
        ("# learning v1x", None, true),
        ("", None, true),
    ] {
        let dir = tempfile::tempdir().unwrap();
        put(dir.path(), WORDS_FILE, header);
        let (rows, report) = load(dir.path());
        assert_eq!(!report.corrupt_files.is_empty(), corrupt, "{header}");
        match version {
            Some(v) => {
                assert_eq!(report.blocked_files.len(), 1);
                assert_eq!(
                    report.blocked_files[0].reason,
                    LoadBlockReason::UnsupportedVersion(v.into())
                );
                assert_eq!(
                    std::fs::read_to_string(current_table(dir.path(), WORDS_FILE)).unwrap(),
                    header
                );
            }
            None => {
                assert!(report.blocked_files.is_empty());
                assert_eq!(rows.tick, if corrupt { 0 } else { 7 });
            }
        }
    }
}

#[test]
fn multiple_blocked_tables_follow_load_order() {
    let dir = tempfile::tempdir().unwrap();
    for name in [WORDS_FILE, COUNTS_FILE, NGRAM_FILE] {
        put(dir.path(), name, "# learning v2\n");
    }
    let (_, report) = load(dir.path());
    assert_eq!(
        report
            .blocked_files
            .iter()
            .map(|b| b.file.as_str())
            .collect::<Vec<_>>(),
        [WORDS_FILE, COUNTS_FILE, NGRAM_FILE]
    );
}

#[test]
fn reserved_marker_read_matrix_roundtrips() {
    let dir = tempfile::tempdir().unwrap();
    put(
        dir.path(),
        WORDS_FILE,
        "# learning v1 tick=1\nhao\t<s>\t1\nhao\tx<s>\t1\n",
    );
    put(
        dir.path(),
        COUNTS_FILE,
        "# learning v1 tick=1\n<s>\t1\t1\nx<s>\t1\t1\n",
    );
    put(
        dir.path(),
        NGRAM_FILE,
        "# learning v1 tick=1\n我\t<s>\t1\n我 <s>\t你\t1\n<s> 我\t你\t1\n<s>\t我\t1\n",
    );
    let (rows, report) = load(dir.path());
    assert_eq!(report.skipped_lines, 4);
    assert_eq!(rows.words.len(), 1);
    assert_eq!(rows.counts.len(), 1);
    assert_eq!(rows.ngrams.len(), 2);
    let rendered = crate::tsv::write::render(&rows);
    assert_eq!(rendered.dropped, 0);
    crate::tsv::write::write_all(dir.path(), &rendered).unwrap();
    assert_eq!(load(dir.path()), (rows, LoadReport::default()));
}

#[test]
fn a_clear_marker_hides_both_statistics_tables() {
    let dir = tempfile::tempdir().unwrap();
    put(
        dir.path(),
        WORDS_FILE,
        "# learning v1 tick=9\nhao da\t好哒\t3\n",
    );
    put(
        dir.path(),
        COUNTS_FILE,
        "# learning v1 tick=9\n好哒\t2\t9\n",
    );
    put(
        dir.path(),
        NGRAM_FILE,
        "# learning v1 tick=9\n你好\t得\t10\n",
    );
    put(
        dir.path(),
        STATISTICS_CLEAR_FILE,
        "# learning statistics-clear v1 tick=9\n",
    );
    let (rows, report) = load(dir.path());
    assert!(report.statistics_clear_pending);
    assert!(report.blocked_files.is_empty() && report.corrupt_files.is_empty());
    assert_eq!(rows.tick, 9);
    assert_eq!(rows.words.len(), 1, "词条照常读出");
    assert!(rows.counts.is_empty(), "counts 一律按空表");
    assert!(rows.ngrams.is_empty(), "ngram 一律按空表");
}

#[test]
fn an_unreadable_clear_marker_is_treated_as_pending() {
    let dir = tempfile::tempdir().unwrap();
    put(
        dir.path(),
        COUNTS_FILE,
        "# learning v1 tick=3\n好哒\t2\t3\n",
    );
    let (rows, report) = load_with(
        dir.path(),
        &mut |path| {
            if path.file_name().and_then(|n| n.to_str()) == Some(STATISTICS_CLEAR_FILE) {
                Err(std::io::Error::from(std::io::ErrorKind::PermissionDenied))
            } else {
                std::fs::read(path)
            }
        },
        &mut |_, _| panic!("not corrupt"),
    );
    assert!(
        report.statistics_clear_pending,
        "读不了标记按最保守的「清理中」处理"
    );
    assert!(report.blocked_files.is_empty());
    assert!(rows.counts.is_empty());
}

#[test]
fn the_clear_marker_keeps_its_v1_format() {
    assert_eq!(
        crate::tsv::statistics_clear_marker(42),
        "# learning statistics-clear v1 tick=42\n"
    );
}

#[test]
fn a_not_a_directory_marker_is_not_taken_as_pending() {
    let dir = tempfile::tempdir().unwrap();
    put(
        dir.path(),
        WORDS_FILE,
        "# learning v1 tick=9\nhao da\t好哒\t3\n",
    );
    put(
        dir.path(),
        COUNTS_FILE,
        "# learning v1 tick=9\n好哒\t2\t9\n",
    );
    put(
        dir.path(),
        NGRAM_FILE,
        "# learning v1 tick=9\n你好\t得\t10\n",
    );
    let (rows, report) = load_with(
        dir.path(),
        &mut |path| {
            if path.file_name().and_then(|n| n.to_str()) == Some(STATISTICS_CLEAR_FILE) {
                Err(std::io::Error::from(ErrorKind::NotADirectory))
            } else {
                std::fs::read(path)
            }
        },
        &mut |_, _| panic!("not corrupt"),
    );
    assert!(
        !report.statistics_clear_pending,
        "父路径不是目录不代表清理进行中"
    );
    assert!(report.blocked_files.is_empty() && report.corrupt_files.is_empty());
    assert_eq!(rows.words.len(), 1);
    assert_eq!(rows.counts.len(), 1);
    assert_eq!(rows.ngrams.len(), 1);
}

#[test]
fn a_learner_path_that_is_a_file_blocks_all_tables_and_keeps_the_file() {
    let root = tempfile::tempdir().unwrap();
    let path = root.path().join("learning");
    let bytes = b"not a learner directory\n";
    std::fs::write(&path, bytes).unwrap();
    let (rows, report) = load(&path);
    assert!(
        !report.statistics_clear_pending,
        "learner 路径是普通文件时不是清理进行中"
    );
    assert_eq!(rows, Rows::default());
    let files: Vec<&str> = report
        .blocked_files
        .iter()
        .map(|block| block.file.as_str())
        .collect();
    assert_eq!(
        files,
        [
            WORDS_FILE,
            COUNTS_FILE,
            NGRAM_FILE,
            crate::tsv::EXPRESSIONS_FILE,
            crate::tsv::PREFERENCES_FILE
        ],
        "五张表独立诊断"
    );
    for block in &report.blocked_files {
        assert_eq!(
            block.reason,
            LoadBlockReason::Read(ErrorKind::NotADirectory)
        );
    }
    assert!(report.corrupt_files.is_empty());
    assert_eq!(std::fs::read(&path).unwrap(), bytes, "原文件原样保留");
}
