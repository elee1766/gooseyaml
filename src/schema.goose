// Strict YAML 1.2 Core Schema scalar resolution (Section 10.3.2) and double-quoted escape decoding.
namespace yamltext;

import std;
import math;

enum CoreKind {
    Null,
    Bool,
    Int,
    Uint,
    Float,
    Str,
}

// Check if plain scalar matches YAML 1.2 Core Schema `null` (`~`, `null`, `Null`, `NULL`, or empty).
inline fn is_core_null(s: const u8[:]) -> bool {
    if s.len == 0 { return true; }
    if s.len == 1 && s[0] == '~' { return true; }
    if s.len == 4 {
        return s == "null" || s == "Null" || s == "NULL";
    }
    return false;
}

// Parse YAML 1.2 Core Schema boolean (`true`/`True`/`TRUE`, `false`/`False`/`FALSE`).
inline fn parse_core_bool(s: const u8[:]) -> bool, bool {
    if s.len == 4 && (s == "true" || s == "True" || s == "TRUE") { return true, true; }
    if s.len == 5 && (s == "false" || s == "False" || s == "FALSE") { return false, true; }
    return false, false;
}

// Parse YAML 1.2 Core Schema signed 64-bit integer:
//   [-+]?[0-9]+  |  0o[0-7]+  |  0x[0-9a-fA-F]+
fn parse_core_i64(s: const u8[:]) -> i64, bool {
    if s.len == 0 { return 0, false; }
    var i: i64 = 0;
    var neg = false;
    if s[0] == '-' { neg = true; i = 1; }
    else if s[0] == '+' { i = 1; }
    if i >= s.len { return 0, false; }

    // 0x hex or 0o octal (unsigned in YAML 1.2 Core Schema, allow optional sign for convenience)
    if s[i] == '0' && i + 2 <= s.len && (s[i + 1] == 'x' || s[i + 1] == 'o') {
        let base: u64 = if s[i + 1] == 'x' { 16 } else { 8 };
        i += 2;
        if i >= s.len { return 0, false; }
        var acc: u64 = 0;
        while i < s.len {
            let c = s[i];
            var d: u64 = 255;
            if c >= '0' && c <= '9' { d = c - '0'; }
            else if base == 16 && c >= 'a' && c <= 'f' { d = (c - 'a') + 10; }
            else if base == 16 && c >= 'A' && c <= 'F' { d = (c - 'A') + 10; }
            if d >= base { return 0, false; }
            if acc > (9223372036854775807 - d) / base { return 0, false; }
            acc = acc * base + d;
            i += 1;
        }
        return if neg { -(acc as! i64) } else { acc as! i64 }, true;
    }

    // Decimal: [-+]?[0-9]+
    var acc: u64 = 0;
    let limit: u64 = if neg { 9223372036854775808 } else { 9223372036854775807 };
    while i < s.len {
        let c = s[i];
        if c < '0' || c > '9' { return 0, false; }
        let d: u64 = c - '0';
        if acc > (limit - d) / 10 { return 0, false; }
        acc = acc * 10 + d;
        i += 1;
    }
    if neg {
        if acc == 9223372036854775808 { return (-9223372036854775807) - 1, true; }
        return -(acc as! i64), true;
    }
    return acc as! i64, true;
}

// Parse YAML 1.2 Core Schema unsigned 64-bit integer.
fn parse_core_u64(s: const u8[:]) -> u64, bool {
    if s.len == 0 { return 0, false; }
    var i: i64 = 0;
    if s[0] == '+' { i = 1; }
    if i >= s.len { return 0, false; }

    if s[i] == '0' && i + 2 <= s.len && (s[i + 1] == 'x' || s[i + 1] == 'o') {
        let base: u64 = if s[i + 1] == 'x' { 16 } else { 8 };
        i += 2;
        if i >= s.len { return 0, false; }
        var acc: u64 = 0;
        let max_u: u64 = 18446744073709551615;
        while i < s.len {
            let c = s[i];
            var d: u64 = 255;
            if c >= '0' && c <= '9' { d = c - '0'; }
            else if base == 16 && c >= 'a' && c <= 'f' { d = (c - 'a') + 10; }
            else if base == 16 && c >= 'A' && c <= 'F' { d = (c - 'A') + 10; }
            if d >= base { return 0, false; }
            if acc > (max_u - d) / base { return 0, false; }
            acc = acc * base + d;
            i += 1;
        }
        return acc, true;
    }

    var acc: u64 = 0;
    let max_u: u64 = 18446744073709551615;
    while i < s.len {
        let c = s[i];
        if c < '0' || c > '9' { return 0, false; }
        let d: u64 = c - '0';
        if acc > (max_u - d) / 10 { return 0, false; }
        acc = acc * 10 + d;
        i += 1;
    }
    return acc, true;
}

// Parse YAML 1.2 Core Schema float:
//   [-+]?(\.[0-9]+|[0-9]+(\.[0-9]*)?)([eE][-+]?[0-9]+)?
//   [-+]?(\.inf|\.Inf|\.INF)  |  \.nan|\.NaN|\.NAN
fn parse_core_f64(s: const u8[:]) -> f64, bool {
    if s.len == 0 { return 0.0, false; }
    if s == ".nan" || s == ".NaN" || s == ".NAN" {
        return 0.0 / 0.0, true;
    }
    var i: i64 = 0;
    var neg = false;
    if s[0] == '-' { neg = true; i = 1; }
    else if s[0] == '+' { i = 1; }
    if i >= s.len { return 0.0, false; }

    let rem = s[i..];
    if rem == ".inf" || rem == ".Inf" || rem == ".INF" {
        let inf = 1.0 / 0.0;
        return if neg { -inf } else { inf }, true;
    }

    var int_digits: i32 = 0;
    var frac_digits: i32 = 0;
    var mantissa: u64 = 0;
    var sig_digits: i32 = 0;
    var val: f64 = 0.0;
    while i < s.len && s[i] >= '0' && s[i] <= '9' {
        let d: u64 = s[i] - '0';
        val = val * 10.0 + d;
        if sig_digits > 0 || d != 0 {
            if sig_digits < 18 {
                mantissa = mantissa * 10 + d;
                sig_digits += 1;
            } else {
                sig_digits = 19; // overflow fast exact path
            }
        }
        int_digits += 1;
        i += 1;
    }
    var has_dot = false;
    if i < s.len && s[i] == '.' {
        has_dot = true;
        i += 1;
        var scale: f64 = 0.1;
        while i < s.len && s[i] >= '0' && s[i] <= '9' {
            let d: u64 = s[i] - '0';
            val += d * scale;
            scale *= 0.1;
            if sig_digits > 0 || d != 0 {
                if sig_digits < 18 {
                    mantissa = mantissa * 10 + d;
                    sig_digits += 1;
                } else {
                    sig_digits = 19;
                }
            }
            frac_digits += 1;
            i += 1;
        }
    }
    if int_digits == 0 && frac_digits == 0 { return 0.0, false; }

    var exp: i32 = 0;
    var has_exp = false;
    if i < s.len && (s[i] == 'e' || s[i] == 'E') {
        has_exp = true;
        i += 1;
        var eneg = false;
        if i < s.len && s[i] == '-' { eneg = true; i += 1; }
        else if i < s.len && s[i] == '+' { i += 1; }
        var edig: i32 = 0;
        while i < s.len && s[i] >= '0' && s[i] <= '9' {
            if exp < 10000 { exp = exp * 10 + (s[i] - '0'); }
            edig += 1;
            i += 1;
        }
        if edig == 0 { return 0.0, false; }
        if eneg { exp = -exp; }
    }
    if i != s.len { return 0.0, false; }

    // Single-rounding exact IEEE-754 fast path (mantissa <= 15 sig digits and 10^|e| exact in f64)
    const POW10: f64[23] = [
        1.0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11,
        1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22
    ];
    let total_exp = exp - frac_digits;
    if sig_digits <= 15 && total_exp >= -22 && total_exp <= 22 {
        let m_f64: f64 = mantissa;
        if total_exp >= 0 {
            val = m_f64 * POW10[total_exp];
        } else {
            val = m_f64 / POW10[-total_exp];
        }
    } else if has_exp {
        val *= pow(10.0, exp * 1.0);
    }
    let _ = has_dot;
    return if neg { -val } else { val }, true;
}

// Classify a plain scalar under YAML 1.2 Core Schema.
fn classify_core_plain(s: const u8[:]) -> CoreKind {
    if is_core_null(s) { return CoreKind.Null; }
    let _, bok = parse_core_bool(s);
    if bok { return CoreKind.Bool; }
    let _, iok = parse_core_i64(s);
    if iok { return CoreKind.Int; }
    let _, uok = parse_core_u64(s);
    if uok { return CoreKind.Uint; }
    let _, fok = parse_core_f64(s);
    if fok { return CoreKind.Float; }
    return CoreKind.Str;
}

// Encode a Unicode codepoint as UTF-8 into `out`.
fn push_utf8(out: u8[>..]&, cp: u32) {
    if cp < 0x80 {
        out.push(cp as! u8);
    } else if cp < 0x800 {
        out.push((0xC0 | (cp >> 6)) as! u8);
        out.push((0x80 | (cp & 0x3F)) as! u8);
    } else if cp < 0x10000 {
        out.push((0xE0 | (cp >> 12)) as! u8);
        out.push((0x80 | ((cp >> 6) & 0x3F)) as! u8);
        out.push((0x80 | (cp & 0x3F)) as! u8);
    } else if cp <= 0x10FFFF {
        out.push((0xF0 | (cp >> 18)) as! u8);
        out.push((0x80 | ((cp >> 12) & 0x3F)) as! u8);
        out.push((0x80 | ((cp >> 6) & 0x3F)) as! u8);
        out.push((0x80 | (cp & 0x3F)) as! u8);
    }
}

inline fn hex_digit(c: u8) -> i32 {
    if c >= '0' && c <= '9' { return c - '0'; }
    if c >= 'a' && c <= 'f' { return (c - 'a') + 10; }
    if c >= 'A' && c <= 'F' { return (c - 'A') + 10; }
    return -1;
}

fn parse_hex_n(s: const u8[:], pos: i64, n: i64) -> u32, bool {
    if pos + n > s.len { return 0, false; }
    var v: u32 = 0;
    for k in n {
        let d = hex_digit(s[pos + k]);
        if d < 0 { return 0, false; }
        v = (v << 4) | (d as! u32);
    }
    return v, true;
}

// Check if a string needs quoting when marshaled as YAML 1.2 plain scalar.
fn needs_yaml_quoting(s: const u8[:]) -> bool {
    if s.len == 0 { return true; }
    // Leading/trailing whitespace
    let first = s[0];
    let last = s[s.len - 1];
    if first == ' ' || first == '\t' || last == ' ' || last == '\t' { return true; }
    // Leading indicator characters
    if first == '-' || first == '?' || first == ':' || first == ',' || first == '[' || first == ']'
        || first == '{' || first == '}' || first == '#' || first == '&' || first == '*'
        || first == '!' || first == '|' || first == '>' || first == '\'' || first == '"'
        || first == '%' || first == '@' || first == '`' {
        return true;
    }
    // Would resolve to null/bool/number under Core Schema
    if classify_core_plain(s) != CoreKind.Str { return true; }
    // Contains control chars, newlines, flow indicators, `: `, ` #`, or trailing `:`
    if last == ':' { return true; }
    for i in s.len {
        let c = s[i];
        if c < 32 || c == 127 || c == '\n' || c == '\r' || c == '\t' { return true; }
        if c == ',' || c == '[' || c == ']' || c == '{' || c == '}' { return true; }
        if c == ':' && i + 1 < s.len && (s[i + 1] == ' ' || s[i + 1] == '\t') { return true; }
        if c == '#' && i > 0 && (s[i - 1] == ' ' || s[i - 1] == '\t') { return true; }
    }
    return false;
}
