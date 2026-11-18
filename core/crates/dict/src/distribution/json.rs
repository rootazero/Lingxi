//! Bounded structured JSON parsing for the release manifest.

use std::collections::BTreeMap;

use super::DistributionError;

const MAX_JSON_DEPTH: usize = 64;

#[derive(Clone, Debug)]
pub(super) enum JsonValue {
    Object(BTreeMap<String, JsonValue>),
    Array(Vec<JsonValue>),
    String(String),
    Number(u64),
    Bool,
    OtherNumber,
    Null,
}
impl JsonValue {
    pub(super) fn object(&self) -> Result<&BTreeMap<String, JsonValue>, DistributionError> {
        match self {
            Self::Object(value) => Ok(value),
            _ => Err(DistributionError::Manifest("expected object".into())),
        }
    }
    pub(super) fn array(&self) -> Option<&Vec<JsonValue>> {
        match self {
            Self::Array(value) => Some(value),
            _ => None,
        }
    }
    pub(super) fn string(&self) -> Result<&str, DistributionError> {
        match self {
            Self::String(value) => Ok(value),
            _ => Err(DistributionError::Manifest("expected string".into())),
        }
    }
    pub(super) fn string_opt(&self) -> Option<&str> {
        match self {
            Self::String(value) => Some(value),
            _ => None,
        }
    }
    pub(super) fn number_opt(&self) -> Option<u64> {
        match self {
            Self::Number(value) => Some(*value),
            _ => None,
        }
    }
}

pub(super) fn parse(text: &str) -> Result<JsonValue, DistributionError> {
    let mut parser = JsonValueParser::new(text);
    let value = parser.value(0)?;
    parser.finish()?;
    Ok(value)
}

struct JsonValueParser<'a> {
    text: &'a [u8],
    pos: usize,
}
impl<'a> JsonValueParser<'a> {
    fn new(text: &'a str) -> Self {
        Self {
            text: text.as_bytes(),
            pos: 0,
        }
    }
    fn ws(&mut self) {
        while matches!(self.text.get(self.pos), Some(b' ' | b'\t' | b'\n' | b'\r')) {
            self.pos += 1;
        }
    }
    fn value(&mut self, depth: usize) -> Result<JsonValue, DistributionError> {
        if depth > MAX_JSON_DEPTH {
            return Err(self.error("JSON nesting too deep"));
        }
        self.ws();
        match self.text.get(self.pos) {
            Some(b'{') => self.object(depth),
            Some(b'[') => self.array(depth),
            Some(b'"') => Ok(JsonValue::String(self.string()?)),
            Some(b'-' | b'0'..=b'9') => self.number(),
            Some(b't') if self.take(b"true") => Ok(JsonValue::Bool),
            Some(b'f') if self.take(b"false") => Ok(JsonValue::Bool),
            Some(b'n') if self.take(b"null") => Ok(JsonValue::Null),
            _ => Err(self.error("invalid JSON value")),
        }
    }
    fn object(&mut self, depth: usize) -> Result<JsonValue, DistributionError> {
        self.pos += 1;
        let mut out = BTreeMap::new();
        self.ws();
        if self.take_byte(b'}') {
            return Ok(JsonValue::Object(out));
        }
        loop {
            self.ws();
            let key = self.string()?;
            self.ws();
            if !self.take_byte(b':') {
                return Err(self.error("expected colon"));
            }
            let value = self.value(depth + 1)?;
            if out.insert(key.clone(), value).is_some() {
                return Err(DistributionError::Manifest(format!(
                    "duplicate field {key}"
                )));
            }
            self.ws();
            if self.take_byte(b'}') {
                return Ok(JsonValue::Object(out));
            }
            if !self.take_byte(b',') {
                return Err(self.error("expected comma"));
            }
        }
    }
    fn array(&mut self, depth: usize) -> Result<JsonValue, DistributionError> {
        self.pos += 1;
        let mut out = Vec::new();
        self.ws();
        if self.take_byte(b']') {
            return Ok(JsonValue::Array(out));
        }
        loop {
            out.push(self.value(depth + 1)?);
            self.ws();
            if self.take_byte(b']') {
                return Ok(JsonValue::Array(out));
            }
            if !self.take_byte(b',') {
                return Err(self.error("expected comma"));
            }
        }
    }
    fn string(&mut self) -> Result<String, DistributionError> {
        if !self.take_byte(b'"') {
            return Err(self.error("expected string"));
        }
        let mut out = String::new();
        while let Some(byte) = self.text.get(self.pos).copied() {
            match byte {
                b'"' => {
                    self.pos += 1;
                    return Ok(out);
                }
                b'\\' => {
                    self.pos += 1;
                    let escaped = *self
                        .text
                        .get(self.pos)
                        .ok_or_else(|| self.error("unterminated escape"))?;
                    self.pos += 1;
                    match escaped {
                        b'"' => out.push('"'),
                        b'\\' => out.push('\\'),
                        b'/' => out.push('/'),
                        b'b' => out.push('\u{0008}'),
                        b'f' => out.push('\u{000c}'),
                        b'n' => out.push('\n'),
                        b'r' => out.push('\r'),
                        b't' => out.push('\t'),
                        b'u' => self.unicode_escape(&mut out)?,
                        _ => return Err(self.error("unsupported escape")),
                    }
                }
                b if b.is_ascii_control() => {
                    return Err(self.error("control character in string"));
                }
                _ => {
                    let start = self.pos;
                    while let Some(byte) = self.text.get(self.pos).copied() {
                        if byte == b'"' || byte == b'\\' || byte.is_ascii_control() {
                            break;
                        }
                        self.pos += 1;
                    }
                    let raw = std::str::from_utf8(&self.text[start..self.pos])
                        .map_err(|_| self.error("invalid UTF-8 in string"))?;
                    out.push_str(raw);
                }
            }
        }
        Err(self.error("unterminated string"))
    }
    fn unicode_escape(&mut self, out: &mut String) -> Result<(), DistributionError> {
        let first = self.hex_quad()?;
        match first {
            0xD800..=0xDBFF => {
                if !self.take(b"\\u") {
                    return Err(self.error("high surrogate without low surrogate"));
                }
                let second = self.hex_quad()?;
                if !(0xDC00..=0xDFFF).contains(&second) {
                    return Err(self.error("invalid low surrogate"));
                }
                let codepoint = 0x1_0000 + ((first - 0xD800) << 10) + (second - 0xDC00);
                out.push(
                    char::from_u32(codepoint)
                        .ok_or_else(|| self.error("invalid Unicode escape"))?,
                );
            }
            0xDC00..=0xDFFF => return Err(self.error("unexpected low surrogate")),
            value => {
                out.push(char::from_u32(value).ok_or_else(|| self.error("invalid Unicode escape"))?)
            }
        }
        Ok(())
    }
    fn hex_quad(&mut self) -> Result<u32, DistributionError> {
        let start = self.pos;
        if self.pos + 4 > self.text.len() {
            return Err(self.error("incomplete Unicode escape"));
        }
        self.pos += 4;
        let mut value = 0;
        for byte in &self.text[start..self.pos] {
            value = (value << 4)
                | match byte {
                    b'0'..=b'9' => u32::from(byte - b'0'),
                    b'a'..=b'f' => u32::from(byte - b'a' + 10),
                    b'A'..=b'F' => u32::from(byte - b'A' + 10),
                    _ => return Err(self.error("invalid Unicode escape")),
                };
        }
        Ok(value)
    }
    fn number(&mut self) -> Result<JsonValue, DistributionError> {
        let start = self.pos;
        self.take_byte(b'-');
        if self.take_byte(b'0') {
            if self.text.get(self.pos).is_some_and(u8::is_ascii_digit) {
                return Err(self.error("leading zero in number"));
            }
        } else if !matches!(self.text.get(self.pos), Some(b'1'..=b'9')) {
            return Err(self.error("invalid number"));
        } else {
            while self.text.get(self.pos).is_some_and(u8::is_ascii_digit) {
                self.pos += 1;
            }
        }
        if self.take_byte(b'.') {
            let fraction = self.pos;
            while self.text.get(self.pos).is_some_and(u8::is_ascii_digit) {
                self.pos += 1;
            }
            if self.pos == fraction {
                return Err(self.error("invalid number fraction"));
            }
        }
        if matches!(self.text.get(self.pos), Some(b'e' | b'E')) {
            self.pos += 1;
            if self.take_byte(b'+') {
                // The sign is optional and mutually exclusive.
            } else {
                self.take_byte(b'-');
            }
            let exponent = self.pos;
            while self.text.get(self.pos).is_some_and(u8::is_ascii_digit) {
                self.pos += 1;
            }
            if self.pos == exponent {
                return Err(self.error("invalid number exponent"));
            }
        }
        let raw = std::str::from_utf8(&self.text[start..self.pos])
            .map_err(|_| self.error("invalid number encoding"))?;
        match raw.parse() {
            Ok(value) => Ok(JsonValue::Number(value)),
            Err(_) => Ok(JsonValue::OtherNumber),
        }
    }
    fn take(&mut self, bytes: &[u8]) -> bool {
        if self.text.get(self.pos..self.pos + bytes.len()) == Some(bytes) {
            self.pos += bytes.len();
            true
        } else {
            false
        }
    }
    fn take_byte(&mut self, byte: u8) -> bool {
        if self.text.get(self.pos) == Some(&byte) {
            self.pos += 1;
            true
        } else {
            false
        }
    }
    fn finish(&mut self) -> Result<(), DistributionError> {
        self.ws();
        if self.pos == self.text.len() {
            Ok(())
        } else {
            Err(self.error("trailing JSON content"))
        }
    }
    fn error(&self, reason: &'static str) -> DistributionError {
        DistributionError::Manifest(format!("JSON at {}: {reason}", self.pos))
    }
}
