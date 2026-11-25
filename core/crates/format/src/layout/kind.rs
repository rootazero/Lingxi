/// 容器种类，写在 Header 里。学习数据只落 TSV（spec §8.3），不占种类。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u16)]
pub enum Kind {
    /// 基础数据：词库 + 语言模型（seed.lx / base.lx）。
    Base = 1,
    /// Standalone Wubi 86 code table.
    Wubi86 = 3,
}

impl Kind {
    pub fn from_u16(value: u16) -> Option<Kind> {
        match value {
            1 => Some(Kind::Base),
            3 => Some(Kind::Wubi86),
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
    fn known_kinds_preserve_historical_gap() {
        assert_eq!(Kind::from_u16(Kind::Base.as_u16()), Some(Kind::Base));
        // 2 曾预留给学习数据的二进制形式；学习数据只落 TSV（spec §8.3），种类表不再认它
        assert_eq!(Kind::from_u16(2), None);
        assert_eq!(Kind::from_u16(3), Some(Kind::Wubi86));
        assert_eq!(Kind::from_u16(0), None);
        assert_eq!(Kind::from_u16(9), None);
    }
}
