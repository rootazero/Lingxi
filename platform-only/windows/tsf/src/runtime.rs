use crate::{
    candidate::Candidates,
    composition::{selection, set_caret, Inline},
    dictionary,
    edit_session::{request_layout_read, request_write},
    keys::{self, Action, Draft, Key},
    l1::LocalPinyin,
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
            ITfThreadMgr, TfLayoutCode, TF_E_NOLAYOUT, TF_LC_CHANGE, TF_LC_DESTROY,
        },
    },
};
use windows_core::{implement, Interface, Ref, Result, BOOL};

pub(crate) struct Runtime {
    manager: ITfThreadMgr,
    client: u32,
    engine: RefCell<LocalPinyin>,
    offline: RefCell<Refresh>,
    current: RefCell<Option<Current>>,
    epoch: Cell<u64>,
    busy: Cell<bool>,
    enabled: Cell<bool>,
    english_mode: Cell<bool>,
    switch_press: Cell<Option<ModeSwitchKey>>,
    punctuation: RefCell<PunctuationState>,
}

struct Current {
    context: ITfContext,
    view: ITfContextView,
    owner: HWND,
    inline: Inline,
    draft: Draft,
    candidates: Rc<Candidates>,
    _layout: LayoutSubscription,
}

struct LayoutSubscription(ITfSource, u32);

impl Drop for LayoutSubscription {
    fn drop(&mut self) {
        let _ = unsafe { self.0.UnadviseSink(self.1) };
    }
}

#[implement(ITfTextLayoutSink)]
struct Layout(Weak<Runtime>, crate::com::Object);

impl ITfTextLayoutSink_Impl for Layout_Impl {
    fn OnLayoutChange(
        &self,
        context: Ref<ITfContext>,
        code: TfLayoutCode,
        view: Ref<ITfContextView>,
    ) -> Result<()> {
        let (Some(runtime), Some(context), Some(view)) =
            (self.0.upgrade(), context.as_ref(), view.as_ref())
        else {
            return Ok(());
        };
        let candidates = runtime
            .current
            .borrow()
            .as_ref()
            .filter(|current| current.context == *context && current.view == *view)
            .map(|current| current.candidates.clone());
        if let Some(candidates) = candidates {
            if code == TF_LC_CHANGE {
                runtime.refresh_layout(context, runtime.epoch.get());
            }
            if code == TF_LC_DESTROY {
                candidates.hide();
            }
        }
        Ok(())
    }
}

impl Runtime {
    pub fn load(manager: ITfThreadMgr, client: u32) -> Option<Rc<Self>> {
        let root = dictionary::user_root()?;
        let initial = lingxi_windows_offline_settings::load(&root).ok()?;
        let engine = dictionary::load(&root, &initial)?;
        let offline = Refresh::start(root, initial).ok()?;
        Some(Rc::new(Self {
            manager,
            client,
            engine: RefCell::new(engine),
            offline: RefCell::new(offline),
            current: RefCell::new(None),
            epoch: Cell::new(0),
            busy: Cell::new(false),
            enabled: Cell::new(true),
            english_mode: Cell::new(false),
            switch_press: Cell::new(None),
            punctuation: RefCell::default(),
        }))
    }

    pub fn invalidate(&self) {
        self.epoch.set(self.epoch.get().wrapping_add(1));
        self.switch_press.set(None);
        self.punctuation.borrow_mut().reset_session();
        let previous = self.current.replace(None);
        if let Some(previous) = previous {
            // Drop UI immediately. Only remove text if the live original range and its
            // exact raw composition still match within a synchronous original-context lock.
            let Current {
                context,
                inline,
                draft,
                candidates,
                ..
            } = previous;
            drop(candidates);
            let edit = context.clone();
            request_write(&context, self.client, self.epoch.get(), move |cookie, _| {
                if !inline.matches_raw(cookie, &draft.raw)? {
                    return Ok(());
                }
                inline.replace(cookie, &[])?;
                inline.move_caret_to_end(&edit, cookie)?;
                inline.end(cookie)
            });
        }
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
                runtime.english_mode.set(!runtime.english_mode.get());
                runtime.punctuation.borrow_mut().reset_session();
            }
            Ok(())
        });
        // Let Windows receive the modifier release too.
        false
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
        if if self.english_mode.get() {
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
        if !self.enabled.get() || self.busy.get() || focused(&self.manager, context).is_none() {
            return false;
        }
        let current = self.current.borrow();
        if current
            .as_ref()
            .is_some_and(|current| current.context != *context)
        {
            return false;
        }
        let draft = current.as_ref().map(|current| &current.draft);
        let offline = self.offline.borrow();
        let accepts = |options: &OfflineOptions| match key.with_options(draft, options) {
            Some(Key::Punctuation(value)) => match draft {
                Some(draft) => {
                    draft.candidates.get(draft.highlighted).is_some()
                        || self.punctuation.borrow().is_structure_start(
                            &char::from(value).to_string(),
                            std::str::from_utf8(&draft.raw).unwrap_or_default(),
                            options.smart_punctuation,
                        )
                }
                None => self.accepts_punctuation(value, options),
            },
            Some(key) if !self.english_mode.get() => key.accepts(draft),
            _ => false,
        };
        if current.is_some() {
            accepts(offline.options())
        } else {
            offline
                .preview_options()
                .is_some_and(|options| accepts(&options))
        }
    }

    pub fn key(self: &Rc<Self>, context: &ITfContext, key: Key) -> bool {
        if !self.test(context, key) || self.busy.replace(true) {
            return false;
        }
        struct Reset<'a>(&'a Cell<bool>);
        impl Drop for Reset<'_> {
            fn drop(&mut self) {
                self.0.set(false);
            }
        }
        let _reset = Reset(&self.busy);
        let epoch = self.epoch.get();
        let runtime = self.clone();
        let edit = context.clone();
        let result = request_write(context, self.client, epoch, move |cookie, attempt| {
            let status = runtime.apply(&edit, cookie, epoch, key, attempt);
            if let Err(_error) = &status {
                #[cfg(feature = "local-diagnostic")]
                crate::trace(&format!("Edit error {:08x}", _error.code().0));
                runtime.invalidate();
            }
            status
        });
        #[cfg(feature = "local-diagnostic")]
        crate::trace(&format!("Edit result {result:?}"));
        match result {
            Completion::Forward => false,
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
        if self.epoch.get() != epoch || self.current.borrow().is_none() {
            return;
        }
        let runtime = Rc::downgrade(self);
        let context_for_read = context.clone();
        request_layout_read(context, self.client, move |cookie| {
            let Some(runtime) = runtime.upgrade() else {
                return Ok(());
            };
            let context = context_for_read;
            if runtime.epoch.get() != epoch || focused(&runtime.manager, &context).is_none() {
                return Ok(());
            }
            let snapshot = runtime
                .current
                .borrow()
                .as_ref()
                .filter(|current| current.context == context)
                .map(|current| {
                    (
                        current.inline.clone(),
                        current.view.clone(),
                        current.draft.clone(),
                        current.candidates.clone(),
                    )
                });
            let Some((inline, view, draft, candidates)) = snapshot else {
                return Ok(());
            };
            let caret = selection(&context, cookie)?;
            if !can_edit(&runtime.manager, &context, cookie, &caret)
                || !inline.owns_caret(cookie, &caret, &draft.raw)?
                || runtime.epoch.get() != epoch
            {
                candidates.hide();
                return Ok(());
            }
            match anchor(&view, cookie, &caret) {
                Ok(bounds) => candidates.show(&draft, bounds),
                Err(_error) => {
                    #[cfg(feature = "local-diagnostic")]
                    crate::trace(&format!("Layout read unavailable {:08x}", _error.code().0));
                    candidates.hide();
                    Ok(())
                }
            }
        });
    }

    fn apply(
        self: &Rc<Self>,
        context: &ITfContext,
        cookie: u32,
        epoch: u64,
        key: Key,
        attempt: &mut crate::transaction::Attempt,
    ) -> Result<()> {
        #[cfg(feature = "local-diagnostic")]
        crate::trace("Edit entered");
        let caret = selection(context, cookie)?;
        #[cfg(feature = "local-diagnostic")]
        crate::trace("Selection obtained");
        let document = focused(&self.manager, context).ok_or(E_FAIL)?;
        if !can_edit(&self.manager, context, cookie, &caret) || epoch != self.epoch.get() {
            return Err(E_FAIL.into());
        }
        #[cfg(feature = "local-diagnostic")]
        crate::trace("Writable target");
        let view = unsafe { context.GetActiveView()? };
        let owner = unsafe { view.GetWnd()? };
        if self.current.borrow().is_none() {
            let mut offline = self.offline.borrow_mut();
            if !offline.admit_new_composition() {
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
            if self.english_mode.get() {
                return Err(E_FAIL.into());
            }
            self.engine.borrow_mut().configure(options);
        }
        let (action, current, punctuation_after_commit) = {
            let current = self.current.borrow();
            let offline = self.offline.borrow();
            let options = offline.options();
            let draft = current.as_ref().map(|item| &item.draft);
            let (action, punctuation_after_commit) = match (draft, key.with_options(draft, options))
            {
                (Some(draft), Some(Key::Punctuation(value))) => {
                    let text = char::from(value).to_string();
                    let mut state = self.punctuation.borrow().clone();
                    let raw = std::str::from_utf8(&draft.raw).map_err(|_| E_FAIL)?;
                    let structured =
                        state.is_structure_start(&text, raw, options.smart_punctuation);
                    let word = if structured {
                        raw
                    } else {
                        draft.candidates.get(draft.highlighted).ok_or(E_FAIL)?
                    };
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
                    keys::plan(draft, key, &mut self.engine.borrow_mut(), options).ok_or(E_FAIL)?,
                    None,
                ),
            };
            // Clone only what is needed for the range checks, not the UI lease.
            (
                action,
                current.as_ref().map(|item| {
                    (
                        item.inline.clone(),
                        item.draft.raw.clone(),
                        item.context.clone(),
                        item.view.clone(),
                        item.owner,
                    )
                }),
                punctuation_after_commit,
            )
        };
        if let Some((inline, raw, target, old_view, old_owner)) = &current {
            if *target != *context
                || *old_view != view
                || *old_owner != owner
                || !inline.owns_caret(cookie, &caret, raw)?
            {
                return Err(E_FAIL.into());
            }
        }
        match action {
            Action::Finish(text) => {
                let Some((inline, ..)) = current else {
                    return Err(E_FAIL.into());
                };
                if focused(&self.manager, context).is_none()
                    || attempt.enter_write(self.epoch.get()) != Admission::Write
                {
                    return Err(E_FAIL.into());
                }
                inline.replace(cookie, &text.encode_utf16().collect::<Vec<_>>())?;
                attempt.record(Receipt::Applied);
                // Remove the old draft before crossing the COM boundary again. A closing
                // failure after a confirmed write must not retry or erase the commit.
                let finished = self.current.replace(None);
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
            action @ (Action::Highlight(_) | Action::Update(_)) => {
                let (draft, changes_raw) = match action {
                    Action::Highlight(draft) => (draft, false),
                    Action::Update(draft) => (draft, true),
                    Action::Finish(_) => unreachable!(),
                };
                let mut state = if let Some((_, ..)) = current {
                    self.current.replace(None).ok_or(E_FAIL)?
                } else {
                    // Resolve UI permissions and geometry before taking the first key.
                    anchor(&view, cookie, &caret)?;
                    #[cfg(feature = "local-diagnostic")]
                    crate::trace("Anchor obtained");
                    let candidates =
                        Candidates::start(&self.manager, document, owner, draft.clone())?;
                    if epoch != self.epoch.get() || focused(&self.manager, context).is_none() {
                        return Err(E_FAIL.into());
                    }
                    #[cfg(feature = "local-diagnostic")]
                    crate::trace("Candidates registered");
                    let source: ITfSource = context.cast()?;
                    let sink: ITfTextLayoutSink =
                        Layout(Rc::downgrade(self), crate::com::Object::new()).into();
                    let listener = unsafe { source.AdviseSink(&ITfTextLayoutSink::IID, &sink)? };
                    let layout = LayoutSubscription(source, listener);
                    if epoch != self.epoch.get() || focused(&self.manager, context).is_none() {
                        return Err(E_FAIL.into());
                    }
                    let inline = Inline::start(context, cookie, &caret)?;
                    Current {
                        context: context.clone(),
                        view: view.clone(),
                        owner,
                        inline,
                        draft: draft.clone(),
                        candidates: Rc::new(candidates),
                        _layout: layout,
                    }
                };
                let mut update = || -> Result<()> {
                    if epoch != self.epoch.get()
                        || focused(&self.manager, context).is_none()
                        || attempt.enter_write(self.epoch.get()) != Admission::Write
                    {
                        return Err(E_FAIL.into());
                    }
                    if changes_raw {
                        state.inline.replace(
                            cookie,
                            &draft
                                .raw
                                .iter()
                                .map(|&unit| u16::from(unit))
                                .collect::<Vec<_>>(),
                        )?;
                        attempt.record(Receipt::Applied);
                        state.inline.move_caret_to_end(context, cookie)?;
                    }
                    if epoch != self.epoch.get() {
                        return Err(E_FAIL.into());
                    }
                    // Chromium invalidates its layout on SetText and may not make
                    // the new caret available until this edit lock is released.
                    // Keep the composition, never abandon it on transient layout.
                    match anchor(&view, cookie, &caret) {
                        Ok(bounds) => state.candidates.show(&draft, bounds)?,
                        Err(error) if error.code() == TF_E_NOLAYOUT => state.candidates.hide(),
                        Err(error) => return Err(error),
                    }
                    if epoch != self.epoch.get() {
                        return Err(E_FAIL.into());
                    }
                    attempt.record(Receipt::Applied);
                    Ok(())
                };
                if let Err(error) = (update)() {
                    // Do not write a second time after an uncertain mutation, or to a new
                    // target. Release the composition without retrying that key.
                    let _ = state.inline.end(cookie);
                    return Err(error);
                }
                state.draft = draft;
                self.current.replace(Some(state));
            }
        }
        Ok(())
    }
}

fn anchor(
    view: &ITfContextView,
    cookie: u32,
    range: &windows::Win32::UI::TextServices::ITfRange,
) -> Result<RECT> {
    let mut bounds = RECT::default();
    let mut clipped = BOOL(0);
    unsafe { view.GetTextExt(cookie, range, &mut bounds, &mut clipped)? };
    if clipped.as_bool() || bounds.bottom <= bounds.top || bounds.right < bounds.left {
        return Err(E_FAIL.into());
    }
    // MonitorFromRect needs nonempty geometry even for a zero-width caret.
    bounds.right = bounds.right.max(bounds.left.saturating_add(1));
    Ok(bounds)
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
