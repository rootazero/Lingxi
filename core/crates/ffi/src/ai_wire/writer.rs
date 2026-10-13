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
    let mut measure = Writer {
        output: None,
        length: 0,
        cap,
    };
    measure.u32(SCHEMA)?;
    record(&mut measure)?;
    let mut writer = Writer {
        output: Some(Vec::with_capacity(measure.length)),
        length: 0,
        cap,
    };
    writer.u32(SCHEMA)?;
    record(&mut writer)?;
    writer.output.ok_or(WireError::Header)
}
