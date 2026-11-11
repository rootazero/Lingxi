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

    pub fn add(&mut self, amount: f64, day: Option<u32>) {
        if !amount.is_finite() || amount < 0.0 {
            return;
        }
        let value = self.value(day);
        self.mass = value + amount;
        self.day = day.or(self.day);
    }

    pub fn subtract(&mut self, amount: f64, day: Option<u32>) {
        if !amount.is_finite() || amount < 0.0 {
            return;
        }
        self.mass = (self.value(day) - amount).max(0.0);
        self.day = day.or(self.day);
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
}
