//! Contract tests through the public auxiliary ABI and ordinary host event path.

use std::{mem::size_of, slice};

use super::{config, create_host, empty_bytes, event, feed, lx_bytes, process, sample_dict};
use crate::abi::{
    LX_EV_BACKSPACE, LX_EV_ENTER, LX_EV_RESET, LX_EV_SELECT, LxCandidate, LxFrame, LxHostConfig,
    LxStatus,
};
use crate::host::auxiliary::{
    LX_AUXILIARY_ACTIVE, LX_AUXILIARY_AVAILABLE, LX_AUXILIARY_ENABLED, LX_AUXILIARY_RULE_NONE,
    LX_AUXILIARY_VERSION, LxAuxiliaryConfig, LxAuxiliaryImportStats, LxAuxiliaryView,
    lx_auxiliary_inspect_table, lx_host_auxiliary_slice, lx_host_auxiliary_view,
    lx_host_load_auxiliary_table, lx_host_set_auxiliary_config,
};
use crate::host::{LxHost, lx_host_destroy};

fn options() -> LxAuxiliaryConfig {
    LxAuxiliaryConfig {
        size: size_of::<LxAuxiliaryConfig>() as u32,
        version: LX_AUXILIARY_VERSION,
        enabled: 1,
        trigger: u32::from(b';'),
        show_annotations: 0,
        keep_empty: 1,
        reserved0: 0,
        reserved1: 0,
    }
}

fn counts() -> LxAuxiliaryImportStats {
    LxAuxiliaryImportStats {
        size: 0,
        version: 0,
        read: 0,
        usable: 0,
        skipped: 0,
        reserved: 0,
    }
}

unsafe fn view(host: *mut LxHost, generation: u64) -> LxAuxiliaryView {
    let mut output = std::mem::MaybeUninit::<LxAuxiliaryView>::uninit();
    assert_eq!(
        unsafe { lx_host_auxiliary_view(host, generation, output.as_mut_ptr()) },
        LxStatus::Ok
    );
    unsafe { output.assume_init() }
}

unsafe fn text(value: crate::abi::LxBytes) -> String {
    if value.len == 0 {
        return String::new();
    }
    String::from_utf8(unsafe { slice::from_raw_parts(value.ptr, value.len as usize) }.to_vec())
        .unwrap()
}

#[test]
fn auxiliary_layout_is_additive_and_config_prefix_is_bounded() {
    assert_eq!(size_of::<LxAuxiliaryConfig>(), 32);
    assert_eq!(size_of::<LxAuxiliaryImportStats>(), 24);
    assert_eq!(size_of::<LxAuxiliaryView>(), 56);
    assert_eq!(size_of::<LxCandidate>(), 32);
    assert_eq!(size_of::<LxFrame>(), 120);
    assert_eq!(size_of::<LxHostConfig>(), 112);
    let (_dir, dict) = sample_dict();
    let host = unsafe { create_host(&config(&dict, None)) };
    // Only a two-u32 prefix is allocated: rejection must not read the complete config.
    let prefix = [8, LX_AUXILIARY_VERSION];
    assert_eq!(
        unsafe { lx_host_set_auxiliary_config(host, prefix.as_ptr().cast()) },
        LxStatus::InvalidArgument
    );
    let mut invalid = options();
    invalid.trigger = u32::from(b'a');
    assert_eq!(
        unsafe { lx_host_set_auxiliary_config(host, &invalid) },
        LxStatus::InvalidArgument
    );
    unsafe { lx_host_destroy(host) };
}

#[test]
fn auxiliary_slice_reads_frozen_labels_beyond_the_published_window() {
    let (dir, dict) = sample_dict();
    let table = dir.path().join("aux.tsv");
    std::fs::write(&table, "好\tnh\n号\tss\n豪\ths\n浩\tds\n耗\tls\n").unwrap();
    let mut config = config(&dict, None);
    config.page_size = 1;
    let host = unsafe { create_host(&config) };
    let mut stats = counts();
    assert_eq!(
        unsafe {
            lx_host_load_auxiliary_table(
                host,
                lx_bytes(table.to_str().unwrap()),
                LX_AUXILIARY_RULE_NONE,
                &mut stats,
            )
        },
        LxStatus::Ok
    );
    let mut config = options();
    config.show_annotations = 1;
    assert_eq!(
        unsafe { lx_host_set_auxiliary_config(host, &config) },
        LxStatus::Ok
    );
    let frame = unsafe { &*feed(host, "hao") };
    let generation = frame.generation;
    let published = unsafe { view(host, generation) };
    assert_eq!(published.row_count, 1);
    let mut output = std::mem::MaybeUninit::<LxAuxiliaryView>::uninit();
    assert_eq!(
        unsafe { lx_host_auxiliary_slice(host, generation, 1, 2, output.as_mut_ptr()) },
        LxStatus::Ok
    );
    let slice = unsafe { output.assume_init() };
    assert_eq!((slice.window_start, slice.row_count), (1, 2));
    let labels = unsafe { slice::from_raw_parts(slice.annotations, 2) };
    assert!(
        labels
            .iter()
            .all(|label| !unsafe { text(*label) }.is_empty())
    );
    assert_eq!(
        unsafe { lx_host_auxiliary_slice(host, generation, u32::MAX, 2, output.as_mut_ptr()) },
        LxStatus::InvalidArgument
    );
    unsafe { process(host, &event(LX_EV_BACKSPACE, 0)) };
    assert_eq!(
        unsafe { lx_host_auxiliary_slice(host, generation, 1, 2, output.as_mut_ptr()) },
        LxStatus::StaleResult
    );
    unsafe { lx_host_destroy(host) };
}

#[test]
fn auxiliary_filter_snapshot_selection_and_stale_generation_share_one_window() {
    let (dir, dict) = sample_dict();
    let table = dir.path().join("aux.tsv");
    std::fs::write(&table, "好\tnh\n号\tss\n豪\ths\n浩\tds\n耗\tls\n").unwrap();
    let host = unsafe { create_host(&config(&dict, None)) };
    let mut stats = counts();
    assert_eq!(
        unsafe {
            lx_auxiliary_inspect_table(
                lx_bytes(table.to_str().unwrap()),
                LX_AUXILIARY_RULE_NONE,
                &mut stats,
            )
        },
        LxStatus::Ok
    );
    assert_eq!(stats.usable, 5);
    assert_eq!(
        unsafe {
            lx_host_load_auxiliary_table(
                host,
                lx_bytes(table.to_str().unwrap()),
                LX_AUXILIARY_RULE_NONE,
                &mut stats,
            )
        },
        LxStatus::Ok
    );
    assert_eq!(
        unsafe { lx_host_set_auxiliary_config(host, &options()) },
        LxStatus::Ok
    );
    let plain = unsafe { *feed(host, "hao") };
    let plain_count = plain.candidate_count;
    let active = unsafe { *feed(host, ";") };
    assert_eq!(active.candidate_count, plain_count);
    let filtered = unsafe { *feed(host, "s") };
    let metadata = unsafe { view(host, filtered.generation) };
    assert_ne!(metadata.flags & LX_AUXILIARY_ACTIVE, 0);
    assert_eq!(metadata.row_count, filtered.candidate_count);
    assert_eq!(metadata.window_start, filtered.window_start);
    assert_eq!(unsafe { text(metadata.code) }, "s");
    assert_eq!(filtered.candidate_count, 1);
    let candidate = unsafe { *filtered.candidates_ptr };
    assert_eq!(unsafe { text(candidate.text) }, "号");
    assert_eq!(candidate.key_span, 3);
    assert_eq!(unsafe { text(*metadata.annotations) }, "ss");
    let selected = unsafe { *process(host, &event(LX_EV_SELECT, 0)) };
    assert_eq!(unsafe { text(selected.commit) }, "号");
    let mut stale = std::mem::MaybeUninit::<LxAuxiliaryView>::uninit();
    assert_eq!(
        unsafe { lx_host_auxiliary_view(host, filtered.generation, stale.as_mut_ptr()) },
        LxStatus::StaleResult
    );
    unsafe { lx_host_destroy(host) };
}

#[test]
fn reset_freezes_an_empty_auxiliary_view_for_the_current_generation() {
    let (dir, dict) = sample_dict();
    let table = dir.path().join("aux.tsv");
    std::fs::write(&table, "好\tnh\n号\tss\n").unwrap();
    let host = unsafe { create_host(&config(&dict, None)) };

    // 默认关闭：复位帧仍必须携带同代、零行的空侧视图。
    let disabled_reset = unsafe { *process(host, &event(LX_EV_RESET, 0)) };
    assert_eq!(disabled_reset.candidate_count, 0);
    let disabled = unsafe { view(host, disabled_reset.generation) };
    assert_eq!(disabled.generation, disabled_reset.generation);
    assert_eq!((disabled.window_start, disabled.row_count), (0, 0));
    assert_eq!(disabled.flags & LX_AUXILIARY_ENABLED, 0);
    assert_eq!(disabled.flags & LX_AUXILIARY_ACTIVE, 0);
    assert_eq!(unsafe { text(disabled.code) }, "");
    assert!(disabled.annotations.is_null());

    // 启用 + 装载 + 进入辅助段后再复位：侧视图换到新代并清空。
    let mut stats = counts();
    assert_eq!(
        unsafe {
            lx_host_load_auxiliary_table(
                host,
                lx_bytes(table.to_str().unwrap()),
                LX_AUXILIARY_RULE_NONE,
                &mut stats,
            )
        },
        LxStatus::Ok
    );
    assert_eq!(
        unsafe { lx_host_set_auxiliary_config(host, &options()) },
        LxStatus::Ok
    );
    let active = unsafe { *feed(host, "hao;n") };
    let active_view = unsafe { view(host, active.generation) };
    assert_ne!(active_view.flags & LX_AUXILIARY_ACTIVE, 0);
    assert_eq!(unsafe { text(active_view.code) }, "n");

    let reset = unsafe { *process(host, &event(LX_EV_RESET, 0)) };
    assert!(reset.generation > active.generation);
    assert_eq!(reset.candidate_count, 0);
    let metadata = unsafe { view(host, reset.generation) };
    assert_eq!(metadata.generation, reset.generation);
    assert_eq!((metadata.window_start, metadata.row_count), (0, 0));
    assert_eq!(
        metadata.flags & (LX_AUXILIARY_ENABLED | LX_AUXILIARY_AVAILABLE),
        LX_AUXILIARY_ENABLED | LX_AUXILIARY_AVAILABLE
    );
    assert_eq!(metadata.flags & LX_AUXILIARY_ACTIVE, 0);
    assert_eq!(unsafe { text(metadata.code) }, "");
    assert!(metadata.annotations.is_null());
    // 同代空切片与视图一致：零行、无注释、代数不变。
    let mut output = std::mem::MaybeUninit::<LxAuxiliaryView>::uninit();
    assert_eq!(
        unsafe { lx_host_auxiliary_slice(host, reset.generation, 0, 0, output.as_mut_ptr()) },
        LxStatus::Ok
    );
    let slice = unsafe { output.assume_init() };
    assert_eq!((slice.generation, slice.row_count), (reset.generation, 0));
    assert!(slice.annotations.is_null());
    // 复位前的旧代侧视图仍然拒绝。
    let mut stale = std::mem::MaybeUninit::<LxAuxiliaryView>::uninit();
    assert_eq!(
        unsafe { lx_host_auxiliary_view(host, active.generation, stale.as_mut_ptr()) },
        LxStatus::StaleResult
    );
    // 复位不损害普通 L1：重新输入仍有候选可上屏。
    let typed = unsafe { *feed(host, "hao") };
    assert!(typed.candidate_count > 0);
    assert_eq!(unsafe { text((*typed.candidates_ptr).text) }, "好");
    unsafe { lx_host_destroy(host) };
}

#[test]
fn failed_load_preserves_active_frame_and_enter_commits_only_raw_pinyin() {
    let (dir, dict) = sample_dict();
    let table = dir.path().join("aux.tsv");
    std::fs::write(&table, "好=nh\n号=ss\n").unwrap();
    let host = unsafe { create_host(&config(&dict, None)) };
    let mut stats = counts();
    assert_eq!(
        unsafe {
            lx_host_load_auxiliary_table(host, lx_bytes(table.to_str().unwrap()), 0, &mut stats)
        },
        LxStatus::Ok
    );
    assert_eq!(
        unsafe { lx_host_set_auxiliary_config(host, &options()) },
        LxStatus::Ok
    );
    let filtered = unsafe { *feed(host, "hao;s") };
    std::fs::write(&table, "uncoded\n").unwrap();
    assert_eq!(
        unsafe {
            lx_host_load_auxiliary_table(host, lx_bytes(table.to_str().unwrap()), 0, &mut stats)
        },
        LxStatus::InvalidArgument
    );
    assert_eq!(unsafe { text(view(host, filtered.generation).code) }, "s");
    let empty = unsafe { *process(host, &event(LX_EV_BACKSPACE, 0)) };
    assert!(empty.candidate_count > filtered.candidate_count);
    assert_eq!(unsafe { text(view(host, empty.generation).code) }, "");
    let raw = unsafe { *process(host, &event(LX_EV_ENTER, 0)) };
    assert_eq!(unsafe { text(raw.commit) }, "hao");
    assert_eq!(
        unsafe { lx_host_load_auxiliary_table(host, empty_bytes(), 0, &mut stats) },
        LxStatus::Ok
    );
    assert_eq!(stats.usable, 0);
    unsafe { lx_host_destroy(host) };
}

#[test]
fn official_stroke_resource_filters_a_real_character_without_changing_commit_text() {
    let table =
        std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data/out/aux-strokes.tsv");
    if !table.is_file() {
        assert!(
            std::env::var_os("LINGXI_REQUIRE_REAL_RESOURCES").is_none(),
            "official auxiliary resource missing"
        );
        eprintln!("SKIP official auxiliary resource: run make auxiliary-pack");
        return;
    }
    let (_dir, dict) = sample_dict();
    let host = unsafe { create_host(&config(&dict, None)) };
    let mut stats = counts();
    assert_eq!(
        unsafe {
            lx_host_load_auxiliary_table(
                host,
                lx_bytes(table.to_str().unwrap()),
                crate::host::auxiliary::LX_AUXILIARY_RULE_STROKE,
                &mut stats,
            )
        },
        LxStatus::Ok
    );
    assert!(stats.usable >= 8105);
    assert_eq!(
        unsafe { lx_host_set_auxiliary_config(host, &options()) },
        LxStatus::Ok
    );
    // A full character code excludes valid word completions sharing its first stroke.
    let filtered = unsafe { *feed(host, "hao;zphzh") };
    assert_eq!(filtered.candidate_count, 1);
    assert_eq!(unsafe { text((*filtered.candidates_ptr).text) }, "好");
    let metadata = unsafe { view(host, filtered.generation) };
    assert_eq!(unsafe { text(*metadata.annotations) }, "zphzh");
    // An identical configuration must preserve both the published generation and auxiliary state.
    assert_eq!(
        unsafe { lx_host_set_auxiliary_config(host, &options()) },
        LxStatus::Ok
    );
    assert_eq!(
        unsafe { text(view(host, filtered.generation).code) },
        "zphzh"
    );
    let committed = unsafe { *process(host, &event(LX_EV_SELECT, 0)) };
    assert_eq!(unsafe { text(committed.commit) }, "好");
    unsafe { lx_host_destroy(host) };
}
