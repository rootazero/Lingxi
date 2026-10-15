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
