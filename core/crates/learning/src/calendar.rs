//! Calendar based evidence decay used by learning tables.

/// Half life for dated evidence, in UTC ordinal days.
pub const HEAT_HALF_LIFE_DAYS: f64 = 30.0;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct DatedMass {
    mass: f64,
    day: Option<u32>,
}

impl Default for DatedMass {
    fn default() -> Self {
        Self {
            mass: 0.0,
            day: None,
        }
    }
}

impl DatedMass {
    pub fn new(mass: f64, day: Option<u32>) -> Option<Self> {
        (mass.is_finite() && mass >= 0.0).then_some(Self { mass, day })
    }

    pub fn value(&self, day: Option<u32>) -> f64 {
        let Some((from, to)) = self.day.zip(day) else {
            return self.mass;
        };
        let age = to.saturating_sub(from) as f64;
        self.mass * 2.0_f64.powf(-age / HEAT_HALF_LIFE_DAYS)
    }

    pub fn add(&mut self, amount: f64, day: Option<u32>) -> bool {
        if !amount.is_finite() || amount < 0.0 {
            return false;
        }
        let value = self.value(day);
        let Some(next) = Self::new(value + amount, day.or(self.day)) else {
            return false;
        };
        *self = next;
        true
    }

    pub fn subtract(&mut self, amount: f64, day: Option<u32>) -> bool {
        if !amount.is_finite() || amount < 0.0 {
            return false;
        }
        self.mass = (self.value(day) - amount).max(0.0);
        self.day = day.or(self.day);
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn half_life_boundaries() {
        let m = DatedMass::new(1.0, Some(0)).unwrap();
        assert!((m.value(Some(0)) - 1.0).abs() < 1e-9);
        assert!((m.value(Some(30)) - 0.5).abs() < 1e-9);
        assert!((m.value(Some(60)) - 0.25).abs() < 1e-9);
        assert!(m.value(Some(29)) > 0.5);
    }

    #[test]
    fn unknown_and_rollback_do_not_decay() {
        let unknown = DatedMass::new(2.0, None).unwrap();
        assert_eq!(unknown.value(Some(100)), 2.0);
        let dated = DatedMass::new(2.0, Some(100)).unwrap();
        assert_eq!(dated.value(Some(90)), 2.0);
    }

    #[test]
    fn maximum_day_gap_underflows_without_nan_and_same_day_updates_stay_stable() {
        let mut mass = DatedMass::new(1.0, Some(0)).unwrap();
        assert_eq!(mass.value(Some(u32::MAX)), 0.0);
        assert!(mass.add(1.0, Some(u32::MAX)));
        for _ in 0..10 {
            assert_eq!(mass.value(Some(u32::MAX)), 1.0);
        }
        assert!(mass.subtract(0.5, Some(u32::MAX)));
        assert_eq!(mass.value(Some(u32::MAX)), 0.5);
    }

    #[test]
    fn invalid_mass_and_updates_are_rejected() {
        for mass in [f64::NAN, f64::INFINITY, f64::NEG_INFINITY, -1.0] {
            assert!(DatedMass::new(mass, Some(0)).is_none(), "{mass:?}");
        }
        let mut mass = DatedMass::new(1.0, Some(0)).unwrap();
        assert!(!mass.add(f64::NAN, Some(0)));
        assert!(!mass.subtract(-1.0, Some(0)));
        let mut huge = DatedMass::new(f64::MAX, Some(0)).unwrap();
        assert!(!huge.add(f64::MAX, Some(0)));
        assert_eq!(huge.value(Some(0)), f64::MAX);
        assert_eq!(mass.value(Some(0)), 1.0);
    }
}
