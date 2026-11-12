#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DateTimeSnapshot {
    pub year: i32,
    pub month: u8,
    pub day: u8,
    pub weekday: u8,
    pub hour: u8,
    pub minute: u8,
    pub second: u8,
    pub timezone: String,
}

pub fn date_candidates(raw: &str, snapshot: &DateTimeSnapshot) -> Vec<String> {
    if !snapshot.is_valid() {
        return Vec::new();
    }
    match raw {
        "riqi" | "rq" => vec![
            format!("{}年{}月{}日", snapshot.year, snapshot.month, snapshot.day),
            format!(
                "{:04}-{:02}-{:02}",
                snapshot.year, snapshot.month, snapshot.day
            ),
        ],
        "shijian" | "sj" => vec![
            format!("{:02}:{:02}", snapshot.hour, snapshot.minute),
            format!(
                "{:02}:{:02}:{:02}",
                snapshot.hour, snapshot.minute, snapshot.second
            ),
        ],
        "xingqi" => weekday_names(snapshot.weekday)
            .map(|(full, short)| vec![full.to_owned(), short.to_owned()])
            .unwrap_or_default(),
        _ => Vec::new(),
    }
}

impl DateTimeSnapshot {
    pub fn is_valid(&self) -> bool {
        (1..=12).contains(&self.month)
            && (1..=days_in_month(self.year, self.month)).contains(&self.day)
            && (1..=7).contains(&self.weekday)
            && self.hour < 24
            && self.minute < 60
            && self.second < 60
            && !self.timezone.is_empty()
    }
}

fn days_in_month(year: i32, month: u8) -> u8 {
    match month {
        2 if is_leap_year(year) => 29,
        2 => 28,
        4 | 6 | 9 | 11 => 30,
        _ => 31,
    }
}

fn is_leap_year(year: i32) -> bool {
    year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
}

fn weekday_names(weekday: u8) -> Option<(&'static str, &'static str)> {
    [
        ("星期一", "周一"),
        ("星期二", "周二"),
        ("星期三", "周三"),
        ("星期四", "周四"),
        ("星期五", "周五"),
        ("星期六", "周六"),
        ("星期日", "周日"),
    ]
    .get(usize::from(weekday.saturating_sub(1)))
    .copied()
}
