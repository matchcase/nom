//! A writer for nom's canonical durable form.
//!
//! The backbone's `read-canonical` accepts a datum only when re-serializing it
//! reproduces the input byte for byte, so the client cannot encode with a
//! general s-expression writer and hope. `lexpr`'s writer disagrees with Chez's
//! in four ways, each of which makes a legal request fail as "input is not in
//! canonical form": it zero-pads `\x00;` where Chez writes the minimal `\x0;`,
//! it writes `\x0B;` and `\x0C;` where Chez writes `\v` and `\f`, it emits
//! lowercase hex digits, and it leaves U+0085 and U+2028 raw where Chez escapes
//! them. The last is not exotic -- U+2028 passes the composer's filter and
//! occurs in text pasted from the web, so a paste could be rejected outright.
//!
//! The escape table below was derived by running Chez's `write` over every
//! scalar value rather than read off its documentation.

use lexpr::Value;

/// Characters Chez escapes with a two-character sequence.
fn short_escape(scalar: u32) -> Option<char> {
    match scalar {
        7 => Some('a'),
        8 => Some('b'),
        9 => Some('t'),
        10 => Some('n'),
        11 => Some('v'),
        12 => Some('f'),
        13 => Some('r'),
        34 => Some('"'),
        92 => Some('\\'),
        _ => None,
    }
}

/// Characters Chez writes as `\xN;`, with minimal uppercase hex digits.
///
/// U+2029 is deliberately absent: Chez escapes U+2028 and leaves U+2029 alone,
/// and a writer that "helpfully" escaped both would fail the byte-exact check
/// just as surely as one that escaped neither.
fn hex_escaped(scalar: u32) -> bool {
    scalar <= 0x06
        || (0x0E..=0x1F).contains(&scalar)
        || scalar == 0x7F
        || scalar == 0x85
        || scalar == 0x2028
}

fn write_string(text: &str, out: &mut String) {
    out.push('"');
    for character in text.chars() {
        let scalar = character as u32;
        if let Some(escape) = short_escape(scalar) {
            out.push('\\');
            out.push(escape);
        } else if hex_escaped(scalar) {
            out.push_str(&format!("\\x{scalar:X};"));
        } else {
            out.push(character);
        }
    }
    out.push('"');
}

/// Whether a symbol's name can be written without Chez's `|...|` quoting.
///
/// This mirrors `canonical-symbol?` in the backbone. A name outside it is not
/// representable in the durable language at all, so it is rejected here rather
/// than encoded in a form the backbone would refuse.
fn plain_symbol(name: &str) -> bool {
    !name.is_empty()
        && name.chars().all(|character| {
            character.is_alphanumeric()
                || matches!(
                    character,
                    '-' | '_' | '.' | '/' | ':' | '?' | '!' | '+' | '*'
                )
        })
}

pub fn write_canonical(value: &Value, out: &mut String) -> Result<(), String> {
    match value {
        Value::Bool(true) => out.push_str("#t"),
        Value::Bool(false) => out.push_str("#f"),
        Value::Number(number) => match number.as_i64() {
            Some(integer) => out.push_str(&integer.to_string()),
            None => return Err(format!("{number} is not a canonical integer")),
        },
        Value::String(text) => write_string(text, out),
        Value::Symbol(name) => {
            if !plain_symbol(name) {
                return Err(format!("{name:?} is not a canonical symbol"));
            }
            out.push_str(name);
        }
        Value::Null => out.push_str("()"),
        Value::Cons(_) => {
            let items = value
                .to_ref_vec()
                .ok_or_else(|| "improper list is not canonical".to_owned())?;
            out.push('(');
            for (index, item) in items.iter().enumerate() {
                if index > 0 {
                    out.push(' ');
                }
                write_canonical(item, out)?;
            }
            out.push(')');
        }
        other => return Err(format!("{other} has no canonical form")),
    }
    Ok(())
}

pub fn to_canonical(value: &Value) -> Result<String, String> {
    let mut out = String::new();
    write_canonical(value, &mut out)?;
    Ok(out)
}
