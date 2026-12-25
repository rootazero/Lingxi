use super::*;
use std::path::PathBuf;

#[test]
fn task2_entry_conversion_preserves_typed_metadata() {
    let path = std::env::temp_dir().join("lingxi-task3-entry.lx");
    let entry = lingxi_windows::DictionaryEntry {
        id: "private:example".into(),
        role: lingxi_windows::DictionaryRole::Extension,
        display_name: "Example".into(),
        path: path.clone(),
        byte_length: 42,
        sha256: "abc123".into(),
        entry_count: 3,
        key_count: 2,
        auxiliary_options: None,
        bundled: false,
        available: true,
        error: None,
    };

    let object: crate::DictionaryEntryObject = entry.into();
    assert_eq!(object.id, "private:example");
    assert_eq!(object.role, crate::DictionaryRoleObject::Extension);
    assert_eq!(object.path, path.to_string_lossy());
    assert_eq!(object.byte_length, 42);
    assert_eq!(object.entry_count, 3);
    assert_eq!(object.key_count, 2);
    assert!(object.error.is_none());
}

#[test]
fn task2_library_conversion_preserves_pending_state_and_errors() {
    let snapshot = lingxi_windows::DictionaryLibrarySnapshot {
        entries: Vec::new(),
        effective_base_id: "bundled:base".into(),
        enabled_extension_ids: vec!["bundled:domain".into()],
        effective_auxiliary_id: Some("private:effective-table".into()),
        selected_auxiliary_id: Some("private:selected-table".into()),
        pending_desired_base_id: Some("private:base".into()),
        pending_enabled_extension_ids: vec!["private:domain".into()],
        pending_message: Some("restart required".into()),
        library_error: Some("one entry unavailable".into()),
        auxiliary_error: Some("table unavailable".into()),
        extension_errors: [("released-extension-extra".into(), "damaged".into())].into(),
    };

    let object: crate::DictionaryLibrarySnapshotObject = snapshot.into();
    assert_eq!(object.effective_base_id, "bundled:base");
    assert_eq!(object.enabled_extension_ids, ["bundled:domain"]);
    assert_eq!(
        object.pending_desired_base_id.as_deref(),
        Some("private:base")
    );
    assert_eq!(object.pending_enabled_extension_ids, ["private:domain"]);
    assert_eq!(object.pending_message.as_deref(), Some("restart required"));
    assert_eq!(
        object.library_error.as_deref(),
        Some("one entry unavailable")
    );
    assert_eq!(
        object.selected_auxiliary_id.as_deref(),
        Some("private:selected-table")
    );
    assert_eq!(
        object.effective_auxiliary_id.as_deref(),
        Some("private:effective-table")
    );
    assert_eq!(object.auxiliary_error.as_deref(), Some("table unavailable"));
    assert_eq!(
        object.extension_errors,
        [crate::ExtensionErrorObject {
            id: "released-extension-extra".into(),
            message: "damaged".into(),
        }]
    );
}

#[test]
fn import_result_converts_one_owned_lx_path() {
    let request = DialogRequest::new(7, LibraryDialogOperation::Import);
    let mut lifecycle = DialogLifecycle::default();
    lifecycle.begin(request);

    let result = lifecycle
        .complete(
            request,
            DialogResponse::Paths(vec![PathBuf::from("C:/Temp/sample.lx")]),
        )
        .expect("current request should deliver");

    assert_eq!(result.token, 7);
    assert_eq!(result.operation, LibraryDialogOperation::Import);
    assert_eq!(result.path, "C:/Temp/sample.lx");
    assert!(!result.cancelled);
    assert!(result.error.is_empty());
    assert!(result.is_actionable());
}

#[test]
fn cancel_result_is_owned_and_non_mutating() {
    let request = DialogRequest::new(8, LibraryDialogOperation::Import);
    let mut lifecycle = DialogLifecycle::default();
    lifecycle.begin(request);

    let result = lifecycle
        .complete(request, DialogResponse::Cancelled)
        .expect("current cancellation should deliver");

    assert!(result.cancelled);
    assert!(result.path.is_empty());
    assert!(result.error.is_empty());
    assert!(!result.is_actionable());
}

#[test]
fn backend_error_result_is_owned_and_non_mutating() {
    let request = DialogRequest::new(9, LibraryDialogOperation::Export);
    let mut lifecycle = DialogLifecycle::default();
    lifecycle.begin(request);

    let result = lifecycle
        .complete(request, DialogResponse::Error("dialog unavailable".into()))
        .expect("current error should deliver");

    assert!(!result.cancelled);
    assert!(result.path.is_empty());
    assert_eq!(result.error, "dialog unavailable");
    assert!(!result.is_actionable());
}

#[test]
fn stale_request_is_dropped_without_mutation() {
    let first = DialogRequest::new(10, LibraryDialogOperation::Import);
    let current = DialogRequest::new(11, LibraryDialogOperation::Export);
    let mut lifecycle = DialogLifecycle::default();
    lifecycle.begin(first);
    lifecycle.begin(current);

    assert!(
        lifecycle
            .complete(
                first,
                DialogResponse::Paths(vec![PathBuf::from("C:/Temp/stale.lx")])
            )
            .is_none()
    );
}

#[test]
fn closed_request_is_dropped_without_mutation() {
    let request = DialogRequest::new(12, LibraryDialogOperation::Export);
    let mut lifecycle = DialogLifecycle::default();
    lifecycle.begin(request);
    lifecycle.close();

    assert!(
        lifecycle
            .complete(
                request,
                DialogResponse::Path(PathBuf::from("C:/Temp/closed.lx"))
            )
            .is_none()
    );
}

#[test]
fn export_result_converts_one_owned_path() {
    let request = DialogRequest::new(13, LibraryDialogOperation::Export);
    let mut lifecycle = DialogLifecycle::default();
    lifecycle.begin(request);

    let result = lifecycle
        .complete(
            request,
            DialogResponse::Path(PathBuf::from("C:/Temp/export.lx")),
        )
        .expect("current save request should deliver");

    assert_eq!(result.path, "C:/Temp/export.lx");
    assert!(result.is_actionable());
}

#[test]
fn import_rejects_multiple_paths_even_if_backend_returns_them() {
    let request = DialogRequest::new(14, LibraryDialogOperation::Import);
    let mut lifecycle = DialogLifecycle::default();
    lifecycle.begin(request);

    let result = lifecycle
        .complete(
            request,
            DialogResponse::Paths(vec![
                PathBuf::from("C:/Temp/one.lx"),
                PathBuf::from("C:/Temp/two.lx"),
            ]),
        )
        .expect("invalid backend response should be reported");

    assert!(!result.is_actionable());
    assert_eq!(result.error, "import dialog returned multiple paths");
}
