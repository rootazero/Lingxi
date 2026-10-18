//! 两遍写入：先 checked 计量（不分配），预算通过后一次预留。
use super::{ALIGNMENT, SCHEMA, WireError};

pub(super) struct Writer {
    output: Option<Vec<u8>>,
    length: usize,
    cap: usize,
}
impl Writer {
    pub(super) fn bytes(&mut self, bytes: &[u8]) -> Result<(), WireError> {
        let length = self
            .length
            .checked_add(bytes.len())
            .ok_or(WireError::Overflow)?;
        if length > self.cap {
            return Err(WireError::Capacity);
        }
        if let Some(output) = &mut self.output {
            output.extend_from_slice(bytes);
        }
        self.length = length;
        Ok(())
    }
    pub(super) fn u8(&mut self, value: u8) -> Result<(), WireError> {
        self.bytes(&[value])
    }
    pub(super) fn u32(&mut self, value: u32) -> Result<(), WireError> {
        self.bytes(&value.to_le_bytes())
    }
    pub(super) fn u64(&mut self, value: u64) -> Result<(), WireError> {
        self.bytes(&value.to_le_bytes())
    }
    pub(super) fn count(&mut self, value: usize) -> Result<(), WireError> {
        self.u32(u32::try_from(value).map_err(|_| WireError::Overflow)?)
    }
    pub(super) fn string(&mut self, value: &str) -> Result<(), WireError> {
        self.count(value.len())?;
        self.bytes(value.as_bytes())?;
        let padding = (ALIGNMENT - value.len() % ALIGNMENT) % ALIGNMENT;
        for _ in 0..padding {
            self.u8(0)?;
        }
        Ok(())
    }
    pub(super) fn optional_v2<T>(
        &mut self,
        value: &Option<T>,
        encode: impl FnOnce(&mut Self, &T) -> Result<(), WireError>,
    ) -> Result<(), WireError> {
        match value {
            Some(value) => {
                self.u32(1)?;
                encode(self, value)
            }
            None => self.u32(0),
        }
    }
    pub(super) fn bytes_v2(&mut self, value: &[u8]) -> Result<(), WireError> {
        self.count(value.len())?;
        self.bytes(value)?;
        for _ in 0..((ALIGNMENT - value.len() % ALIGNMENT) % ALIGNMENT) {
            self.u8(0)?;
        }
        Ok(())
    }
    pub(super) fn optional<T>(
        &mut self,
        value: &Option<T>,
        encode: impl FnOnce(&mut Self, &T) -> Result<(), WireError>,
    ) -> Result<(), WireError> {
        match value {
            Some(value) => {
                self.u8(1)?;
                encode(self, value)
            }
            None => self.u8(0),
        }
    }
    /// UTF-8 string with explicit per-call byte cap (rejects > cap before writing).
    pub(super) fn string_bounded(&mut self, value: &str, cap: usize) -> Result<(), WireError> {
        if value.len() > cap {
            return Err(WireError::Capacity);
        }
        self.string(value)
    }
    /// 32-byte digest writer; length is fixed so no count prefix.
    pub(super) fn digest(&mut self, value: &[u8; 32]) -> Result<(), WireError> {
        self.bytes(value)
    }
    /// 16-byte (start:u64, end:u64) writer.
    pub(super) fn byte_span(
        &mut self,
        span: &format::ai_contract::ByteSpan,
    ) -> Result<(), WireError> {
        self.u64(span.start)?;
        self.u64(span.end)
    }
    /// `u32(len) + items + 0-pad to ALIGNMENT`. Fails closed on `len > cap`.
    pub(super) fn list_bounded<T>(
        &mut self,
        items: &[T],
        cap: usize,
        encode: impl FnMut(&mut Self, &T) -> Result<(), WireError>,
    ) -> Result<(), WireError> {
        if items.len() > cap {
            return Err(WireError::Capacity);
        }
        self.count(items.len())?;
        let mut encode = encode;
        for item in items {
            encode(self, item)?;
        }
        let padding = (ALIGNMENT - items.len() % ALIGNMENT) % ALIGNMENT;
        for _ in 0..padding {
            self.u8(0)?;
        }
        Ok(())
    }
}

impl Writer {
    /// Construct a measure-only writer (no allocation). Use to compute wire size first.
    pub(super) fn new_measure(cap: usize) -> Self {
        Self {
            output: None,
            length: 0,
            cap,
        }
    }
    /// Construct a writer that allocates a buffer of exactly `expected` bytes.
    pub(super) fn new_alloc(cap: usize, expected: usize) -> Self {
        Self {
            output: Some(Vec::with_capacity(expected)),
            length: 0,
            cap,
        }
    }
    pub(super) fn length(&self) -> usize {
        self.length
    }
    pub(super) fn into_bytes(self) -> Result<Vec<u8>, WireError> {
        self.output.ok_or(WireError::Header)
    }
}

pub(super) fn encode(
    cap: usize,
    record: impl Fn(&mut Writer) -> Result<(), WireError>,
) -> Result<Vec<u8>, WireError> {
    encode_header(cap, &[SCHEMA], record)
}

pub(super) fn encode_v2(
    cap: usize,
    tag: u32,
    record: impl Fn(&mut Writer) -> Result<(), WireError>,
) -> Result<Vec<u8>, WireError> {
    encode_header(cap, &[ai::V2_SCHEMA, tag], record)
}

fn encode_header(
    cap: usize,
    header: &[u32],
    record: impl Fn(&mut Writer) -> Result<(), WireError>,
) -> Result<Vec<u8>, WireError> {
    let mut measure = Writer {
        output: None,
        length: 0,
        cap,
    };
    for value in header {
        measure.u32(*value)?;
    }
    record(&mut measure)?;
    let mut writer = Writer {
        output: Some(Vec::with_capacity(measure.length)),
        length: 0,
        cap,
    };
    for value in header {
        writer.u32(*value)?;
    }
    record(&mut writer)?;
    writer.output.ok_or(WireError::Header)
}
