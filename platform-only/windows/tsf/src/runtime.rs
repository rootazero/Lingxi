use crate::{
    candidate::Candidates,
    candidate_popup::PopupCommand,
    candidate_view::{CandidateHit, CandidateHitAction, Selection},
    composition::{selection, set_caret, Inline},
    dictionary,
    edit_session::{request_layout_read, request_write},
    keys::{self, Action, Draft, Key},
    l1::LocalPinyin,
    language_bar::Mode,
    offline::Refresh,
    target::{can_edit, focused},
    transaction::{Admission, Completion, Receipt},
};
use lingxi_windows_offline_settings::{
    ChinesePunctuation, EnglishPunctuation, ModeSwitchKey, OfflineOptions, PunctuationState,
};
use std::{
    cell::{Cell, RefCell},
    rc::{Rc, Weak},
};
use windows::Win32::{
    Foundation::{E_FAIL, HWND, RECT, WPARAM},
    UI::{
        Input::KeyboardAndMouse::{
            GetKeyState, GetKeyboardLayout, MapVirtualKeyExW, ToUnicodeEx, MAPVK_VK_TO_CHAR,
            MAPVK_VK_TO_VSC,
        },
        TextServices::{
            ITfContext, ITfContextView, ITfSource, ITfTextLayoutSink, ITfTextLayoutSink_Impl,
            ITfThreadMgr, TfLayoutCode, TF_LC_CHANGE, TF_LC_DESTROY,
        },
    },
};
use windows_core::{implement, Interface, Ref, Result, BOOL};

#[path = "system_l2.rs"]
mod system_l2;

pub(crate) struct Runtime {
    permit: RefCell<Option<Rc<system_l2::Permit>>>,
    request: RefCell<Option<system_l2::Request>>,
    attempted: Cell<bool>,
    manager: ITfThreadMgr,
    client: u32,
    engine: RefCell<LocalPinyin>,
    offline: RefCell<Refresh>,
    current: RefCell<Option<Current>>,
    retired: RefCell<Option<RetiredInline>>,
    epoch: Cell<u64>,
    serial: Cell<u64>,
    layout_ticket: Cell<u64>,
    layout_busy: Cell<bool>,
    busy: Cell<bool>,
    enabled: Cell<bool>,
    mode: Rc<Mode>,
    switch_press: Cell<Option<ModeSwitchKey>>,
    punctuation: RefCell<PunctuationState>,
}

struct Current {
    context: ITfContext,
    view: ITfContextView,
    owner: HWND,
    inline: Inline,
    draft: Rc<Draft>,
    selection: Selection,
    safe_selection: Selection,
    id: u64,
    layout_alive: Rc<Cell<bool>>,
    candidates: Rc<Candidates>,
    _layout: LayoutSubscription,
}

struct RetiredInline {
    id: u64,
    context: ITfContext,
    inline: Inline,
    draft: Rc<Draft>,
}

impl RetiredInline {
    fn clean(self, cookie: u32) -> Result<()> {
        if !self.inline.matches_raw(cookie, &self.draft.raw)? {
            return Ok(());
        }
        // The host may already have moved the selection. Let TSF adjust its
        // ranges for the deletion; never select the abandoned composition.
        self.inline.replace(cookie, &[])?;
        self.inline.end(cookie)
    }
}

#[derive(Clone, Copy)]
enum Command {
    Key(Key, Option<u64>),
    Hit(CandidateHit),
}

struct Reset<'a>(&'a Cell<bool>);

impl Drop for Reset<'_> {
    fn drop(&mut self) {
        self.0.set(false);
    }
}

struct LayoutSubscription(ITfSource, u32);

impl Drop for LayoutSubscription {
    fn drop(&mut self) {
        let _ = unsafe { self.0.UnadviseSink(self.1) };
    }
}

#[implement(ITfTextLayoutSink)]
struct Layout {
    runtime: Weak<Runtime>,
    id: u64,
    context_identity: usize,
    view_identity: usize,
    alive: Rc<Cell<bool>>,
    _object: crate::com::Object,
}

impl ITfTextLayoutSink_Impl for Layout_Impl {
    fn OnLayoutChange(
        &self,
        context: Ref<ITfContext>,
        code: TfLayoutCode,
        view: Ref<ITfContextView>,
    ) -> Result<()> {
        if !self.alive.get()
            || !context
                .as_ref()
                .is_some_and(|context| context.as_raw() as usize == self.context_identity)
            || !view
                .as_ref()
                .is_some_and(|view| view.as_raw() as usize == self.view_identity)
        {
            return Ok(());
        }
        if code == TF_LC_DESTROY {
            self.alive.set(false);
        }
        if let Some(runtime) = self.runtime.upgrade() {
            runtime.layout_changed(self.id, code);
        }
        Ok(())
    }
}

impl Runtime {
    pub fn load(manager: ITfThreadMgr, client: u32, mode: Rc<Mode>) -> Option<Rc<Self>> {
        let root = dictionary::user_root();
        #[cfg(feature = "local-diagnostic")]
        if root.is_none() {
            crate::trace("Runtime unavailable reason=resource-root");
        }
        let root = root?;
        let Ok(initial) = lingxi_windows_offline_settings::load(&root) else {
            diagnostic!("Runtime unavailable reason=settings");
            return None;
        };
        let engine = dictionary::load(&root, &initial);
        #[cfg(feature = "local-diagnostic")]
        if engine.is_none() {
            crate::trace("Runtime unavailable reason=dictionary");
        }
        let engine = engine?;
        let Ok(offline) = Refresh::start(root, initial) else {
            diagnostic!("Runtime unavailable reason=refresh");
            return None;
        };
        Some(Self::new(manager, client, engine, offline, mode))
    }

    fn new(
        manager: ITfThreadMgr,
        client: u32,
        engine: LocalPinyin,
        offline: Refresh,
        mode: Rc<Mode>,
    ) -> Rc<Self> {
        Rc::new(Self {
            manager,
            client,
            permit: RefCell::default(),
            request: RefCell::default(),
            attempted: Cell::new(false),
            engine: RefCell::new(engine),
            offline: RefCell::new(offline),
            current: RefCell::new(None),
            retired: RefCell::new(None),
            epoch: Cell::new(0),
            serial: Cell::new(0),
            layout_ticket: Cell::new(0),
            layout_busy: Cell::new(false),
            busy: Cell::new(false),
            enabled: Cell::new(true),
            mode,
            switch_press: Cell::new(None),
            punctuation: RefCell::default(),
        })
    }

    fn next_id(&self) -> u64 {
        let id = self.serial.get().wrapping_add(1);
        self.serial.set(id);
        id
    }

    fn layout_changed(&self, id: u64, code: TfLayoutCode) {
        let candidates = self
            .current
            .borrow()
            .as_ref()
            .filter(|current| current.id == id)
            .map(|current| current.candidates.clone());
        let Some(candidates) = candidates else { return };
        if code == TF_LC_DESTROY {
            self.retire_current();
            if !self.busy.get() && !self.layout_busy.get() {
                self.try_retired_cleanup();
            }
        } else if code == TF_LC_CHANGE {
            self.layout_ticket.set(self.next_id());
            candidates.revoke_layout();
        }
    }

    fn retire_current(&self) {
        self.request.take();
        if let Some(permit) = self.permit.take() {
            permit.revocation.revoke();
        }
        self.engine.borrow_mut().clear_frame();
        self.epoch.set(self.epoch.get().wrapping_add(1));
        self.layout_ticket.set(self.next_id());
        self.switch_press.set(None);
        self.punctuation.borrow_mut().reset_session();
        if let Some(previous) = self.current.replace(None) {
            let Current {
                id,
                context,
                inline,
                draft,
                candidates,
                ..
            } = previous;
            self.retired.replace(Some(RetiredInline {
                id,
                context,
                inline,
                draft,
            }));
            candidates.hide();
        }
    }

    fn try_retired_cleanup(&self) {
        let Some(retired) = self.retired.replace(None) else {
            return;
        };
        let _reset = (!self.busy.replace(true)).then(|| Reset(&self.busy));
        let epoch = self.epoch.get();
        let edit = retired.context.clone();
        let pending = Rc::new(Cell::new(Some(retired)));
        let request = pending.clone();
        request_write(&edit, self.client, epoch, move |cookie, _| {
            if let Some(retired) = request.take() {
                retired.clean(cookie)?;
            }
            Ok(())
        });
        if self.epoch.get() == epoch && self.retired.borrow().is_none() {
            self.retired.replace(pending.take());
        }
    }

    fn take_retired(&self, context: &ITfContext) -> Option<RetiredInline> {
        let mut slot = self.retired.borrow_mut();
        if slot
            .as_ref()
            .is_some_and(|retired| retired.context.as_raw() == context.as_raw())
        {
            slot.take()
        } else {
            None
        }
    }

    pub fn invalidate(&self) {
        self.retire_current();
        self.try_retired_cleanup();
        self.retired.replace(None);
    }

    pub fn stop(&self) {
        self.enabled.set(false);
        self.offline.borrow_mut().stop();
        self.invalidate();
    }

    pub fn observe_key_down(&self, context: &ITfContext, input: WPARAM, flags: isize) {
        let Some(key) = switch_key(input) else {
            self.switch_press.set(None);
            return;
        };
        if flags & (1 << 30) == 0
            && self.switch_press.get().is_none()
            && self.enabled.get()
            && self.current.borrow().is_none()
            && focused(&self.manager, context).is_some()
            && self
                .offline
                .borrow()
                .preview_options()
                .is_some_and(|options| options.mode_switch_key == key)
            && !other_modifier_pressed(key)
        {
            self.switch_press.set(Some(key));
        }
    }

    pub fn tests_switch_release(&self, context: &ITfContext, input: WPARAM) -> bool {
        self.switch_press.get().is_some_and(|key| {
            switch_key(input) == Some(key)
                && !other_modifier_pressed(key)
                && self.current.borrow().is_none()
                && focused(&self.manager, context).is_some()
        })
    }

    pub fn switch_release(self: &Rc<Self>, context: &ITfContext, input: WPARAM) -> bool {
        let allowed = self.tests_switch_release(context, input);
        let key = self.switch_press.take();
        if !allowed || self.busy.get() {
            return false;
        }
        let runtime = self.clone();
        let edit = context.clone();
        let epoch = self.epoch.get();
        request_write(context, self.client, epoch, move |cookie, _| {
            let caret = selection(&edit, cookie)?;
            if epoch == runtime.epoch.get()
                && can_edit(&runtime.manager, &edit, cookie, &caret)
                && runtime
                    .offline
                    .borrow()
                    .preview_options()
                    .is_some_and(|options| Some(options.mode_switch_key) == key)
            {
                runtime.punctuation.borrow_mut().reset_session();
                runtime.mode.toggle();
            }
            Ok(())
        });
        // Let Windows receive the modifier release too.
        false
    }

    /// The taskbar button. Like the switch key, it leaves an unfinished composition alone.
    pub(crate) fn menu_epoch(&self) -> u64 {
        self.epoch.get()
    }

    pub(crate) fn can_toggle_mode(&self) -> bool {
        self.enabled.get() && !self.busy.get() && self.current.borrow().is_none()
    }

    pub fn toggle_mode(&self) {
        if self.can_toggle_mode() {
            self.punctuation.borrow_mut().reset_session();
            self.mode.toggle();
        }
    }

    fn accepts_punctuation(&self, value: u8, options: &OfflineOptions) -> bool {
        if !value.is_ascii_punctuation() || self.punctuation_mode(options) != "fullwidth" {
            return false;
        }
        let text = char::from(value).to_string();
        self.punctuation
            .borrow()
            .punctuation(&text, "fullwidth", options.smart_punctuation)
            .0
            != text
    }

    fn punctuation_mode(&self, options: &OfflineOptions) -> &'static str {
        if if self.mode.is_english() {
            options.english_punctuation == EnglishPunctuation::Fullwidth
        } else {
            options.chinese_punctuation == ChinesePunctuation::Fullwidth
        } {
            "fullwidth"
        } else {
            "halfwidth"
        }
    }

    pub fn test(&self, context: &ITfContext, key: Key) -> bool {
        self.test_command(context, key).is_some()
    }

    fn test_command(&self, context: &ITfContext, key: Key) -> Option<Command> {
        let epoch = self.epoch.get();
        if !self.enabled.get()
            || self.busy.get()
            || self.layout_busy.get()
            || focused(&self.manager, context).is_none()
        {
            diagnostic!("Key rejected reason=inactive-busy-or-unfocused");
            return None;
        }
        let target = self
            .current
            .borrow()
            .as_ref()
            .map(|current| (current.view.clone(), current.owner));
        if let Some((view, owner)) = target {
            let active = diagnosed!("Key failed reason=active-view", unsafe {
                context.GetActiveView()
            })
            .ok()?;
            if active != view
                || diagnosed!("Key failed reason=GetWnd", unsafe { active.GetWnd() }).ok()? != owner
            {
                diagnostic!("Key rejected reason=view-changed");
                return None;
            }
        }
        let current = self.current.borrow();
        if epoch != self.epoch.get()
            || current.as_ref().is_some_and(|current| {
                current.context.as_raw() != context.as_raw()
                    || !current.layout_alive.get()
                    || !current.candidates.allowed()
            })
        {
            diagnostic!("Key rejected reason=stale-target");
            return None;
        }
        let draft = current.as_ref().map(|current| current.draft.as_ref());
        let view = current
            .as_ref()
            .and_then(|current| current.candidates.view());
        let fallback = current
            .as_ref()
            .map_or(Selection::default(), |current| current.safe_selection);
        let offline = self.offline.borrow();
        let accepts = |options: &OfflineOptions| match key.with_options(draft, options) {
            Some(Key::Punctuation(value)) => match draft {
                Some(draft) => {
                    let (raw, word) = draft.before_punctuation(
                        view.as_ref()
                            .map_or(fallback.index, |view| view.selection.index),
                    );
                    word.is_some()
                        || self.punctuation.borrow().is_structure_start(
                            &char::from(value).to_string(),
                            std::str::from_utf8(raw).unwrap_or_default(),
                            options.smart_punctuation,
                        )
                }
                None => self.accepts_punctuation(value, options),
            },
            Some(key) if !self.mode.is_english() => key.accepts(draft, view.as_deref(), fallback),
            _ => false,
        };
        let accepted = if current.is_some() {
            accepts(offline.options())
        } else {
            offline
                .preview_options()
                .is_some_and(|options| accepts(&options))
        };
        #[cfg(feature = "local-diagnostic")]
        if !accepted {
            crate::trace(&format!(
                "Key rejected reason=mode-or-policy english={}",
                self.mode.is_english()
            ));
        }
        accepted.then(|| Command::Key(key, view.as_ref().map(|view| view.view_id)))
    }

    pub fn key(self: &Rc<Self>, context: &ITfContext, key: Key) -> bool {
        self.test_command(context, key)
            .is_some_and(|command| self.execute(context, command))
    }

    fn popup_command(self: &Rc<Self>, id: u64, command: PopupCommand) {
        let target = self
            .current
            .borrow()
            .as_ref()
            .filter(|current| {
                current.id == id && current.layout_alive.get() && current.candidates.allowed()
            })
            .map(|current| (current.context.clone(), current.candidates.clone()));
        let Some((context, candidates)) = target else {
            return;
        };
        match command {
            PopupCommand::Hit(hit)
                if candidates
                    .view()
                    .is_some_and(|view| view.validate_hit(hit).is_some()) =>
            {
                self.execute(&context, Command::Hit(hit));
            }
            PopupCommand::Reflow if self.layout_busy.get() || self.busy.get() => {
                candidates.queue_reflow()
            }
            PopupCommand::Reflow => self.refresh_layout(&context, self.epoch.get()),
            _ => {}
        }
    }

    fn execute(self: &Rc<Self>, context: &ITfContext, command: Command) -> bool {
        if !self.enabled.get() || self.layout_busy.get() || self.busy.replace(true) {
            diagnostic!("Edit rejected reason=inactive-or-busy");
            return false;
        }
        let _reset = Reset(&self.busy);
        let epoch = self.epoch.get();
        let runtime = self.clone();
        let edit = context.clone();
        let result = request_write(context, self.client, epoch, move |cookie, attempt| {
            let status = runtime.apply(&edit, cookie, epoch, command, attempt);
            if let Err(_error) = &status {
                #[cfg(feature = "local-diagnostic")]
                crate::trace(&format!("Edit error {:08x}", _error.code().0));
                if matches!(command, Command::Key(..)) && runtime.epoch.get() == epoch {
                    runtime.invalidate();
                }
            }
            status
        });
        #[cfg(feature = "local-diagnostic")]
        crate::trace(&format!("Edit result {result:?}"));
        self.try_retired_cleanup();
        match result {
            Completion::Forward => {
                // A layout-dependent command may have retired the frame without
                // taking the key. Retry layout only, not the rejected command.
                let unpublished = self
                    .current
                    .borrow()
                    .as_ref()
                    .is_some_and(|state| state.candidates.view().is_none());
                if unpublished {
                    self.refresh_layout(context, epoch);
                }
                false
            }
            Completion::Consume => {
                self.refresh_layout(context, epoch);
                true
            }
            Completion::ConsumeAndInvalidate => {
                self.invalidate();
                true
            }
        }
    }

    fn refresh_layout(self: &Rc<Self>, context: &ITfContext, epoch: u64) {
        if self.epoch.get() != epoch || self.layout_busy.get() || self.current.borrow().is_none() {
            diagnostic!("Layout rejected reason=stale-or-busy");
            return;
        }
        let ticket = self.next_id();
        self.layout_ticket.set(ticket);
        let runtime = Rc::downgrade(self);
        let edit = context.clone();
        request_layout_read(context, self.client, move |cookie| {
            if let Some(runtime) = runtime.upgrade() {
                runtime.publish_layout(&edit, cookie, epoch, ticket);
            }
            Ok(())
        });
    }

    fn publish_layout(&self, context: &ITfContext, cookie: u32, epoch: u64, ticket: u64) {
        let snapshot = self
            .current
            .borrow()
            .as_ref()
            .filter(|current| {
                current.context.as_raw() == context.as_raw() && current.layout_alive.get()
            })
            .map(|current| {
                (
                    current.inline.clone(),
                    current.view.clone(),
                    current.owner,
                    current.draft.clone(),
                    current.selection,
                    current.candidates.clone(),
                )
            });
        let Some((inline, view, owner, draft, selected, candidates)) = snapshot else {
            return;
        };
        let current = || self.epoch.get() == epoch && self.layout_ticket.get() == ticket;
        if !current() || self.layout_busy.replace(true) {
            diagnostic!("Layout rejected reason=superseded-or-busy");
            return;
        }
        let _reset = Reset(&self.layout_busy);
        let result = (|| -> Result<()> {
            let caret = diagnosed!("Selection failed reason=read", selection(context, cookie))?;
            let active = diagnosed!("Layout failed reason=active-view", unsafe {
                context.GetActiveView()
            })?;
            if active != view
                || diagnosed!("Layout failed reason=GetWnd", unsafe { active.GetWnd() })? != owner
                || !can_edit(&self.manager, context, cookie, &caret)
                || !inline.owns_caret(cookie, &caret, &draft.raw)?
            {
                diagnostic!("Layout failed reason=target-or-ownership", E_FAIL);
                return Err(E_FAIL.into());
            }
            let bounds = anchor(&view, owner, cookie, &caret)?;
            if focused(&self.manager, context).is_none() || !inline.is_live() || !current() {
                return Err(E_FAIL.into());
            }
            // Repack at the destination DPI before a scheduler wake can issue a request.
            // An unchanged draft prefix does not imply an unchanged visible first row.
            let measuring = !selected.expanded
                && self
                    .request
                    .borrow()
                    .as_ref()
                    .is_some_and(|r| r.is_pending());
            if measuring {
                candidates.show(&draft, &[], selected, bounds, || self.next_id(), current)?;
                if !current()
                    || !inline.owns_caret(cookie, &caret, &draft.raw)?
                    || !can_edit(&self.manager, context, cookie, &caret)
                {
                    return Err(E_FAIL.into());
                }
            }
            let permit = self.permit.borrow().clone();
            let permit = permit.filter(|permit| {
                permit.revocation.watch(candidates.window());
                permit.admits(context, owner, &inline, cookie)
            });
            if focused(&self.manager, context).is_none() || !candidates.allowed() || !current() {
                return Err(E_FAIL.into());
            }
            let mut words = Vec::new();
            let mut polling = false;
            if let Some(permit) = &permit {
                let engine = self.engine.borrow();
                let mut state = self.request.borrow_mut();
                if let Some(request) = state.as_mut() {
                    let first = if measuring {
                        candidates
                            .view()
                            .filter(|v| {
                                v.current_page == 0
                                    && !v.selection.expanded
                                    && Rc::ptr_eq(&v.draft, &draft)
                            })
                            .map(|v| &draft.candidates[v.active_numbers.clone()])
                    } else {
                        draft.candidates.get(..request.first.len())
                    };
                    if !first
                        .is_some_and(|first| request.matches(engine.proof_engine(), permit, first))
                        || selected.index >= request.first.len()
                    {
                        state.take();
                    } else if !selected.expanded {
                        if measuring {
                            polling = request.poll(
                                engine.proof_engine(),
                                permit,
                                self.offline.borrow().options().l2_replacement_slots,
                                || self.next_id(),
                            );
                        }
                        if permit.revocation.is_active() {
                            words = request.words.clone();
                        }
                    }
                }
            } else {
                self.request.take();
            }
            if !measuring || !words.is_empty() {
                candidates.show(&draft, &words, selected, bounds, || self.next_id(), current)?;
            }
            if let (Some(permit), Some(published)) = (permit, candidates.view()) {
                let first = &draft.candidates[published.active_numbers.clone()];
                if !selected.expanded
                    && self.request.borrow().as_ref().is_some_and(|request| {
                        request.first != first || !permit.revocation.is_active()
                    })
                {
                    self.request.take();
                    candidates.show(&draft, &[], selected, bounds, || self.next_id(), current)?;
                } else if current()
                    && selected == Selection::default()
                    && published.current_page == 0
                    && !first.is_empty()
                {
                    if !self.attempted.replace(true) && draft.segment.is_none() {
                        let request = system_l2::Request::start(
                            self.engine.borrow().proof_engine(),
                            &permit,
                            self.next_id(),
                            first,
                        );
                        polling = request.is_some();
                        self.request.replace(request);
                    }
                    if polling {
                        candidates.queue_reflow();
                    }
                }
            }
            if let Some(published) = candidates.view().filter(|_| current()) {
                if let Some(state) = self.current.borrow_mut().as_mut() {
                    state.selection = published.selection;
                    state.safe_selection = Selection {
                        supplement: None,
                        ..published.selection
                    };
                }
            }
            Ok(())
        })();
        if let Err(_error) = result {
            #[cfg(feature = "local-diagnostic")]
            crate::trace(&format!("Layout read unavailable {:08x}", _error.code().0));
            if current() {
                self.request.take();
                candidates.unavailable();
            }
        }
        if !self.busy.get() {
            self.try_retired_cleanup();
        }
    }

    fn finish_is_current(
        &self,
        lease_id: u64,
        epoch: u64,
        expected: Option<u64>,
        layout_ticket: u64,
    ) -> bool {
        self.epoch.get() == epoch
            && (expected.is_none() || self.layout_ticket.get() == layout_ticket)
            && self.current.borrow().as_ref().is_some_and(|state| {
                state.id == lease_id
                    && state.layout_alive.get()
                    && state.candidates.allowed()
                    && state.candidates.view().map(|view| view.view_id) == expected
            })
    }

    fn apply(
        self: &Rc<Self>,
        context: &ITfContext,
        cookie: u32,
        epoch: u64,
        command: Command,
        attempt: &mut crate::transaction::Attempt,
    ) -> Result<()> {
        #[cfg(feature = "local-diagnostic")]
        crate::trace("Edit entered");
        let caret = diagnosed!("Selection failed reason=read", selection(context, cookie))?;
        #[cfg(feature = "local-diagnostic")]
        crate::trace("Selection obtained");
        let document = focused(&self.manager, context).ok_or(E_FAIL)?;
        if !can_edit(&self.manager, context, cookie, &caret) || epoch != self.epoch.get() {
            return Err(E_FAIL.into());
        }
        let caret = if self.current.borrow().is_none() && matches!(command, Command::Key(_, None)) {
            if let Some(retired) = self.take_retired(context) {
                retired.clean(cookie)?;
                let caret = diagnosed!("Selection failed reason=read", selection(context, cookie))?;
                if !can_edit(&self.manager, context, cookie, &caret) || epoch != self.epoch.get() {
                    return Err(E_FAIL.into());
                }
                caret
            } else {
                caret
            }
        } else {
            caret
        };
        #[cfg(feature = "local-diagnostic")]
        crate::trace("Writable target");
        let view = diagnosed!("Anchor failed reason=active-view", unsafe {
            context.GetActiveView()
        })?;
        let owner = diagnosed!("Anchor failed reason=GetWnd", unsafe { view.GetWnd() })?;
        #[cfg(feature = "local-diagnostic")]
        crate::trace(&format!("GetWnd valid={}", !owner.is_invalid()));
        if self.current.borrow().is_none() {
            let Command::Key(key, None) = command else {
                return Ok(());
            };
            let mut offline = self.offline.borrow_mut();
            if !offline.admit_new_composition() {
                diagnostic!("Edit failed reason=offline-resources", E_FAIL);
                return Err(E_FAIL.into());
            }
            let options = offline.options();
            if let Some(Key::Punctuation(value)) = key.with_options(None, options) {
                let text = char::from(value).to_string();
                let (converted, next) = self.punctuation.borrow().punctuation(
                    &text,
                    self.punctuation_mode(options),
                    options.smart_punctuation,
                );
                if text == converted || !unsafe { caret.IsEmpty(cookie)? }.as_bool() {
                    return Err(E_FAIL.into());
                }
                drop(offline);
                if focused(&self.manager, context).is_none()
                    || attempt.enter_write(self.epoch.get()) != Admission::Write
                {
                    return Err(E_FAIL.into());
                }
                let inserted = converted.encode_utf16().collect::<Vec<_>>();
                unsafe { caret.SetText(cookie, 0, &inserted)? };
                attempt.record(Receipt::Applied);
                set_caret(context, cookie, &caret)?;
                if self.epoch.get() == epoch {
                    self.punctuation.replace(next);
                }
                return Ok(());
            }
            if self.mode.is_english() {
                return Err(E_FAIL.into());
            }
            self.engine.borrow_mut().configure(options);
        }
        let (draft, fallback, candidates, current) = {
            let current = self.current.borrow();
            if current
                .as_ref()
                .is_some_and(|item| !item.layout_alive.get() || !item.candidates.allowed())
            {
                return Ok(());
            }
            (
                current.as_ref().map(|item| item.draft.clone()),
                current
                    .as_ref()
                    .map_or(Selection::default(), |item| item.safe_selection),
                current.as_ref().map(|item| item.candidates.clone()),
                current.as_ref().map(|item| {
                    (
                        item.inline.clone(),
                        item.context.clone(),
                        item.view.clone(),
                        item.owner,
                        item.id,
                    )
                }),
            )
        };
        if let Some((inline, target, old_view, old_owner, _)) = &current {
            if *target != *context
                || *old_view != view
                || *old_owner != owner
                || !inline.owns_caret(cookie, &caret, &draft.as_ref().ok_or(E_FAIL)?.raw)?
            {
                return Err(E_FAIL.into());
            }
        }
        // A host can defer or refuse a layout-read notification. Recheck the
        // live anchor for geometry-dependent input, without building a view.
        let needs_anchor = match command {
            Command::Hit(_) => true,
            Command::Key(key, _) => {
                let offline = self.offline.borrow();
                key.with_options(draft.as_deref(), offline.options())
                    .is_some_and(|key| key.needs_anchor(draft.as_deref()))
            }
        };
        let bounds = needs_anchor
            .then(|| anchor(&view, owner, cookie, &caret).ok())
            .flatten();
        // Authorization and ownership probes can call back into the TIP. Read
        // the published version only after the last COM focus/ownership probe.
        if focused(&self.manager, context).is_none()
            || unsafe { context.GetActiveView()? } != view
            || unsafe { view.GetWnd()? } != owner
            || self.epoch.get() != epoch
        {
            return Ok(());
        }
        let candidate_view = candidates.as_ref().and_then(|candidates| candidates.view());
        let expected = match command {
            Command::Key(_, id) => id,
            Command::Hit(hit) => Some(hit.view_id),
        };
        let write_layout_ticket = self.layout_ticket.get();
        if candidate_view.as_ref().map(|view| view.view_id) != expected
            || candidates
                .as_ref()
                .is_some_and(|candidates| !candidates.allowed())
            || self
                .current
                .borrow()
                .as_ref()
                .is_some_and(|item| !item.layout_alive.get())
        {
            return Ok(());
        }
        if needs_anchor
            && !candidate_view
                .as_ref()
                .is_some_and(|view| bounds.is_some_and(|bounds| view.at_anchor(bounds)))
        {
            if let Some(candidates) = &candidates {
                candidates.hide();
            }
            return Ok(());
        }
        let supplement = match command {
            Command::Hit(hit) => match candidate_view.as_ref().and_then(|v| v.validate_hit(hit)) {
                Some(CandidateHitAction::SelectSupplement(token)) => Some(token),
                _ => None,
            },
            Command::Key(Key::Space, _) => {
                candidate_view.as_ref().and_then(|v| v.selection.supplement)
            }
            Command::Key(Key::Number(n), _) => {
                candidate_view.as_ref().and_then(|v| v.supplement_number(n))
            }
            _ => None,
        };
        let mut authority = None;
        let (action, punctuation_after_commit) = if let Some(token) = supplement {
            let Some(permit) = self.permit.borrow().clone() else {
                return Ok(());
            };
            let Some((inline, _, _, _, id)) = &current else {
                return Ok(());
            };
            let published = candidate_view.as_ref().ok_or(E_FAIL)?;
            if !permit.admits(context, owner, inline, cookie)
                || focused(&self.manager, context).is_none()
                || !self.finish_is_current(*id, epoch, expected, write_layout_ticket)
            {
                self.request.take();
                if let Some(candidates) = &candidates {
                    candidates.hide();
                }
                return Ok(());
            }
            let first = &published.draft.candidates[published.active_numbers.clone()];
            let requests = self.request.borrow();
            let Some(request) = requests
                .as_ref()
                .filter(|r| r.matches(self.engine.borrow().proof_engine(), &permit, first))
            else {
                return Ok(());
            };
            let Some(word) = request.words.iter().find(|w| w.token == token) else {
                return Ok(());
            };
            authority = Some(permit);
            (Action::Finish(word.text.clone()), None)
        } else {
            match command {
                Command::Hit(hit) => {
                    let view = candidate_view.as_ref().ok_or(E_FAIL)?;
                    let action = match view.validate_hit(hit).ok_or(E_FAIL)? {
                        CandidateHitAction::Select(index) => Action::Select(index),
                        CandidateHitAction::SelectSupplement(_) => return Err(E_FAIL.into()),
                        CandidateHitAction::ToggleExpanded => {
                            Action::Navigate(view.toggle_expanded().ok_or(E_FAIL)?)
                        }
                    };
                    (action, None)
                }
                Command::Key(key, _) => {
                    let offline = self.offline.borrow();
                    let options = offline.options();
                    match (
                        draft.as_deref(),
                        key.with_options(draft.as_deref(), options),
                    ) {
                        (Some(draft), Some(Key::Punctuation(value))) => {
                            let text = char::from(value).to_string();
                            let mut state = self.punctuation.borrow().clone();
                            let (raw, word) = draft.before_punctuation(
                                candidate_view
                                    .as_ref()
                                    .map_or(fallback.index, |view| view.selection.index),
                            );
                            let raw = std::str::from_utf8(raw).map_err(|_| E_FAIL)?;
                            let structured =
                                state.is_structure_start(&text, raw, options.smart_punctuation);
                            let word = if structured { raw } else { word.ok_or(E_FAIL)? };
                            state.did_commit(word);
                            let (mark, next) = if structured {
                                state.did_commit(&text);
                                (text, state)
                            } else {
                                state.punctuation(
                                    &text,
                                    self.punctuation_mode(options),
                                    options.smart_punctuation,
                                )
                            };
                            (Action::Finish(format!("{word}{mark}")), Some(next))
                        }
                        _ => (
                            keys::plan(
                                draft.as_deref(),
                                key,
                                candidate_view.as_deref(),
                                fallback,
                                &mut self.engine.borrow_mut(),
                                options,
                            )
                            .ok_or(E_FAIL)?,
                            None,
                        ),
                    }
                }
            }
        };
        let action = match action {
            Action::Select(index) => Action::Finish(
                draft
                    .as_ref()
                    .and_then(|draft| draft.candidates.get(index))
                    .ok_or(E_FAIL)?
                    .clone(),
            ),
            other => other,
        };
        match action {
            Action::Finish(text) => {
                let Some((inline, _, _, _, id)) = current else {
                    return Err(E_FAIL.into());
                };
                let text_units: Vec<_> = text.encode_utf16().collect();
                if !inline.replace_if(cookie, &text_units, || {
                    authority.as_ref().is_none_or(|p| {
                        p.revocation.is_active()
                            && self
                                .permit
                                .borrow()
                                .as_ref()
                                .is_some_and(|live| Rc::ptr_eq(live, p))
                    }) && self.finish_is_current(id, epoch, expected, write_layout_ticket)
                        && attempt.enter_write(self.epoch.get()) == Admission::Write
                })? {
                    return Ok(());
                }
                attempt.record(Receipt::Applied);
                // Detach the current composition before crossing a COM boundary again.
                self.layout_ticket.set(self.next_id());
                self.request.take();
                self.engine.borrow_mut().clear_frame();
                let finished = self.current.replace(None);
                // SetText can retire this view reentrantly. Its accepted finish
                // is not abandoned raw, even when Enter kept the raw text.
                let mut retired = self.retired.borrow_mut();
                if retired.as_ref().is_some_and(|retired| retired.id == id) {
                    retired.take();
                }
                drop(retired);
                if let Some(finished) = &finished {
                    finished.candidates.hide();
                }
                inline.move_caret_to_end(context, cookie)?;
                inline.end(cookie)?;
                if self.epoch.get() == epoch {
                    if let Some(state) = punctuation_after_commit {
                        self.punctuation.replace(state);
                    } else {
                        self.punctuation.borrow_mut().did_commit(&text);
                    }
                }
                drop(finished);
            }
            Action::Navigate(selected) => {
                if attempt.enter_write(self.epoch.get()) != Admission::Write {
                    return Ok(());
                }
                self.layout_ticket.set(self.next_id());
                let mut request = self.request.borrow_mut();
                if request
                    .as_ref()
                    .is_some_and(|r| r.words.is_empty() || selected.index >= r.first.len())
                {
                    request.take();
                } else if selected.expanded {
                    if let Some(r) = request.as_mut() {
                        for word in &mut r.words {
                            word.token = self.next_id();
                        }
                    }
                }
                drop(request);
                if let Some(state) = self.current.borrow_mut().as_mut() {
                    state.selection = selected;
                }
                candidates.ok_or(E_FAIL)?.hide();
                attempt.record(Receipt::Applied);
            }
            Action::Update(draft) => {
                self.request.take();
                self.attempted.set(false);
                if self.permit.borrow().is_none() {
                    self.engine.borrow_mut().clear_frame();
                }
                let draft = Rc::new(draft);
                self.layout_ticket.set(self.next_id());
                let state = if current.is_some() {
                    None
                } else {
                    // Resolve UI permissions and geometry before taking the first key.
                    anchor(&view, owner, cookie, &caret)?;
                    #[cfg(feature = "local-diagnostic")]
                    crate::trace("Anchor obtained");
                    let id = self.next_id();
                    let runtime = Rc::downgrade(self);
                    let candidates =
                        Candidates::start(&self.manager, document, owner, move |command| {
                            if let Some(runtime) = runtime.upgrade() {
                                runtime.popup_command(id, command);
                            }
                        })?;
                    if focused(&self.manager, context).is_none() || epoch != self.epoch.get() {
                        diagnostic!("Candidates failed reason=stale-target", E_FAIL);
                        return Err(E_FAIL.into());
                    }
                    diagnostic!("Candidates registered");
                    let source: ITfSource =
                        diagnosed!("Layout failed reason=source", context.cast())?;
                    let layout_alive = Rc::new(Cell::new(true));
                    let sink: ITfTextLayoutSink = Layout {
                        runtime: Rc::downgrade(self),
                        id,
                        context_identity: context.as_raw() as usize,
                        view_identity: view.as_raw() as usize,
                        alive: layout_alive.clone(),
                        _object: crate::com::Object::new(),
                    }
                    .into();
                    let listener = diagnosed!("Layout failed reason=advise-sink", unsafe {
                        source.AdviseSink(&ITfTextLayoutSink::IID, &sink)
                    })?;
                    let layout = LayoutSubscription(source, listener);
                    if epoch != self.epoch.get() || focused(&self.manager, context).is_none() {
                        diagnostic!("Layout failed reason=stale-target", E_FAIL);
                        return Err(E_FAIL.into());
                    }
                    if unsafe { context.GetActiveView()? } != view
                        || unsafe { view.GetWnd()? } != owner
                        || !candidates.allowed()
                        || epoch != self.epoch.get()
                    {
                        diagnostic!("Layout failed reason=view-or-permission", E_FAIL);
                        return Err(E_FAIL.into());
                    }
                    let inline = diagnosed!(
                        "Layout failed reason=start-composition",
                        Inline::start(context, cookie, &caret)
                    )?;
                    Some(Current {
                        context: context.clone(),
                        view: view.clone(),
                        owner,
                        inline,
                        draft: draft.clone(),
                        selection: Selection::default(),
                        safe_selection: Selection::default(),
                        id,
                        layout_alive,
                        candidates: Rc::new(candidates),
                        _layout: layout,
                    })
                };
                let inline = state
                    .as_ref()
                    .map(|state| state.inline.clone())
                    .or_else(|| current.as_ref().map(|(inline, ..)| inline.clone()))
                    .ok_or(E_FAIL)?;
                if let Some(candidates) = &candidates {
                    candidates.hide();
                }
                let update = (|| -> Result<()> {
                    if focused(&self.manager, context).is_none()
                        || unsafe { context.GetActiveView()? } != view
                        || unsafe { view.GetWnd()? } != owner
                        || epoch != self.epoch.get()
                        || state
                            .as_ref()
                            .or(self.current.borrow().as_ref())
                            .is_some_and(|state| !state.candidates.allowed())
                        || self
                            .current
                            .borrow()
                            .as_ref()
                            .is_some_and(|state| !state.layout_alive.get())
                    {
                        return Err(E_FAIL.into());
                    }
                    let raw_units: Vec<_> = draft.raw.iter().map(|&unit| u16::from(unit)).collect();
                    if !inline.replace_if(cookie, &raw_units, || {
                        state
                            .as_ref()
                            .or(self.current.borrow().as_ref())
                            .is_some_and(|state| {
                                state.layout_alive.get() && state.candidates.allowed()
                            })
                            && attempt.enter_write(self.epoch.get()) == Admission::Write
                    })? {
                        return Err(E_FAIL.into());
                    }
                    // A matching destroy can happen inside SetText. Only an
                    // accepted write supplies a new exact raw for old-range cleanup.
                    if let Some(retired) = self.retired.borrow_mut().as_mut() {
                        if current
                            .as_ref()
                            .is_some_and(|(_, _, _, _, id)| *id == retired.id)
                        {
                            retired.draft = draft.clone();
                        }
                    }
                    if let Some((_, _, _, _, id)) = &current {
                        if let Some(current) = self
                            .current
                            .borrow_mut()
                            .as_mut()
                            .filter(|current| current.id == *id)
                        {
                            current.draft = draft.clone();
                            current.selection = Selection::default();
                            current.safe_selection = Selection::default();
                        }
                    }
                    attempt.record(Receipt::Applied);
                    if epoch == self.epoch.get()
                        && state.as_ref().is_none_or(|state| state.layout_alive.get())
                    {
                        inline.move_caret_to_end(context, cookie)?;
                    }
                    if let Some(state) = state
                        .as_ref()
                        .filter(|state| !state.layout_alive.get() || epoch != self.epoch.get())
                    {
                        RetiredInline {
                            id: state.id,
                            context: context.clone(),
                            inline: inline.clone(),
                            draft: draft.clone(),
                        }
                        .clean(cookie)?;
                    }
                    Ok(())
                })();
                if let Err(error) = update {
                    if state.is_some() {
                        let _ = inline.end(cookie);
                    }
                    return Err(error);
                }
                if let Some(state) = state {
                    if state.layout_alive.get() && epoch == self.epoch.get() {
                        self.current.replace(Some(state));
                    }
                }
            }
            Action::Select(_) => unreachable!(),
        }
        // Keep immediate L1 presentation when the host has a layout under this
        // lock. Chromium may need the follow-up read after SetText invalidates it.
        if self.epoch.get() == epoch && self.current.borrow().is_some() {
            self.publish_layout(context, cookie, epoch, self.layout_ticket.get());
        }
        Ok(())
    }
}

fn anchor(
    view: &ITfContextView,
    owner: HWND,
    cookie: u32,
    range: &windows::Win32::UI::TextServices::ITfRange,
) -> Result<RECT> {
    let mut bounds = RECT::default();
    let mut clipped = BOOL(0);
    diagnosed!("Anchor failed reason=GetTextExt", unsafe {
        view.GetTextExt(cookie, range, &mut bounds, &mut clipped)
    })?;
    caret_anchor(bounds, clipped.as_bool(), |rect| {
        crate::dpi::physical_rect(owner, rect)
    })
}

fn caret_anchor(
    mut bounds: RECT,
    clipped: bool,
    convert: impl FnOnce(RECT) -> Result<RECT>,
) -> Result<RECT> {
    if clipped {
        diagnostic!("Anchor failed reason=clipped", E_FAIL);
        return Err(E_FAIL.into());
    }
    if bounds.bottom <= bounds.top || bounds.right < bounds.left {
        diagnostic!("Anchor failed reason=invalid-rect", E_FAIL);
        return Err(E_FAIL.into());
    }
    // MonitorFromRect needs nonempty geometry even for a zero-width caret.
    bounds.right = bounds.right.max(bounds.left.saturating_add(1));
    diagnosed!("Anchor failed reason=physical-rect", convert(bounds))
}

fn switch_key(input: WPARAM) -> Option<ModeSwitchKey> {
    match input.0 {
        0x10 | 0xA0 | 0xA1 => Some(ModeSwitchKey::Shift),
        0x11 | 0xA2 | 0xA3 => Some(ModeSwitchKey::Control),
        0x14 => Some(ModeSwitchKey::CapsLock),
        _ => None,
    }
}

fn other_modifier_pressed(except: ModeSwitchKey) -> bool {
    [0x10, 0x11, 0x12, 0x5B, 0x5C]
        .into_iter()
        .filter(|key| switch_key(WPARAM(*key as usize)) != Some(except))
        .any(|key| unsafe { GetKeyState(key) } < 0)
}

pub(crate) fn decode(input: WPARAM) -> Option<Key> {
    let pressed = |key| unsafe { GetKeyState(key) } < 0;
    if [0x11, 0x12, 0x5B, 0x5C].into_iter().any(pressed) {
        return None;
    }
    if pressed(0x10) && input.0 == 0x09 {
        return Some(Key::Previous);
    }
    if pressed(0x10) {
        // Translate only ASCII punctuation, using the active layout. Do not
        // consume dead keys or mutate Windows' keyboard-buffer state.
        let vk = u32::try_from(input.0).ok()?;
        let layout = unsafe { GetKeyboardLayout(0) };
        let scan = unsafe { MapVirtualKeyExW(vk, MAPVK_VK_TO_VSC, Some(layout)) };
        let mut state = [0; 256];
        state[0x10] = 0x80;
        let mut units = [0; 4];
        let count = unsafe { ToUnicodeEx(vk, scan, &state, &mut units, 0x04, Some(layout)) };
        let value = u8::try_from(units[0]).ok()?;
        return (count == 1 && value.is_ascii_punctuation()).then_some(Key::Punctuation(value));
    }
    Some(match input.0 {
        0x20 => Key::Space,
        0x0D => Key::Enter,
        0x1B => Key::Escape,
        0x08 => Key::Backspace,
        0x09 | 0x27 => Key::Next,
        0x25 => Key::Previous,
        0x26 => Key::Up,
        0x28 => Key::Down,
        0x22 => Key::PageForward,
        0x21 => Key::PageBackward,
        key => {
            let mapped = unsafe {
                MapVirtualKeyExW(
                    u32::try_from(key).ok()?,
                    MAPVK_VK_TO_CHAR,
                    Some(GetKeyboardLayout(0)),
                )
            };
            match mapped {
                0x41..=0x5A if unsafe { GetKeyState(0x14) } & 1 == 0 => {
                    Key::Letter((mapped as u8).to_ascii_lowercase())
                }
                0x30 => Key::Number(10),
                0x31..=0x39 => Key::Number((mapped - 0x30) as usize),
                0x27 => Key::Letter(b'\''),
                _ if u8::try_from(mapped).is_ok_and(|value| value.is_ascii_punctuation()) => {
                    Key::Punctuation(mapped as u8)
                }
                _ => return None,
            }
        }
    })
}

#[cfg(test)]
#[path = "runtime_tests.rs"]
mod tests;
