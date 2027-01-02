use std::cell::Cell;
use std::mem::ManuallyDrop;
use std::rc::Rc;
use windows::Win32::Foundation::{E_FAIL, E_UNEXPECTED};
use windows::Win32::UI::TextServices::{
    ITfComposition, ITfCompositionSink, ITfCompositionSink_Impl, ITfContext, ITfContextComposition,
    ITfRange, TF_ANCHOR_END, TF_DEFAULT_SELECTION, TF_SELECTION,
};
use windows_core::{implement, Interface, Ref, Result};

#[implement(ITfCompositionSink)]
struct Lifetime(Rc<Cell<bool>>);

impl ITfCompositionSink_Impl for Lifetime_Impl {
    fn OnCompositionTerminated(&self, _: u32, _: Ref<ITfComposition>) -> Result<()> {
        self.0.set(false);
        Ok(())
    }
}

pub(crate) const MAX_RAW: usize = 48;

pub(crate) fn selection(context: &ITfContext, cookie: u32) -> Result<ITfRange> {
    let mut selected = [TF_SELECTION::default()];
    let mut count = 0;
    let result =
        unsafe { context.GetSelection(cookie, TF_DEFAULT_SELECTION, &mut selected, &mut count) };
    let range = unsafe { ManuallyDrop::take(&mut selected[0].range) };
    result?;
    if count != 1 {
        return Err(E_FAIL.into());
    }
    range.ok_or_else(|| E_UNEXPECTED.into())
}

pub(crate) fn set_caret(context: &ITfContext, cookie: u32, range: &ITfRange) -> Result<()> {
    let caret = unsafe { range.Clone()? };
    unsafe { caret.Collapse(cookie, TF_ANCHOR_END)? };
    let mut selected = [TF_SELECTION {
        range: ManuallyDrop::new(Some(caret)),
        ..Default::default()
    }];
    let result = unsafe { context.SetSelection(cookie, &selected) };
    unsafe { ManuallyDrop::drop(&mut selected[0].range) };
    result
}

#[derive(Clone)]
pub(crate) struct Inline(ITfComposition, Rc<Cell<bool>>);

impl Inline {
    pub fn start(context: &ITfContext, cookie: u32, caret: &ITfRange) -> Result<Self> {
        if !unsafe { caret.IsEmpty(cookie)? }.as_bool() {
            return Err(E_FAIL.into());
        }
        let container: ITfContextComposition = context.cast()?;
        let active = Rc::new(Cell::new(true));
        let sink: ITfCompositionSink = Lifetime(active.clone()).into();
        let composition = unsafe { container.StartComposition(cookie, caret, &sink)? };
        Ok(Self(composition, active))
    }

    pub fn owns_caret(&self, cookie: u32, caret: &ITfRange, raw: &[u8]) -> Result<bool> {
        if !self.1.get() {
            return Ok(false);
        }
        let range = unsafe { self.0.GetRange()? };
        if !unsafe { caret.IsEmpty(cookie)? }.as_bool()
            || unsafe { caret.CompareStart(cookie, &range, TF_ANCHOR_END)? } != 0
            || raw.len() > MAX_RAW
        {
            return Ok(false);
        }
        self.matches_raw(cookie, raw)
    }

    pub fn matches_raw(&self, cookie: u32, raw: &[u8]) -> Result<bool> {
        if !self.1.get() || raw.len() > MAX_RAW {
            return Ok(false);
        }
        let range = unsafe { self.0.GetRange()? };
        // Only compare the current owned composition, never surrounding text.
        let mut text = [0; MAX_RAW + 1];
        let mut count = 0;
        unsafe { range.GetText(cookie, 0, &mut text, &mut count)? };
        Ok(count as usize == raw.len()
            && text
                .iter()
                .zip(raw)
                .all(|(&unit, &ascii)| unit == u16::from(ascii)))
    }

    pub fn range(&self) -> Result<ITfRange> {
        unsafe { self.0.GetRange() }
    }

    pub fn is_live(&self) -> bool {
        self.1.get()
    }

    pub fn replace(&self, cookie: u32, text: &[u16]) -> Result<()> {
        if self.replace_if(cookie, text, || true)? {
            Ok(())
        } else {
            Err(E_FAIL.into())
        }
    }

    pub fn replace_if(
        &self,
        cookie: u32,
        text: &[u16],
        admit: impl FnOnce() -> bool,
    ) -> Result<bool> {
        if !self.is_live() {
            return Ok(false);
        }
        // GetRange is another COM boundary; check current authority afterwards,
        // immediately before entering the write and issuing SetText.
        let range = unsafe { self.0.GetRange()? };
        if !self.is_live() || !admit() {
            return Ok(false);
        }
        unsafe { range.SetText(cookie, 0, text)? };
        Ok(true)
    }

    pub fn move_caret_to_end(&self, context: &ITfContext, cookie: u32) -> Result<()> {
        let range = unsafe { self.0.GetRange()? };
        set_caret(context, cookie, &range)
    }

    pub fn end(&self, cookie: u32) -> Result<()> {
        unsafe { self.0.EndComposition(cookie) }
    }
}
