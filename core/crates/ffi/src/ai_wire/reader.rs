//! 有界 LE reader；所有范围以 checked 运算和 get 检查。
use super::{ALIGNMENT, SCHEMA, U32_BYTES, U64_BYTES, WireError};

pub(super) struct Reader<'a> {
    bytes: &'a [u8],
    position: usize,
}
impl<'a> Reader<'a> {
    pub(super) fn new(bytes: &'a [u8]) -> Result<Self, WireError> {
        let mut reader = Self { bytes, position: 0 };
        if reader.u32()? != SCHEMA {
            return Err(WireError::Schema);
        }
        Ok(reader)
    }

    pub(super) fn v2(bytes: &'a [u8], tag: u32, cap: usize) -> Result<Self, WireError> {
        if bytes.len() > cap {
            return Err(WireError::Capacity);
        }
        let mut reader = Self { bytes, position: 0 };
        if reader.u32()? != ai::V2_SCHEMA {
            return Err(WireError::Schema);
        }
        if reader.u32()? != tag {
            return Err(WireError::Tag);
        }
        Ok(reader)
    }

    pub(super) fn optional_v2<T>(
        &mut self,
        decode: impl FnOnce(&mut Self) -> Result<T, WireError>,
    ) -> Result<Option<T>, WireError> {
        match self.u32()? {
            0 => Ok(None),
            1 => Ok(Some(decode(self)?)),
            _ => Err(WireError::Tag),
        }
    }

    pub(super) fn bytes_v2(&mut self, cap: usize) -> Result<Vec<u8>, WireError> {
        let length = self.count(cap, 1)?;
        let bytes = self.take(length)?.to_vec();
        let padding = (ALIGNMENT - length % ALIGNMENT) % ALIGNMENT;
        if self.take(padding)?.iter().any(|byte| *byte != 0) {
            return Err(WireError::Padding);
        }
        Ok(bytes)
    }

    pub(super) fn take(&mut self, count: usize) -> Result<&'a [u8], WireError> {
        let end = self
            .position
            .checked_add(count)
            .ok_or(WireError::Overflow)?;
        let bytes = self
            .bytes
            .get(self.position..end)
            .ok_or(WireError::Truncated)?;
        self.position = end;
        Ok(bytes)
    }

    pub(super) fn u8(&mut self) -> Result<u8, WireError> {
        self.take(1)?.first().copied().ok_or(WireError::Truncated)
    }

    pub(super) fn u32(&mut self) -> Result<u32, WireError> {
        let bytes = self
            .take(U32_BYTES)?
            .try_into()
            .map_err(|_| WireError::Truncated)?;
        Ok(u32::from_le_bytes(bytes))
    }

    pub(super) fn u64(&mut self) -> Result<u64, WireError> {
        let bytes = self
            .take(U64_BYTES)?
            .try_into()
            .map_err(|_| WireError::Truncated)?;
        Ok(u64::from_le_bytes(bytes))
    }

    pub(super) fn boolean(&mut self) -> Result<bool, WireError> {
        match self.u8()? {
            0 => Ok(false),
            1 => Ok(true),
            _ => Err(WireError::Tag),
        }
    }

    pub(super) fn enumeration<T>(&mut self, convert: fn(u32) -> Option<T>) -> Result<T, WireError> {
        convert(self.u32()?).ok_or(WireError::Tag)
    }

    pub(super) fn optional<T>(
        &mut self,
        decode: impl FnOnce(&mut Self) -> Result<T, WireError>,
    ) -> Result<Option<T>, WireError> {
        if self.boolean()? {
            Ok(Some(decode(self)?))
        } else {
            Ok(None)
        }
    }

    pub(super) fn string(&mut self, cap: usize) -> Result<String, WireError> {
        let length = usize::try_from(self.u32()?).map_err(|_| WireError::Overflow)?;
        if length > cap {
            return Err(WireError::Capacity);
        }
        let bytes = self.take(length)?;
        let padding = (ALIGNMENT - length % ALIGNMENT) % ALIGNMENT;
        if self.take(padding)?.iter().any(|byte| *byte != 0) {
            return Err(WireError::Padding);
        }
        let text = core::str::from_utf8(bytes).map_err(|_| WireError::Utf8)?;
        Ok(text.to_owned())
    }

    pub(super) fn count(&mut self, cap: usize, minimum: usize) -> Result<usize, WireError> {
        let count = usize::try_from(self.u32()?).map_err(|_| WireError::Overflow)?;
        if count > cap {
            return Err(WireError::Capacity);
        }
        let bytes = count.checked_mul(minimum).ok_or(WireError::Overflow)?;
        let end = self
            .position
            .checked_add(bytes)
            .ok_or(WireError::Overflow)?;
        if end > self.bytes.len() {
            return Err(WireError::Truncated);
        }
        Ok(count)
    }

    pub(super) fn finish(self) -> Result<(), WireError> {
        if self.position == self.bytes.len() {
            Ok(())
        } else {
            Err(WireError::Trailing)
        }
    }
}
