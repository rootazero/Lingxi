use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum InputMode {
    Chinese,
    English,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum InputPhase {
    KeyDown,
    KeyUp,
    Text,
    FocusLost,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WindowInput {
    pub phase: InputPhase,
    pub logical_key: String,
    pub decoded_text: String,
    pub shift: bool,
    pub ctrl: bool,
    pub alt: bool,
    pub meta: bool,
    pub caps_lock: bool,
    pub alt_gr: bool,
    pub repeat: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct InputState {
    pub mode: InputMode,
    pub punctuation_mode: String,
}

#[derive(Debug, Clone, Default)]
pub(crate) struct PunctuationState {
    double_quote_open: bool,
    single_quote_open: bool,
    after_digit: bool,
    token: String,
}

impl PunctuationState {
    pub(crate) fn reset_session(&mut self) {
        *self = Self::default();
    }

    pub(crate) fn did_commit(&mut self, text: &str) {
        for character in text.chars() {
            match character {
                '“' => self.double_quote_open = true,
                '”' => self.double_quote_open = false,
                '‘' => self.single_quote_open = true,
                '’' => self.single_quote_open = false,
                _ => {}
            }
            self.track(character);
        }
    }

    pub(crate) fn punctuation(
        &self,
        text: &str,
        mode: &str,
        smart_enabled: bool,
    ) -> (String, Self) {
        let mut next = self.clone();
        let fullwidth = mode == "fullwidth";
        let mut output = String::new();
        for character in text.chars() {
            let structural =
                smart_enabled && fullwidth && is_structural_boundary(&next.token, character);
            let converted = if character == '"' && fullwidth {
                let result = if next.double_quote_open { '”' } else { '“' };
                next.double_quote_open = !next.double_quote_open;
                result
            } else if character == '\'' && fullwidth {
                let result = if next.single_quote_open { '’' } else { '‘' };
                next.single_quote_open = !next.single_quote_open;
                result
            } else if character == '.' && next.after_digit {
                '.'
            } else if structural {
                character
            } else if fullwidth {
                ascii_to_fullwidth(character)
            } else {
                fullwidth_to_ascii(character)
            };
            output.push(converted);
            next.track(converted);
        }
        (output, next)
    }

    pub(crate) fn is_structure_start(
        &self,
        text: &str,
        raw_input: &str,
        smart_enabled: bool,
    ) -> bool {
        if !smart_enabled {
            return false;
        }
        let Some(character) = text.chars().next() else {
            return false;
        };
        let pending_prefix = format!("{}{raw_input}", self.token);
        is_structural_boundary(&self.token, character)
            || (character == '/' && self.token.is_empty())
            || is_structural_boundary(&pending_prefix, character)
    }

    pub(crate) fn is_structured_ascii_continuation(&self, smart_enabled: bool) -> bool {
        smart_enabled
            && !self.token.is_empty()
            && self.token.len() < 128
            && (is_url(&self.token) || is_email_prefix(&self.token) || is_path_prefix(&self.token))
    }

    fn track(&mut self, character: char) {
        if character.is_ascii() && !character.is_ascii_whitespace() && character >= '!' {
            if self.token.len() < 128 {
                self.token.push(character);
            } else {
                self.token.clear();
            }
        } else {
            self.token.clear();
        }
        self.after_digit = character.is_ascii_digit();
    }
}

fn ascii_to_fullwidth(character: char) -> char {
    match character {
        ',' => '，',
        '.' => '。',
        '!' => '！',
        '?' => '？',
        ';' => '；',
        ':' => '：',
        '(' => '（',
        ')' => '）',
        '[' => '【',
        ']' => '】',
        '{' => '「',
        '}' => '」',
        '@' => '＠',
        '#' => '＃',
        '$' => '￥',
        '%' => '％',
        '^' => '＾',
        '&' => '＆',
        '*' => '＊',
        '_' => '＿',
        '+' => '＋',
        '|' => '｜',
        '~' => '～',
        '<' => '《',
        '>' => '》',
        '-' => '－',
        '=' => '＝',
        '/' => '／',
        '\\' => '、',
        _ => character,
    }
}

fn fullwidth_to_ascii(character: char) -> char {
    match character {
        '，' => ',',
        '。' => '.',
        '！' => '!',
        '？' => '?',
        '；' => ';',
        '：' => ':',
        '（' => '(',
        '）' => ')',
        '【' => '[',
        '】' => ']',
        '「' => '{',
        '」' => '}',
        '＠' => '@',
        '＃' => '#',
        '￥' => '$',
        '％' => '%',
        '＾' => '^',
        '＆' => '&',
        '＊' => '*',
        '＿' => '_',
        '＋' => '+',
        '｜' => '|',
        '～' => '~',
        '《' => '<',
        '》' => '>',
        '－' => '-',
        '＝' => '=',
        '／' => '/',
        _ => character,
    }
}

fn is_structural_boundary(token: &str, character: char) -> bool {
    let candidate = format!("{token}{character}");
    if candidate.len() > 128 {
        return false;
    }
    if character == '.' && token.chars().last().is_some_and(|value| value.is_ascii_digit()) {
        return true;
    }
    if character == '@' && is_email_local(token) {
        return true;
    }
    if character == ':' && matches!(token, "http" | "https" | "ftp" | "file" | "mailto") {
        return true;
    }
    if character == '/' && (token.is_empty() || token == "." || token == "..") {
        return true;
    }
    if character == '/' && ["http:", "https:", "ftp:", "file:"].contains(&token) {
        return true;
    }
    if character == '.' && token.contains('@') {
        let parts: Vec<_> = token.split('@').collect();
        if parts.len() == 2 && is_email_local(parts[0]) && !parts[1].is_empty() {
            return true;
        }
    }
    if matches!(character, ',' | '-' | '/' | ':' | '@' | '.')
        && (is_number(token) || is_date_prefix(token) || is_partial_date(token) || is_path_prefix(token))
    {
        return true;
    }
    is_structural(&candidate)
}

fn is_structural(token: &str) -> bool {
    is_url(token)
        || is_email(token)
        || is_ipv4(token)
        || is_ipv6(token)
        || is_date(token)
        || is_time(token)
        || is_number(token)
        || is_path_prefix(token)
}

fn is_url(token: &str) -> bool {
    let lower = token.to_ascii_lowercase();
    lower.starts_with("http://")
        || lower.starts_with("https://")
        || lower.starts_with("ftp://")
        || lower.starts_with("file://")
        || lower.starts_with("mailto:")
        || lower.starts_with("www.")
}

fn is_email_local(token: &str) -> bool {
    !token.is_empty()
        && token.chars().all(|c| c.is_ascii_alphanumeric() || "._%+-".contains(c))
        && token.chars().next().is_some_and(|c| c.is_ascii_alphanumeric() || c == '_')
        && token.chars().any(|c| c.is_ascii_alphabetic())
}

fn is_email_prefix(token: &str) -> bool {
    let Some((local, _)) = token.split_once('@') else {
        return false;
    };
    is_email_local(local) && is_email(&format!("{token}a.com"))
}

fn is_email(token: &str) -> bool {
    let mut parts = token.split('@');
    let local = parts.next().unwrap_or_default();
    let domain = parts.next().unwrap_or_default();
    parts.next().is_none()
        && is_email_local(local)
        && !domain.is_empty()
        && domain
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '.' || c == '-')
        && (domain.contains('.') || domain.eq_ignore_ascii_case("localhost"))
}

fn is_ipv4(token: &str) -> bool {
    let parts: Vec<_> = token.split('.').collect();
    parts.len() == 4
        && parts.iter().all(|part| {
            !part.is_empty()
                && part.len() <= 3
                && part.chars().all(|c| c.is_ascii_digit())
                && part.parse::<u16>().is_ok_and(|value| value <= 255)
        })
}

fn is_ipv6(token: &str) -> bool {
    token.matches(':').count() >= 2
        && token
            .chars()
            .all(|c| c.is_ascii_hexdigit() || c == ':' || c == '.')
}

fn is_date(token: &str) -> bool {
    let separator = if token.contains('-') { '-' } else if token.contains('/') { '/' } else { '\0' };
    if separator == '\0' {
        return false;
    }
    let parts: Vec<_> = token.split(separator).collect();
    parts.len() == 3
        && parts[0].len() == 4
        && parts.iter().all(|part| !part.is_empty() && part.chars().all(|c| c.is_ascii_digit()))
        && parts[1].parse::<u8>().is_ok_and(|value| (1..=12).contains(&value))
        && parts[2].parse::<u8>().is_ok_and(|value| (1..=31).contains(&value))
}

fn is_date_prefix(token: &str) -> bool {
    token.len() == 4 && token.chars().all(|c| c.is_ascii_digit())
}

fn is_partial_date(token: &str) -> bool {
    let mut parts = token.split('-');
    let year = parts.next().unwrap_or_default();
    let month = parts.next().unwrap_or_default();
    parts.next().is_none()
        && year.len() == 4
        && year.chars().all(|c| c.is_ascii_digit())
        && (1..=2).contains(&month.len())
        && month.chars().all(|c| c.is_ascii_digit())
}

fn is_time(token: &str) -> bool {
    let parts: Vec<_> = token.split(':').collect();
    (parts.len() == 2 || parts.len() == 3)
        && parts[0].parse::<u8>().is_ok_and(|value| value <= 23)
        && parts[1].len() == 2
        && parts[1].parse::<u8>().is_ok_and(|value| value <= 59)
        && (parts.len() == 2
            || (parts[2].len() == 2 && parts[2].parse::<u8>().is_ok_and(|value| value <= 59)))
}

fn is_number(token: &str) -> bool {
    let body = token.strip_prefix(['+', '-']).unwrap_or(token);
    let body = body.strip_suffix('%').unwrap_or(body);
    let parts: Vec<_> = body.split('.').collect();
    if parts.len() > 2 || parts.iter().any(|part| part.is_empty()) {
        return false;
    }
    parts.iter().all(|part| {
        part.split(',').enumerate().all(|(index, group)| {
            !group.is_empty()
                && group.chars().all(|c| c.is_ascii_digit())
                && (index == 0 || group.len() == 3)
        })
    })
}

fn is_path_prefix(token: &str) -> bool {
    token.starts_with('/')
        || token.starts_with("~/")
        || token.starts_with("./")
        || token.starts_with("../")
        || token.starts_with("\\\\")
        || (token.len() >= 3
            && token.as_bytes()[0].is_ascii_alphabetic()
            && token.as_bytes()[1] == b':'
            && matches!(token.as_bytes()[2], b'/' | b'\\'))
}
