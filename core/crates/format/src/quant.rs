//! 对数概率量化：u16 覆盖 [LOGP_MIN, 0] 奈特，步长约 0.0003。
pub const LOGP_MIN: f32 = -20.0;
const STEPS: f32 = u16::MAX as f32;

pub fn encode_logp(logp: f32) -> u16 {
    let clamped = logp.clamp(LOGP_MIN, 0.0);
    ((clamped - LOGP_MIN) / (0.0 - LOGP_MIN) * STEPS).round() as u16
}

pub fn decode_logp(q: u16) -> f32 {
    LOGP_MIN + f32::from(q) / STEPS * (0.0 - LOGP_MIN)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    #[allow(clippy::approx_constant)] // -3.14 is arbitrary sample data, not an approximation of PI
    fn round_trips_within_one_step() {
        for logp in [-19.9_f32, -10.0, -3.14, -0.5, 0.0] {
            let decoded = decode_logp(encode_logp(logp));
            assert!((decoded - logp).abs() < 0.001, "{logp} -> {decoded}");
        }
    }

    #[test]
    fn clamps_out_of_range() {
        assert_eq!(encode_logp(-100.0), 0);
        assert_eq!(encode_logp(5.0), u16::MAX);
        assert_eq!(decode_logp(0), LOGP_MIN);
        assert_eq!(decode_logp(u16::MAX), 0.0);
    }

    #[test]
    fn is_monotone() {
        assert!(encode_logp(-5.0) < encode_logp(-1.0));
        assert!(encode_logp(-1.0) < encode_logp(-0.1));
    }
}
