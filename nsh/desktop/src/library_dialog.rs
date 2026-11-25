use std::{cell::Cell, path::PathBuf, rc::Rc};

use nsh_core::{
    element::{pick_paths, pick_save_path},
    file_dialog::{FileFilter, OpenDialog, SaveDialog},
    prelude::*,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq, PropEnum)]
pub enum LibraryDialogOperation {
    Import,
    ImportAuxiliary,
    Export,
}

impl Default for LibraryDialogOperation {
    fn default() -> Self {
        Self::Import
    }
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct LibraryDialogResult {
    pub token: u64,
    pub operation: LibraryDialogOperation,
    pub path: String,
    pub cancelled: bool,
    pub error: String,
}

#[allow(dead_code)]
impl LibraryDialogResult {
    pub(crate) fn is_actionable(&self) -> bool {
        !self.cancelled && self.error.is_empty() && !self.path.is_empty()
    }
}

#[derive(Debug, Clone, PartialEq, Props)]
pub struct LibraryDialogProps {
    /// A new token starts one native picker request. Zero means idle.
    #[prop(default)]
    pub token: Prop<u64>,
    /// Import opens one `.lx` file; export chooses one save destination.
    #[prop(default)]
    pub operation: Prop<LibraryDialogOperation>,
}

#[derive(Debug, Clone, PartialEq, Event)]
pub enum LibraryDialogEvent {
    /// The current request completed, was cancelled, or failed before host mutation.
    #[args(result)]
    Result(LibraryDialogResult),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct DialogRequest {
    pub token: u64,
    pub operation: LibraryDialogOperation,
}

impl DialogRequest {
    pub(crate) const fn new(token: u64, operation: LibraryDialogOperation) -> Self {
        Self { token, operation }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum DialogResponse {
    Cancelled,
    Error(String),
    Paths(Vec<PathBuf>),
    Path(PathBuf),
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub(crate) struct DialogLifecycle {
    current: Option<DialogRequest>,
    closed: bool,
}

impl DialogLifecycle {
    pub(crate) fn begin(&mut self, request: DialogRequest) {
        self.current = (request.token != 0).then_some(request);
    }

    pub(crate) fn close(&mut self) {
        self.closed = true;
        self.current = None;
    }

    pub(crate) fn complete(
        &mut self,
        request: DialogRequest,
        response: DialogResponse,
    ) -> Option<LibraryDialogResult> {
        if self.closed || self.current != Some(request) {
            return None;
        }
        self.current = None;
        Some(result_for_response(request, response))
    }
}

fn result_for_response(request: DialogRequest, response: DialogResponse) -> LibraryDialogResult {
    let mut result = LibraryDialogResult {
        token: request.token,
        operation: request.operation,
        path: String::new(),
        cancelled: false,
        error: String::new(),
    };
    match response {
        DialogResponse::Cancelled => result.cancelled = true,
        DialogResponse::Error(error) => result.error = error,
        DialogResponse::Paths(paths) => match request.operation {
            LibraryDialogOperation::Import | LibraryDialogOperation::ImportAuxiliary => match paths.as_slice() {
                [] => result.cancelled = true,
                [path] => set_path_or_error(&mut result, path),
                _ => result.error = "import dialog returned multiple paths".into(),
            },
            LibraryDialogOperation::Export => {
                result.error = "export dialog returned file paths".into();
            }
        },
        DialogResponse::Path(path) => match request.operation {
            LibraryDialogOperation::Export => set_path_or_error(&mut result, &path),
            LibraryDialogOperation::Import | LibraryDialogOperation::ImportAuxiliary => {
                result.error = "import dialog returned a save path".into();
            }
        },
    }
    result
}

fn set_path_or_error(result: &mut LibraryDialogResult, path: &PathBuf) {
    match path.to_str() {
        Some(path) => result.path = path.to_owned(),
        None => result.error = "selected path is not valid UTF-8".into(),
    }
}

fn import_dialog(operation: LibraryDialogOperation) -> OpenDialog {
    if operation == LibraryDialogOperation::ImportAuxiliary {
        return OpenDialog::files()
            .multiple(false)
            .filter(FileFilter::new("辅助码表", ["tsv", "txt"]))
            .title("导入辅助词库")
            .button_label("导入");
    }
    OpenDialog::files()
        .multiple(false)
        .filter(FileFilter::new("Lingxi dictionary", ["lx"]))
        .title("Import Lingxi dictionary")
        .button_label("Import")
}

fn export_dialog() -> SaveDialog {
    SaveDialog::new()
        .file_name("dictionary.lx")
        .filter(FileFilter::new("Lingxi dictionary", ["lx"]))
        .title("Export Lingxi dictionary")
        .button_label("Export")
}

/// Owns one native import or export picker request and emits only its current result.
#[component]
pub fn LibraryDialog(props: LibraryDialogProps, cx: Scope<LibraryDialogEvent>) -> impl IntoElement {
    let lifecycle = Rc::new(Cell::new(DialogLifecycle::default()));
    let request_lifecycle = lifecycle.clone();
    effect(move || {
        let request = DialogRequest::new(props.token.get(), props.operation.get());
        let mut state = request_lifecycle.get();
        state.begin(request);
        request_lifecycle.set(state);
        if request.token == 0 {
            return;
        }

        let task_lifecycle = request_lifecycle.clone();
        let task_scope = cx.clone();
        spawn(async move {
            let response = match request.operation {
                LibraryDialogOperation::Import | LibraryDialogOperation::ImportAuxiliary => match pick_paths(import_dialog(request.operation)).await {
                    Ok(Some(paths)) => DialogResponse::Paths(paths),
                    Ok(None) => DialogResponse::Cancelled,
                    Err(error) => DialogResponse::Error(error),
                },
                LibraryDialogOperation::Export => match pick_save_path(export_dialog()).await {
                    Ok(Some(path)) => DialogResponse::Path(path),
                    Ok(None) => DialogResponse::Cancelled,
                    Err(error) => DialogResponse::Error(error),
                },
            };
            let mut state = task_lifecycle.get();
            if let Some(result) = state.complete(request, response) {
                task_lifecycle.set(state);
                task_scope.emit(LibraryDialogEvent::Result(result));
            }
        });
    });

    let cleanup_lifecycle = lifecycle.clone();
    cleanup(move || {
        let mut state = cleanup_lifecycle.get();
        state.close();
        cleanup_lifecycle.set(state);
    });
    view()
}

#[cfg(test)]
#[path = "library_dialog_tests.rs"]
mod tests;
