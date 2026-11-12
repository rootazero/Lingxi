use std::fmt;

use super::numerals::numeral_candidates;
use thiserror::Error;

const SCALE: i128 = 1_000_000_000_000;

#[derive(Debug, Clone, PartialEq, Eq, Error)]
pub enum CalculatorError {
    #[error("calculation input is too long")]
    TooLong,
    #[error("calculation has too many tokens")]
    TooManyTokens,
    #[error("calculation nesting is too deep")]
    TooDeep,
    #[error("calculation has too many digits")]
    TooManyDigits,
    #[error("calculation is incomplete")]
    Incomplete,
    #[error("calculation contains invalid syntax")]
    Invalid,
    #[error("division by zero")]
    DivisionByZero,
    #[error("calculation overflowed")]
    Overflow,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Calculation {
    pub text: String,
    pub approximate: bool,
    pub financial: Option<String>,
    pub chinese: Option<String>,
}

pub fn evaluate(raw: &str) -> Result<Calculation, CalculatorError> {
    if raw.chars().count() > 256 {
        return Err(CalculatorError::TooLong);
    }
    let expression = raw.strip_prefix('v').unwrap_or(raw);
    if expression.is_empty() {
        return Err(CalculatorError::Incomplete);
    }
    let tokens = tokenize(expression)?;
    let mut parser = Parser { tokens, index: 0 };
    let value = parser.parse_expression(0)?;
    if parser.index != parser.tokens.len() {
        return Err(CalculatorError::Invalid);
    }
    if value.scaled.unsigned_abs() >= 10_000_000_000_000_000 * SCALE as u128 {
        return Err(CalculatorError::TooManyDigits);
    }
    let text = format_scaled(value.scaled);
    let numeral_forms = numeral_candidates(raw).ok();
    Ok(Calculation {
        text,
        approximate: value.approximate,
        financial: numeral_forms
            .as_ref()
            .filter(|forms| forms.len() == 2)
            .and_then(|forms| forms.first().cloned()),
        chinese: numeral_forms.as_ref().and_then(|forms| {
            if forms.len() > 1 {
                forms.get(1).cloned()
            } else {
                forms.first().cloned()
            }
        }),
    })
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Value {
    scaled: i128,
    approximate: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Token {
    Number(i128),
    Plus,
    Minus,
    Star,
    Slash,
    LeftParen,
    RightParen,
}

fn tokenize(input: &str) -> Result<Vec<Token>, CalculatorError> {
    let mut tokens = Vec::new();
    let mut chars = input.char_indices().peekable();
    while let Some((start, char)) = chars.next() {
        if char.is_whitespace() {
            continue;
        }
        let token = match char {
            '+' => Token::Plus,
            '-' => Token::Minus,
            '*' => Token::Star,
            '/' => Token::Slash,
            '(' => Token::LeftParen,
            ')' => Token::RightParen,
            '.' | '0'..='9' => {
                let mut end = start + char.len_utf8();
                let mut dot_count = usize::from(char == '.');
                while let Some(&(next_start, next)) = chars.peek() {
                    if next.is_ascii_digit() {
                        chars.next();
                        end = next_start + next.len_utf8();
                        continue;
                    }
                    if next == '.' {
                        chars.next();
                        dot_count += 1;
                        end = next_start + next.len_utf8();
                        continue;
                    }
                    break;
                }
                if dot_count > 1 {
                    return Err(CalculatorError::Invalid);
                }
                let literal = &input[start..end];
                Token::Number(parse_decimal(literal)?)
            }
            _ => return Err(CalculatorError::Invalid),
        };
        tokens.push(token);
        if tokens.len() > 64 {
            return Err(CalculatorError::TooManyTokens);
        }
    }
    if tokens.is_empty() {
        return Err(CalculatorError::Incomplete);
    }
    Ok(tokens)
}

fn parse_decimal(literal: &str) -> Result<i128, CalculatorError> {
    let mut parts = literal.split('.');
    let integer = parts.next().unwrap_or_default();
    let fraction = parts.next().unwrap_or_default();
    if parts.next().is_some() || (integer.is_empty() && fraction.is_empty()) {
        return Err(CalculatorError::Invalid);
    }
    if fraction.len() > 12 || integer.trim_start_matches('0').len() > 16 {
        return Err(CalculatorError::TooManyDigits);
    }
    let significant = integer.trim_start_matches('0').len() + fraction.trim_end_matches('0').len();
    if significant > 28 {
        return Err(CalculatorError::TooManyDigits);
    }
    let integer_value = if integer.is_empty() {
        0
    } else {
        integer
            .parse::<i128>()
            .map_err(|_| CalculatorError::Overflow)?
    };
    let fraction_value = if fraction.is_empty() {
        0
    } else {
        fraction
            .parse::<i128>()
            .map_err(|_| CalculatorError::Overflow)?
            * 10_i128.pow((12 - fraction.len()) as u32)
    };
    integer_value
        .checked_mul(SCALE)
        .and_then(|value| value.checked_add(fraction_value))
        .ok_or(CalculatorError::Overflow)
}

struct Parser {
    tokens: Vec<Token>,
    index: usize,
}

impl Parser {
    fn parse_expression(&mut self, depth: usize) -> Result<Value, CalculatorError> {
        let mut value = self.parse_term(depth)?;
        loop {
            let operation = match self.tokens.get(self.index) {
                Some(Token::Plus) => Some(true),
                Some(Token::Minus) => Some(false),
                _ => None,
            };
            let Some(add) = operation else {
                return Ok(value);
            };
            self.index += 1;
            let right = self.parse_term(depth)?;
            let scaled = if add {
                value.scaled.checked_add(right.scaled)
            } else {
                value.scaled.checked_sub(right.scaled)
            }
            .ok_or(CalculatorError::Overflow)?;
            value = Value {
                scaled,
                approximate: value.approximate || right.approximate,
            };
        }
    }

    fn parse_term(&mut self, depth: usize) -> Result<Value, CalculatorError> {
        let mut value = self.parse_unary(depth)?;
        loop {
            let multiply = match self.tokens.get(self.index) {
                Some(Token::Star) => Some(true),
                Some(Token::Slash) => Some(false),
                _ => None,
            };
            let Some(multiply) = multiply else {
                return Ok(value);
            };
            self.index += 1;
            let right = self.parse_unary(depth)?;
            let (scaled, rounded) = if multiply {
                multiply_divide(value.scaled, right.scaled, SCALE)?
            } else {
                multiply_divide(value.scaled, SCALE, right.scaled)?
            };
            value = Value {
                scaled,
                approximate: value.approximate || right.approximate || rounded,
            };
        }
    }

    fn parse_unary(&mut self, depth: usize) -> Result<Value, CalculatorError> {
        let negative = match self.tokens.get(self.index) {
            Some(Token::Plus) => {
                self.index += 1;
                false
            }
            Some(Token::Minus) => {
                self.index += 1;
                true
            }
            _ => false,
        };
        let mut value = self.parse_primary(depth)?;
        if negative {
            value.scaled = value
                .scaled
                .checked_neg()
                .ok_or(CalculatorError::Overflow)?;
        }
        Ok(value)
    }

    fn parse_primary(&mut self, depth: usize) -> Result<Value, CalculatorError> {
        match self.tokens.get(self.index).copied() {
            Some(Token::Number(scaled)) => {
                self.index += 1;
                Ok(Value {
                    scaled,
                    approximate: false,
                })
            }
            Some(Token::LeftParen) => {
                if depth >= 16 {
                    return Err(CalculatorError::TooDeep);
                }
                self.index += 1;
                let value = self.parse_expression(depth + 1)?;
                if !matches!(self.tokens.get(self.index), Some(Token::RightParen)) {
                    return Err(CalculatorError::Incomplete);
                }
                self.index += 1;
                Ok(value)
            }
            Some(Token::RightParen) => Err(CalculatorError::Invalid),
            None => Err(CalculatorError::Incomplete),
            _ => Err(CalculatorError::Invalid),
        }
    }
}

// Divide the product without materializing a potentially 56-digit intermediate.
// Each binary step maintains quotient and remainder; only the final scaled value
// needs to fit i128. This also gives an exact remainder for half-away rounding.
fn multiply_divide(
    left: i128,
    right: i128,
    divisor: i128,
) -> Result<(i128, bool), CalculatorError> {
    if divisor == 0 {
        return Err(CalculatorError::DivisionByZero);
    }
    let negative = (left < 0) ^ (right < 0) ^ (divisor < 0);
    let left = left.unsigned_abs();
    let right = right.unsigned_abs();
    let divisor = divisor.unsigned_abs();
    let whole = left / divisor;
    let part = left % divisor;
    let mut quotient = 0_u128;
    let mut remainder = 0_u128;
    for bit in (0..128).rev() {
        quotient = quotient.checked_mul(2).ok_or(CalculatorError::Overflow)?;
        if remainder >= divisor - remainder {
            remainder -= divisor - remainder;
            quotient = quotient.checked_add(1).ok_or(CalculatorError::Overflow)?;
        } else {
            remainder *= 2;
        }
        if (right >> bit) & 1 != 0 {
            quotient = quotient
                .checked_add(whole)
                .ok_or(CalculatorError::Overflow)?;
            if remainder >= divisor - part {
                remainder -= divisor - part;
                quotient = quotient.checked_add(1).ok_or(CalculatorError::Overflow)?;
            } else {
                remainder += part;
            }
        }
    }
    if remainder >= divisor - remainder {
        quotient = quotient.checked_add(1).ok_or(CalculatorError::Overflow)?;
    }
    let quotient = i128::try_from(quotient).map_err(|_| CalculatorError::Overflow)?;
    Ok((if negative { -quotient } else { quotient }, remainder != 0))
}

fn format_scaled(scaled: i128) -> String {
    let sign = if scaled < 0 { "-" } else { "" };
    let absolute = scaled.abs();
    let integer = absolute / SCALE;
    let fraction = absolute % SCALE;
    if fraction == 0 {
        return format!("{sign}{integer}");
    }
    let fraction = format!("{fraction:012}").trim_end_matches('0').to_owned();
    format!("{sign}{integer}.{fraction}")
}

impl fmt::Display for Calculation {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        self.text.fmt(formatter)
    }
}
