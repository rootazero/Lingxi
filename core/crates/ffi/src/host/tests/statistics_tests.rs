use super::*;
use crate::abi::*;

#[test]
fn gregorian_windows_cross_year_and_monday() {
    assert_eq!(statistics_windows(20270104), (20261229, 20270104));
    assert_eq!(statistics_windows(20270106).1, 20270104);
}

#[test]
fn statistics_abi_rejects_null_and_bad_headers() {
    assert_eq!(
        unsafe { lx_host_statistics(ptr::null_mut(), ptr::null_mut()) },
        LxStatus::InvalidArgument
    );
    let mut out = LxStatisticsSummary {
        size: 0,
        version: 0,
        ..Default::default()
    };
    let status = unsafe { lx_host_statistics(ptr::null_mut(), &mut out) };
    assert_eq!(status, LxStatus::InvalidArgument);
    assert_eq!(out.size, 0);
}

#[test]
fn statistics_day_rejects_zero_without_a_host() {
    assert_eq!(
        unsafe { lx_host_set_statistics_day(ptr::null_mut(), 0) },
        LxStatus::InvalidArgument
    );
}

#[test]
fn learning_day_ffi_is_not_statistics_date() {
    assert_eq!(
        unsafe { lx_host_set_learning_day(ptr::null_mut(), 20_000) },
        LxStatus::InvalidArgument
    );
    let (_dir, dict) = sample_dict();
    let host = unsafe { create_host(&config(&dict, None)) };
    assert_eq!(
        unsafe { lx_host_set_statistics_day(host, 20261111) },
        LxStatus::Ok
    );
    assert_eq!(
        unsafe { lx_host_set_learning_day(host, 20_000) },
        LxStatus::Ok
    );
    assert_eq!(
        unsafe { (*host.cast::<LxHostInner>()).statistics_day },
        20261111
    );
    assert_eq!(unsafe { lx_host_set_learning_day(host, 0) }, LxStatus::Ok);
    assert_eq!(
        unsafe { (*host.cast::<LxHostInner>()).statistics_day },
        20261111
    );
    unsafe { lx_host_destroy(host) };
}

#[test]
fn malformed_dates_rejected() {
    let (_dir, dict) = sample_dict();
    let host = unsafe { create_host(&config(&dict, None)) };

    // Invalid month
    assert_eq!(
        unsafe { lx_host_set_statistics_day(host, 20241399) },
        LxStatus::InvalidArgument
    );

    // Invalid day for month
    assert_eq!(
        unsafe { lx_host_set_statistics_day(host, 20240230) },
        LxStatus::InvalidArgument
    );

    // Valid leap day accepted
    assert_eq!(
        unsafe { lx_host_set_statistics_day(host, 20240229) },
        LxStatus::Ok
    );

    // Non-leap February 29 rejected
    assert_eq!(
        unsafe { lx_host_set_statistics_day(host, 20230229) },
        LxStatus::InvalidArgument
    );

    unsafe { lx_host_destroy(host) };
}

#[test]
fn zero_statistics_day_pauses_collection() {
    let (_dir, dict) = sample_dict();
    let host = unsafe { create_host(&config(&dict, None)) };

    assert_eq!(
        unsafe { lx_host_set_statistics_day(host, 20261111) },
        LxStatus::Ok
    );
    assert_eq!(unsafe { lx_host_set_statistics_day(host, 0) }, LxStatus::Ok);
    assert_eq!(unsafe { (*host.cast::<LxHostInner>()).statistics_day }, 0);

    unsafe { lx_host_destroy(host) };
}

#[test]
fn frame_usage_consumed_exactly_once_at_commit() {
    let (_dir, dict) = sample_dict();
    let learn = tempfile::tempdir().unwrap();
    let host = unsafe { create_host(&config(&dict, Some(learn.path()))) };

    // Set valid day
    assert_eq!(
        unsafe { lx_host_set_statistics_day(host, 20271028) },
        LxStatus::Ok
    );

    // Feed input and commit candidate
    let _ = unsafe { feed(host, "nihao") };
    let _ = unsafe { process(host, &event(LX_EV_SPACE, 0)) };

    // Query statistics
    let mut summary = LxStatisticsSummary {
        size: core::mem::size_of::<LxStatisticsSummary>() as u32,
        version: LX_STATISTICS_VERSION,
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host, &mut summary) },
        LxStatus::Ok
    );

    // Should have recorded usage
    assert!(summary.available != 0, "Statistics should be available");
    assert!(
        summary.usage.total.commits > 0,
        "Should have recorded commits"
    );
    let first_commits = summary.usage.total.commits;

    // Feed and commit another
    let _ = unsafe { feed(host, "nihao") };
    let _ = unsafe { process(host, &event(LX_EV_SPACE, 0)) };

    // Query again
    summary = LxStatisticsSummary {
        size: core::mem::size_of::<LxStatisticsSummary>() as u32,
        version: LX_STATISTICS_VERSION,
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host, &mut summary) },
        LxStatus::Ok
    );

    // Should have incremented
    assert!(
        summary.usage.total.commits > first_commits,
        "Commits should increment"
    );

    // Preview/refresh should not record
    let mut preview_frame: *const LxFrame = ptr::null();
    assert_eq!(
        unsafe { lx_host_current_frame(host, &mut preview_frame) },
        LxStatus::Ok
    );

    summary = LxStatisticsSummary {
        size: core::mem::size_of::<LxStatisticsSummary>() as u32,
        version: LX_STATISTICS_VERSION,
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host, &mut summary) },
        LxStatus::Ok
    );

    // Commits should not have changed from preview
    assert_eq!(
        summary.usage.total.commits,
        first_commits + 1,
        "Preview must not record usage"
    );

    unsafe { lx_host_destroy(host) };
}

#[test]
fn no_recording_before_valid_day() {
    let (_dir, dict) = sample_dict();
    let learn = tempfile::tempdir().unwrap();
    let host = unsafe { create_host(&config(&dict, Some(learn.path()))) };

    // Day starts at 0 (uninitialized)
    let _ = unsafe { feed(host, "nihao") };
    let _ = unsafe { process(host, &event(LX_EV_SPACE, 0)) };

    // Query statistics
    let mut summary = LxStatisticsSummary {
        size: core::mem::size_of::<LxStatisticsSummary>() as u32,
        version: LX_STATISTICS_VERSION,
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host, &mut summary) },
        LxStatus::Ok
    );

    // Should have unavailable status because day was not set
    assert_eq!(
        summary.available, 0,
        "Statistics should be unavailable before valid day"
    );

    // Now set day and commit
    assert_eq!(
        unsafe { lx_host_set_statistics_day(host, 20271028) },
        LxStatus::Ok
    );
    let _ = unsafe { feed(host, "nihao") };
    let _ = unsafe { process(host, &event(LX_EV_SPACE, 0)) };

    summary = LxStatisticsSummary {
        size: core::mem::size_of::<LxStatisticsSummary>() as u32,
        version: LX_STATISTICS_VERSION,
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host, &mut summary) },
        LxStatus::Ok
    );

    // Now should have recorded
    assert!(
        summary.usage.total.commits > 0,
        "Should record after day set"
    );

    unsafe { lx_host_destroy(host) };
}

#[test]
fn learning_disabled_stops_statistics() {
    let (_dir, dict) = sample_dict();
    let learn = tempfile::tempdir().unwrap();
    let host = unsafe { create_host(&config(&dict, Some(learn.path()))) };

    assert_eq!(
        unsafe { lx_host_set_statistics_day(host, 20271028) },
        LxStatus::Ok
    );

    // Record with learning enabled
    let _ = unsafe { feed(host, "nihao") };
    let _ = unsafe { process(host, &event(LX_EV_SPACE, 0)) };

    let mut summary = LxStatisticsSummary {
        size: core::mem::size_of::<LxStatisticsSummary>() as u32,
        version: LX_STATISTICS_VERSION,
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host, &mut summary) },
        LxStatus::Ok
    );
    let commits_before = summary.usage.total.commits;
    assert!(commits_before > 0);

    // Disable learning
    assert_eq!(
        unsafe { lx_host_set_learning_enabled(host, 0) },
        LxStatus::Ok
    );

    // Try to record more
    let _ = unsafe { feed(host, "nihao") };
    let _ = unsafe { process(host, &event(LX_EV_SPACE, 0)) };

    summary = LxStatisticsSummary {
        size: core::mem::size_of::<LxStatisticsSummary>() as u32,
        version: LX_STATISTICS_VERSION,
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host, &mut summary) },
        LxStatus::Ok
    );

    // Should not have recorded
    assert_eq!(
        summary.usage.total.commits, commits_before,
        "Disabled learning must block statistics"
    );

    unsafe { lx_host_destroy(host) };
}

#[test]
fn direct_text_and_exposure_recording() {
    let (_dir, dict) = sample_dict();
    let learn = tempfile::tempdir().unwrap();
    let host = unsafe { create_host(&config(&dict, Some(learn.path()))) };

    assert_eq!(
        unsafe { lx_host_set_statistics_day(host, 20271028) },
        LxStatus::Ok
    );

    // Record direct text commit
    let text = "hello";
    assert_eq!(
        unsafe { lx_host_record_text_commit(host, lx_bytes(text), 1) },
        LxStatus::Ok
    );

    // Record English exposure
    assert_eq!(
        unsafe { lx_host_record_english_exposure(host, 1, lx_bytes("world")) },
        LxStatus::Ok
    );

    // Query statistics
    let mut summary = LxStatisticsSummary {
        size: core::mem::size_of::<LxStatisticsSummary>() as u32,
        version: LX_STATISTICS_VERSION,
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host, &mut summary) },
        LxStatus::Ok
    );

    // Should have recorded usage
    assert!(
        summary.usage.total.commits > 0,
        "Direct text should be recorded"
    );
    assert!(summary.vocabulary.seen > 0, "Exposure should be recorded");

    // Duplicate exposure in same generation should not double count
    assert_eq!(
        unsafe { lx_host_record_english_exposure(host, 1, lx_bytes("world")) },
        LxStatus::Ok
    );

    summary = LxStatisticsSummary {
        size: core::mem::size_of::<LxStatisticsSummary>() as u32,
        version: LX_STATISTICS_VERSION,
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host, &mut summary) },
        LxStatus::Ok
    );

    // Seen count should not have increased (1 from hello + 1 from world = 2)
    assert_eq!(
        summary.vocabulary.seen, 2,
        "Duplicate exposure must not double count"
    );

    unsafe { lx_host_destroy(host) };
}

#[test]
fn persist_and_reload() {
    let learn = tempfile::tempdir().unwrap();
    let (_dir, dict) = sample_dict();

    // Create host, record usage, persist
    let host = unsafe { create_host(&config(&dict, Some(learn.path()))) };
    assert_eq!(
        unsafe { lx_host_set_statistics_day(host, 20271028) },
        LxStatus::Ok
    );

    let _ = unsafe { feed(host, "nihao") };
    let _ = unsafe { process(host, &event(LX_EV_SPACE, 0)) };

    assert_eq!(unsafe { lx_host_persist(host) }, LxStatus::Ok);

    let mut summary_before = LxStatisticsSummary {
        size: core::mem::size_of::<LxStatisticsSummary>() as u32,
        version: LX_STATISTICS_VERSION,
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host, &mut summary_before) },
        LxStatus::Ok
    );
    let commits_before = summary_before.usage.total.commits;
    assert!(commits_before > 0);

    unsafe { lx_host_destroy(host) };

    // Reload and verify
    let host2 = unsafe { create_host(&config(&dict, Some(learn.path()))) };
    assert_eq!(
        unsafe { lx_host_set_statistics_day(host2, 20271028) },
        LxStatus::Ok
    );

    let mut summary_after = LxStatisticsSummary {
        size: core::mem::size_of::<LxStatisticsSummary>() as u32,
        version: LX_STATISTICS_VERSION,
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host2, &mut summary_after) },
        LxStatus::Ok
    );

    // Should have reloaded persisted statistics
    assert_eq!(
        summary_after.usage.total.commits, commits_before,
        "Reloaded statistics must match"
    );

    unsafe { lx_host_destroy(host2) };
}

#[test]
fn abi_validates_size_and_version_with_valid_host() {
    let (_dir, dict) = sample_dict();
    let host = unsafe { create_host(&config(&dict, None)) };

    // Set a valid day first to avoid unavailable response
    assert_eq!(
        unsafe { lx_host_set_statistics_day(host, 20271028) },
        LxStatus::Ok
    );

    // Wrong size
    let mut wrong_size = LxStatisticsSummary {
        size: 99,
        version: LX_STATISTICS_VERSION,
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host, &mut wrong_size) },
        LxStatus::InvalidArgument
    );

    // Wrong version
    let mut wrong_version = LxStatisticsSummary {
        size: core::mem::size_of::<LxStatisticsSummary>() as u32,
        version: 999,
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host, &mut wrong_version) },
        LxStatus::InvalidArgument
    );

    // Correct size and version
    let mut correct = LxStatisticsSummary {
        size: core::mem::size_of::<LxStatisticsSummary>() as u32,
        version: LX_STATISTICS_VERSION,
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host, &mut correct) },
        LxStatus::Ok
    );

    unsafe { lx_host_destroy(host) };
}

#[test]
fn levels_load_from_resource_and_degrade_safely() {
    let learn = tempfile::tempdir().unwrap();
    let resource_dir = tempfile::tempdir().unwrap();

    // Create levels-en.tsv with six CEFR rows
    let levels_content = "A1\thello\nA1\tworld\nA2\tapple\nB1\tcomputer\nB2\talgorithm\nC1\tabstract\nC2\tphilosophy\n";
    let levels_path = resource_dir.path().join("levels-en.tsv");
    std::fs::write(&levels_path, levels_content).unwrap();
    eprintln!("Created levels file at: {}", levels_path.display());
    eprintln!("Levels file exists: {}", levels_path.exists());

    // Create English resource adjacent to levels
    let english_path = resource_dir.path().join("English.tsv");
    std::fs::write(&english_path, "hello\t1\nworld\t1\n").unwrap();

    let (_dir, dict) = sample_dict();
    let mut cfg = config(&dict, Some(learn.path()));
    cfg.english_path = lx_bytes(english_path.to_str().unwrap());
    eprintln!("English path: {}", english_path.display());
    eprintln!("Expected levels path: {}", levels_path.display());

    let host = unsafe { create_host(&cfg) };
    assert_eq!(
        unsafe { lx_host_set_statistics_day(host, 20271028) },
        LxStatus::Ok
    );

    let mut summary = LxStatisticsSummary {
        size: core::mem::size_of::<LxStatisticsSummary>() as u32,
        version: LX_STATISTICS_VERSION,
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host, &mut summary) },
        LxStatus::Ok
    );

    // Levels should be available
    eprintln!("levels_available (u32) = {}", summary.levels_available);
    eprintln!("First level: {:?}", summary.vocabulary.levels[0].level);
    eprintln!(
        "All levels: {:?}",
        summary
            .vocabulary
            .levels
            .iter()
            .map(|l| l.level)
            .collect::<Vec<_>>()
    );
    assert!(
        summary.levels_available != 0,
        "Levels should be available when file present (got {})",
        summary.levels_available
    );

    // All six levels should be present with correct identifiers
    let levels = &summary.vocabulary.levels;
    assert_eq!(levels[0].level, [b'A', b'1']);
    assert_eq!(levels[1].level, [b'A', b'2']);
    assert_eq!(levels[2].level, [b'B', b'1']);
    assert_eq!(levels[3].level, [b'B', b'2']);
    assert_eq!(levels[4].level, [b'C', b'1']);
    assert_eq!(levels[5].level, [b'C', b'2']);

    unsafe { lx_host_destroy(host) };

    // Now test missing levels degrades safely
    let host2 = unsafe { create_host(&config(&dict, Some(learn.path()))) };
    assert_eq!(
        unsafe { lx_host_set_statistics_day(host2, 20271028) },
        LxStatus::Ok
    );

    let mut summary2 = LxStatisticsSummary {
        size: core::mem::size_of::<LxStatisticsSummary>() as u32,
        version: LX_STATISTICS_VERSION,
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host2, &mut summary2) },
        LxStatus::Ok
    );

    // Without levels file, levels_available should be false
    assert_eq!(
        summary2.levels_available, 0,
        "Missing levels must degrade safely"
    );

    unsafe { lx_host_destroy(host2) };
}

#[test]
fn raw_english_usage_consumed_once_at_commit() {
    let (_dir, dict) = sample_dict();
    let learn = tempfile::tempdir().unwrap();

    // Create English resource with test words
    let english_path = learn.path().join("english.tsv");
    let resource = format!(
        "{}\napp\tapp\t9000\tmeasured\ttest\tenglish\nnet\tnet\t8000\tmeasured\ttest\tenglish",
        engine::ENGLISH_RESOURCE_HEADER
    );
    std::fs::write(&english_path, resource).unwrap();

    let mut cfg = config(&dict, Some(learn.path()));
    cfg.english_path = lx_bytes(english_path.to_str().unwrap());
    let host = unsafe { create_host(&cfg) };

    assert_eq!(
        unsafe { lx_host_set_statistics_day(host, 20271028) },
        LxStatus::Ok
    );

    // Type "app" to get Raw English candidates
    let mut frame = ptr::null();
    for ch in b"app" {
        let event = LxEvent {
            size: core::mem::size_of::<LxEvent>() as u32,
            version: LX_ABI_VERSION,
            kind: LX_EV_CHAR,
            flags: 0,
            now_ms: 0,
            arg0: u64::from(*ch),
            arg1: 0,
        };
        assert_eq!(
            unsafe { lx_host_process(host, &event, &mut frame) },
            LxStatus::Ok
        );
    }

    // Verify we got a Raw candidate
    let f = unsafe { *frame };
    assert!(f.candidate_count > 0, "Should have English candidates");

    // Commit with space
    let event = LxEvent {
        size: core::mem::size_of::<LxEvent>() as u32,
        version: LX_ABI_VERSION,
        kind: LX_EV_SPACE,
        flags: 0,
        now_ms: 0,
        arg0: 0,
        arg1: 0,
    };
    assert_eq!(
        unsafe { lx_host_process(host, &event, &mut frame) },
        LxStatus::Ok
    );

    // Query statistics - usage should be incremented
    let mut summary = LxStatisticsSummary {
        size: core::mem::size_of::<LxStatisticsSummary>() as u32,
        version: LX_STATISTICS_VERSION,
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host, &mut summary) },
        LxStatus::Ok
    );

    assert_eq!(
        summary.usage.today.commits, 1,
        "Raw commit must increment usage"
    );
    assert_eq!(summary.usage.recent_7_days.commits, 1);
    assert_eq!(summary.usage.total.commits, 1);

    // Preview/refresh should not increment
    let event = LxEvent {
        size: core::mem::size_of::<LxEvent>() as u32,
        version: LX_ABI_VERSION,
        kind: LX_EV_CHAR,
        flags: 0,
        now_ms: 0,
        arg0: u64::from(b'n'),
        arg1: 0,
    };
    assert_eq!(
        unsafe { lx_host_process(host, &event, &mut frame) },
        LxStatus::Ok
    );

    summary = LxStatisticsSummary {
        size: core::mem::size_of::<LxStatisticsSummary>() as u32,
        version: LX_STATISTICS_VERSION,
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host, &mut summary) },
        LxStatus::Ok
    );

    // Still 1 commit (typing doesn't count)
    assert_eq!(
        summary.usage.today.commits, 1,
        "Preview must not increment usage"
    );

    unsafe { lx_host_destroy(host) };
}

#[test]
fn statistics_abi_rejects_bad_size_and_version_with_valid_host() {
    let (_dir, dict) = sample_dict();
    let host = unsafe { create_host(&config(&dict, None)) };

    // Set valid day
    assert_eq!(
        unsafe { lx_host_set_statistics_day(host, 20271028) },
        LxStatus::Ok
    );

    // Test bad size
    let mut summary_bad_size = LxStatisticsSummary {
        size: 10, // Wrong size
        version: LX_STATISTICS_VERSION,
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host, &mut summary_bad_size) },
        LxStatus::InvalidArgument,
        "Bad size must be rejected"
    );

    // Test bad version
    let mut summary_bad_version = LxStatisticsSummary {
        size: core::mem::size_of::<LxStatisticsSummary>() as u32,
        version: 999, // Wrong version
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host, &mut summary_bad_version) },
        LxStatus::InvalidArgument,
        "Bad version must be rejected"
    );

    // Test correct size and version work
    let mut summary_good = LxStatisticsSummary {
        size: core::mem::size_of::<LxStatisticsSummary>() as u32,
        version: LX_STATISTICS_VERSION,
        ..Default::default()
    };
    assert_eq!(
        unsafe { lx_host_statistics(host, &mut summary_good) },
        LxStatus::Ok,
        "Correct size and version must succeed"
    );

    unsafe { lx_host_destroy(host) };
}

fn statistics_path(path: &Path) -> LxBytes {
    let bytes = path.as_os_str().as_encoded_bytes();
    LxBytes {
        ptr: bytes.as_ptr(),
        len: bytes.len() as u32,
        _pad: 0,
    }
}

#[test]
fn statistics_at_reads_cold_and_unsaved_without_changing_input_day() {
    let (_dir, dict) = sample_dict();
    let learn = tempfile::tempdir().unwrap();
    std::fs::write(learn.path().join("usage-v1.tsv"), "20261122\t4\t1\t0\t1\n").unwrap();
    let host = unsafe { create_host(&config(&dict, Some(learn.path()))) };
    let mut out = statistics_output();
    let mut sections = 0;
    let mut query = |day| {
        assert_eq!(
            unsafe { lx_host_statistics_at(host, day, &mut out, &mut sections) },
            LxStatus::Ok
        );
        assert_eq!(
            sections,
            LX_STATISTICS_SECTION_USAGE | crate::abi::LX_STATISTICS_SECTION_VOCABULARY
        );
        out.usage
    };
    assert_eq!(query(20261122).today.hanzi, 4);
    assert_eq!(
        unsafe { lx_host_set_statistics_day(host, 20261122) },
        LxStatus::Ok
    );
    let record = || {
        let _ = unsafe { feed(host, "nihao") };
        let _ = unsafe { process(host, &event(LX_EV_SPACE, 0)) };
    };
    record();
    let usage = query(20261123);
    assert_eq!(usage.today.commits, 0);
    assert_eq!(usage.total.commits, 2);
    record();
    assert_eq!(query(20261122).today.commits, 3);
    assert_eq!(
        unsafe {
            lx_statistics_read_saved(
                statistics_path(learn.path()),
                statistics_path(Path::new("")),
                20261122,
                &mut out,
                &mut sections,
            )
        },
        LxStatus::Ok
    );
    assert_eq!(out.usage.today.commits, 1);
    unsafe { lx_host_destroy(host) };
}

#[test]
fn saved_statistics_reports_sections_and_rejects_invalid_arguments() {
    let learn = tempfile::tempdir().unwrap();
    let path = statistics_path(learn.path());
    let missing = learn.path().join("missing-levels.tsv");
    let levels = statistics_path(&missing);
    std::fs::write(learn.path().join("usage-v1.tsv"), "20261124\t4\t1\t0\t1\n").unwrap();
    std::fs::create_dir(learn.path().join("english-vocabulary-v1.tsv")).unwrap();
    let mut out = statistics_output();
    let mut sections = 0;
    assert_eq!(
        unsafe { lx_statistics_read_saved(path, levels, 20261124, &mut out, &mut sections) },
        LxStatus::Ok
    );
    assert_eq!(sections, LX_STATISTICS_SECTION_USAGE);
    assert_eq!(out.available, 1);
    assert_eq!(out.usage.total.hanzi, 4);
    assert_eq!(out.vocabulary.seen, 0);
    assert_eq!(out.levels_available, 0);
    let invalid = |learn, day, out, sections| {
        assert_eq!(
            unsafe { lx_statistics_read_saved(learn, levels, day, out, sections) },
            LxStatus::InvalidArgument
        );
    };
    invalid(
        statistics_path(Path::new("")),
        20261124,
        &mut out,
        &mut sections,
    );
    invalid(path, 20260230, &mut out, &mut sections);
    invalid(path, 20261124, ptr::null_mut(), &mut sections);
    invalid(path, 20261124, &mut out, ptr::null_mut());
    out.size -= 1;
    invalid(path, 20261124, &mut out, &mut sections);
    out = statistics_output();
    out.version += 1;
    invalid(path, 20261124, &mut out, &mut sections);
}

#[test]
fn saved_statistics_empty_cefr_preserves_overall_sections() {
    let learn = tempfile::tempdir().unwrap();
    let path = statistics_path(learn.path());
    let levels = learn.path().join("levels.tsv");
    std::fs::write(learn.path().join("usage-v1.tsv"), "20261124\t4\t1\t0\t1\n").unwrap();
    std::fs::write(
        learn.path().join("english-vocabulary-v1.tsv"),
        "hello\t1\t2\t3\t1\n",
    )
    .unwrap();
    for content in ["", " \n# comment\n"] {
        std::fs::write(&levels, content).unwrap();
        let mut out = statistics_output();
        let mut sections = 0;
        assert_eq!(
            unsafe {
                lx_statistics_read_saved(
                    path,
                    statistics_path(&levels),
                    20261124,
                    &mut out,
                    &mut sections,
                )
            },
            LxStatus::Ok
        );
        assert_eq!(
            sections,
            LX_STATISTICS_SECTION_USAGE | crate::abi::LX_STATISTICS_SECTION_VOCABULARY
        );
        assert_eq!(out.usage.total.hanzi, 4);
        assert_eq!(out.vocabulary.seen, 1);
        assert_eq!(out.levels_available, 0);
    }
}

#[test]
fn saved_statistics_stalled_read_does_not_block_ordinary_guard() {
    use std::{sync::mpsc, thread, time::Duration};

    let (entered_tx, entered_rx) = mpsc::channel();
    let (release_tx, release_rx) = mpsc::channel();
    let reader = thread::spawn(move || {
        let learn = tempfile::tempdir().unwrap();
        BEFORE_SAVED_READ.with(|slot| {
            slot.replace(Some(Box::new(move || {
                entered_tx.send(()).unwrap();
                release_rx.recv().unwrap();
                panic!("saved-history-private-test-marker");
            })));
        });
        unsafe {
            lx_statistics_read_saved(
                statistics_path(learn.path()),
                statistics_path(Path::new("")),
                20261124,
                &mut statistics_output(),
                &mut 0,
            )
        }
    });
    let timeout = Duration::from_secs(5);
    entered_rx.recv_timeout(timeout).unwrap();
    let (done_tx, done_rx) = mpsc::channel();
    let ordinary = thread::spawn(move || {
        done_tx.send(ffi_guard(|| 42, 0)).unwrap();
    });
    let before_release = done_rx.recv_timeout(timeout);
    release_tx.send(()).unwrap();
    assert_eq!(reader.join().unwrap(), LxStatus::Internal);
    ordinary.join().unwrap();
    assert_eq!(before_release, Ok(42));
}
