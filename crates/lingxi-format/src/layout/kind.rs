/// 容器种类，写在 Header 里。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u16)]
pub enum Kind {
    /// 基础数据：词库 + 语言模型（seed.lx / base.lx）。
    Base = 1,
    /// 预留给学习数据的二进制形式。
    Learning = 2,
}

impl Kind {
    pub fn from_u16(value: u16) -> Option<Kind> {
        match value {
            1 => Some(Kind::Base),
            2 => Some(Kind::Learning),
            _ => None,
        }
    }

    pub fn as_u16(self) -> u16 {
        self as u16
    }
}

#[cfg(test)]
mod tests {
    use super::Kind;

    #[test]
    fn round_trips_known_kinds() {
        assert_eq!(Kind::from_u16(Kind::Base.as_u16()), Some(Kind::Base));
        assert_eq!(
            Kind::from_u16(Kind::Learning.as_u16()),
            Some(Kind::Learning)
        );
        assert_eq!(Kind::from_u16(0), None);
        assert_eq!(Kind::from_u16(9), None);
    }
}
