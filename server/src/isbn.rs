//! ISBN reading and converting. The server-side twin of the app's
//! `add_book/isbn.dart`.

/// The bare digits of `raw`, possibly with a trailing `X`.
pub fn normalize(raw: &str) -> String {
    raw.chars()
        .filter(|c| c.is_ascii_digit() || matches!(c, 'x' | 'X'))
        .map(|c| c.to_ascii_uppercase())
        .collect()
}

/// The check digit of the twelve digits before it: weights alternate 1 and 3.
fn ean13_check(body: &[u8]) -> u8 {
    let sum: u32 = body
        .iter()
        .enumerate()
        .map(|(i, b)| u32::from(b - b'0') * if i % 2 == 0 { 1 } else { 3 })
        .sum();
    ((10 - sum % 10) % 10) as u8
}

/// The check character of an ISBN-10's first nine digits.
fn isbn10_check(body: &[u8]) -> char {
    let sum: u32 = body
        .iter()
        .enumerate()
        .map(|(i, b)| (10 - i as u32) * u32::from(b - b'0'))
        .sum();
    match (11 - sum % 11) % 11 {
        10 => 'X',
        n => char::from(b'0' + n as u8),
    }
}

/// Thirteen digits, a book prefix, and the right check digit. 979-0 is sheet
/// music.
fn is_isbn13(digits: &str) -> bool {
    let b = digits.as_bytes();
    b.len() == 13
        && b.iter().all(u8::is_ascii_digit)
        && (digits.starts_with("978") || digits.starts_with("979"))
        && !digits.starts_with("9790")
        && ean13_check(&b[..12]) == b[12] - b'0'
}

/// The ISBN-13 form of whatever a person or a catalogue writes: hyphens,
/// spaces, ten digits, or the nine of an SBN from before 1970. None when it is
/// not an ISBN.
pub fn to_isbn13(raw: &str) -> Option<String> {
    let mut digits = normalize(raw);
    if is_isbn13(&digits) {
        return Some(digits);
    }
    if digits.len() == 9 {
        digits.insert(0, '0');
    }
    let b = digits.as_bytes();
    if b.len() != 10
        || !b[..9].iter().all(u8::is_ascii_digit)
        || isbn10_check(&b[..9]) != char::from(b[9])
    {
        return None;
    }
    let body = format!("978{}", &digits[..9]);
    let check = ean13_check(body.as_bytes());
    Some(format!("{body}{check}"))
}

/// The ISBN-10 form, which records made before 2007 are filed under. A 979
/// number has none.
pub fn to_isbn10(isbn13: &str) -> Option<String> {
    let digits = normalize(isbn13);
    if !is_isbn13(&digits) || !digits.starts_with("978") {
        return None;
    }
    let body = &digits[3..12];
    Some(format!("{body}{}", isbn10_check(body.as_bytes())))
}

/// The ISBN in `text` when an ISBN is all it is. "Emil 9780441013593" is a
/// title with a number in it.
pub fn typed(text: &str) -> Option<String> {
    let mut letters = 0;
    for c in text.chars() {
        letters = if c.is_alphabetic() { letters + 1 } else { 0 };
        if letters == 2 {
            return None;
        }
    }
    to_isbn13(text)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accepts_what_people_write_and_nothing_else() {
        assert_eq!(
            to_isbn13("978-0-441-01359-3").as_deref(),
            Some("9780441013593")
        );
        assert_eq!(to_isbn13("0441013597").as_deref(), Some("9780441013593"));
        assert_eq!(to_isbn13("080442957x").as_deref(), Some("9780804429573"));
        assert_eq!(to_isbn13("9791234567896").as_deref(), Some("9791234567896"));
        assert_eq!(to_isbn13("9780441013594"), None, "wrong check digit");
        assert_eq!(to_isbn13("4006381333931"), None, "not a book");
        assert_eq!(to_isbn13("9790000000005"), None, "sheet music");
        assert_eq!(to_isbn13("X441013597"), None);
        assert_eq!(to_isbn13(""), None);
    }

    #[test]
    fn a_nine_digit_sbn_is_an_isbn10_without_its_zero() {
        assert_eq!(to_isbn13("441013597").as_deref(), Some("9780441013593"));
    }

    #[test]
    fn converts_back_to_ten_digits() {
        assert_eq!(to_isbn10("9780441013593").as_deref(), Some("0441013597"));
        assert_eq!(to_isbn10("9780804429573").as_deref(), Some("080442957X"));
        assert_eq!(to_isbn10("9791234567896"), None, "979 has no short form");
    }

    #[test]
    fn a_title_with_a_number_in_it_is_not_an_isbn() {
        assert!(typed("978-0-441-01359-3").is_some());
        assert!(
            typed("ISBN 9780441013593").is_none(),
            "same rule as the app"
        );
        assert!(typed("1984").is_none());
    }
}
