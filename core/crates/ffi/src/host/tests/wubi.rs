use super::*;
use dict::wubi::{Wubi86Row, Wubi86Table};

#[test]
fn wubi_track_a_frame_and_selection() {
    let (_dir, path) = sample_dict();
    let host = unsafe { create_host(&config(&path, None)) };
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let table = Wubi86Table::encode(
        &[Wubi86Row {
            code: "ni".into(),
            text: "形碼".into(),
            weight: 1,
        }],
        1,
    )
    .unwrap();
    inner.engine.replace_wubi86_table(Some(std::sync::Arc::new(
        Wubi86Table::from_bytes(table).unwrap(),
    )));
    assert_eq!(unsafe { lx_host_set_scheme(host, 9) }, LxStatus::Ok);
    let frame = unsafe { feed(host, "ni") };
    assert_eq!(
        unsafe { (*(*frame).candidates_ptr).kind },
        crate::abi::LX_CAND_KIND_WUBI86
    );
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    assert!(inner.prepare_v2_l1(&[0]).is_none());
    let generation_before = unsafe { (*frame).generation };
    let frame = unsafe { feed(host, "z") };
    assert_eq!(unsafe { (*frame).generation }, generation_before);
    assert!(inner.engine.l1_candidate_identity(0).is_none());
    assert!(inner.engine.composition_snapshot().is_err());
    let session = unsafe { (*frame).session_id };
    let generation = unsafe { (*frame).generation };
    let mut frame = frame;
    assert_eq!(
        unsafe { lx_host_select_wubi_checked(host, session, generation, 0, &mut frame) },
        LxStatus::Ok
    );
    assert_eq!(unsafe { (*frame).commit.len }, "形碼".len() as u32);
    let stale_generation = generation;
    let frame = unsafe { feed(host, "ni") };
    let mut output = frame;
    assert_eq!(
        unsafe { lx_host_select_wubi_checked(host, session, stale_generation, 0, &mut output) },
        LxStatus::StaleResult
    );
    let frame = unsafe { feed(host, "ab") };
    let generation = unsafe { (*frame).generation };
    let frame = unsafe { feed(host, "e") };
    assert_eq!(unsafe { (*frame).generation }, generation);
    unsafe { lx_host_destroy(host) };
}

#[test]
fn wubi_utility_pages_select_actual_text() {
    let (_dir, path) = sample_dict();
    let host = unsafe { create_host(&config(&path, None)) };
    let rows: Vec<_> = (0..20)
        .map(|i| Wubi86Row {
            code: "v".into(),
            text: format!("字{i:02}"),
            weight: 100 - i,
        })
        .collect();
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    inner.engine.replace_wubi86_table(Some(std::sync::Arc::new(
        Wubi86Table::from_bytes(Wubi86Table::encode(&rows, 1).unwrap()).unwrap(),
    )));
    assert_eq!(unsafe { lx_host_set_scheme(host, 9) }, LxStatus::Ok);
    for select in 0..3 {
        unsafe { feed(host, "v") };
        let command = br#"{"version":1,"command":"page","payload":{"delta":1},"now_ms":1,"target_token":1,"secure":false}"#;
        let mut utility = std::ptr::null();
        assert_eq!(
            unsafe {
                lx_host_utilities_v1(host, command.as_ptr(), command.len() as u32, &mut utility)
            },
            LxStatus::Ok
        );
        let inner = unsafe { &mut *host.cast::<LxHostInner>() };
        assert!(inner.window_start > 0);
        let absolute = inner.window_start;
        let frame = inner.publish().unwrap();
        let expected = format!("字{absolute:02}");
        let mut output = frame;
        match select {
            0 => {
                output = unsafe { process(host, &event(crate::abi::LX_EV_DIGIT, 1)) };
            }
            1 => {
                output = unsafe { process(host, &event(crate::abi::LX_EV_SPACE, 0)) };
            }
            _ => assert_eq!(
                unsafe {
                    lx_host_select_wubi_checked(
                        host,
                        (*frame).session_id,
                        (*frame).generation,
                        absolute,
                        &mut output,
                    )
                },
                LxStatus::Ok
            ),
        }
        let bytes = unsafe {
            std::slice::from_raw_parts((*output).commit.ptr, (*output).commit.len as usize)
        };
        assert_eq!(std::str::from_utf8(bytes).unwrap(), expected);
    }
    unsafe { lx_host_destroy(host) };
}
