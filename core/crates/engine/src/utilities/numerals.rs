use super::calculator::CalculatorError;

const FINANCIAL_DIGITS: [char; 10] = ['零', '壹', '贰', '叁', '肆', '伍', '陆', '柒', '捌', '玖'];
const GENERAL_DIGITS: [char; 10] = ['零', '一', '二', '三', '四', '五', '六', '七', '八', '九'];
const SMALL_UNITS: [&str; 4] = ["", "十", "百", "千"];
const FINANCIAL_SMALL_UNITS: [&str; 4] = ["", "拾", "佰", "仟"];
const LARGE_UNITS: [&str; 4] = ["", "万", "亿", "兆"];

pub fn numeral_candidates(raw: &str) -> Result<Vec<String>, CalculatorError> {
    let value = raw.strip_prefix('v').unwrap_or(raw);
    if value.is_empty() {
        return Err(CalculatorError::Invalid);
    }
    let (negative, value) = value
        .strip_prefix('-')
        .map_or((false, value), |value| (true, value));
    let mut parts = value.split('.');
    let integer = parts.next().unwrap_or_default();
    let fraction = parts.next().unwrap_or_default();
    if parts.next().is_some()
        || integer.is_empty()
        || !integer.chars().all(|char| char.is_ascii_digit())
        || !fraction.chars().all(|char| char.is_ascii_digit())
        || fraction.len() > 12
        || significant_digits(integer, fraction) > 28
        || integer.trim_start_matches('0').len() > 16
    {
        return Err(CalculatorError::Invalid);
    }
    let integer = integer.trim_start_matches('0');
    let integer = if integer.is_empty() { "0" } else { integer };
    let prefix = if negative { "负" } else { "" };
    let general = format!(
        "{prefix}{}{fraction_text}",
        chinese_integer(integer, &GENERAL_DIGITS, &SMALL_UNITS),
        fraction_text = if fraction.is_empty() {
            String::new()
        } else {
            format!(
                "点{}",
                fraction
                    .chars()
                    .map(|char| GENERAL_DIGITS[char.to_digit(10).unwrap_or(0) as usize])
                    .collect::<String>()
            )
        }
    );
    let mut output = vec![general];
    if fraction.len() <= 2 {
        let financial_fraction = format!("{:0<2}", fraction);
        let financial = format!(
            "{prefix}{}元{}{}",
            chinese_integer(integer, &FINANCIAL_DIGITS, &FINANCIAL_SMALL_UNITS),
            if financial_fraction.as_bytes()[0] == b'0' {
                String::new()
            } else {
                format!(
                    "{}角",
                    FINANCIAL_DIGITS[usize::from(financial_fraction.as_bytes()[0] - b'0')]
                )
            },
            if financial_fraction.as_bytes()[1] == b'0' {
                if financial_fraction.as_bytes()[0] == b'0' {
                    "整".to_owned()
                } else {
                    String::new()
                }
            } else {
                format!(
                    "{}分",
                    FINANCIAL_DIGITS[usize::from(financial_fraction.as_bytes()[1] - b'0')]
                )
            }
        );
        output.insert(0, financial);
    }
    Ok(output)
}

fn significant_digits(integer: &str, fraction: &str) -> usize {
    let integer = integer.trim_start_matches('0');
    let fraction = fraction.trim_end_matches('0');
    integer.len() + fraction.len()
}

fn chinese_integer(value: &str, digits: &[char; 10], small_units: &[&str; 4]) -> String {
    if value == "0" {
        return "零".to_owned();
    }
    let padded = format!("{:0>width$}", value, width = value.len().div_ceil(4) * 4);
    let groups = padded
        .as_bytes()
        .chunks(4)
        .map(|group| {
            group
                .iter()
                .map(|digit| usize::from(digit - b'0'))
                .collect::<Vec<_>>()
        })
        .collect::<Vec<_>>();
    let mut output = String::new();
    let mut pending_zero = false;
    for (index, group) in groups.iter().enumerate() {
        let number = group
            .iter()
            .fold(0_u16, |value, digit| value * 10 + *digit as u16);
        let large_index = groups.len() - index - 1;
        if number == 0 {
            if !output.is_empty() {
                pending_zero = true;
            }
            continue;
        }
        if pending_zero || (!output.is_empty() && number < 1000) {
            output.push('零');
        }
        pending_zero = false;
        output.push_str(&chinese_group(group, digits, small_units));
        output.push_str(LARGE_UNITS[large_index]);
    }
    if digits == &GENERAL_DIGITS && output.starts_with("一十") {
        output.remove(0);
    }
    output
}

fn chinese_group(group: &[usize], digits: &[char; 10], small_units: &[&str; 4]) -> String {
    let mut output = String::new();
    let mut zero = false;
    for (index, &digit) in group.iter().enumerate() {
        let unit = small_units[3 - index];
        if digit == 0 {
            if !output.is_empty() {
                zero = true;
            }
            continue;
        }
        if zero {
            output.push('零');
            zero = false;
        }
        output.push(digits[digit]);
        output.push_str(unit);
    }
    output
}
