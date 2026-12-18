//! Minimal RIFF reader for offline evaluation: 16 kHz mono PCM16 or float32 only.

pub fn decode(bytes: &[u8]) -> Result<Vec<f32>, String> {
    if bytes.len() < 12 || &bytes[..4] != b"RIFF" || &bytes[8..12] != b"WAVE" {
        return Err("not a RIFF/WAVE file".into());
    }
    let mut format = None;
    let mut at = 12;
    while at + 8 <= bytes.len() {
        let id = &bytes[at..at + 4];
        let size = u32::from_le_bytes([bytes[at + 4], bytes[at + 5], bytes[at + 6], bytes[at + 7]])
            as usize;
        let body = bytes.get(at + 8..at + 8 + size).ok_or("truncated chunk")?;
        match id {
            b"fmt " if body.len() >= 16 => {
                let u16_at = |i: usize| u16::from_le_bytes([body[i], body[i + 1]]);
                let rate = u32::from_le_bytes([body[4], body[5], body[6], body[7]]);
                format = Some((u16_at(0), u16_at(2), rate, u16_at(14)));
            }
            b"data" => {
                return match format {
                    Some((1, 1, 16_000, 16)) => Ok(body
                        .as_chunks::<2>()
                        .0
                        .iter()
                        .map(|s| f32::from(i16::from_le_bytes(*s)) / 32_768.0)
                        .collect()),
                    Some((3, 1, 16_000, 32)) => Ok(body
                        .as_chunks::<4>()
                        .0
                        .iter()
                        .map(|s| f32::from_le_bytes(*s))
                        .collect()),
                    other => Err(format!("need 16 kHz mono PCM16/float32, got {other:?}")),
                };
            }
            _ => {}
        }
        at += 8 + size + (size & 1);
    }
    Err("no data chunk".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn wav(format: u16, bits: u16, rate: u32, data: &[u8]) -> Vec<u8> {
        let mut out = b"RIFF\0\0\0\0WAVEfmt \x10\0\0\0".to_vec();
        out.extend_from_slice(&format.to_le_bytes());
        out.extend_from_slice(&1u16.to_le_bytes());
        out.extend_from_slice(&rate.to_le_bytes());
        out.extend_from_slice(&(rate * u32::from(bits) / 8).to_le_bytes());
        out.extend_from_slice(&(bits / 8).to_le_bytes());
        out.extend_from_slice(&bits.to_le_bytes());
        out.extend_from_slice(b"LIST\x03\0\0\0abc\0");
        out.extend_from_slice(b"data");
        out.extend_from_slice(&(data.len() as u32).to_le_bytes());
        out.extend_from_slice(data);
        out
    }

    #[test]
    fn reads_pcm16_and_float_skipping_odd_chunks() {
        let pcm = wav(1, 16, 16_000, &[0x00, 0x40, 0x00, 0xC0]);
        assert_eq!(decode(&pcm), Ok(vec![0.5, -0.5]));
        let float = wav(3, 32, 16_000, &0.25f32.to_le_bytes());
        assert_eq!(decode(&float), Ok(vec![0.25]));
    }

    #[test]
    fn rejects_other_formats() {
        assert!(decode(&wav(1, 16, 44_100, &[0, 0])).is_err());
        assert!(decode(b"nope").is_err());
        let mut truncated = wav(1, 16, 16_000, &[0, 0]);
        truncated.truncate(truncated.len() - 1);
        assert!(decode(&truncated).is_err());
    }
}
