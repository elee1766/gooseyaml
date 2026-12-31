// High-level Options, stack-resident Error, and Nullable<T> types for namespace `yaml`.
namespace yaml;

import std;
import .token;

struct Options {
    reject_unknown_names:         bool = false,
    allow_duplicate_names:        bool = false,
    match_case_insensitive_names: bool = false,
    resolve_aliases:              bool = true,
    indent:                       i32  = 2,
    flow:                         bool = false,
    omit_zero_struct_fields:      bool = false,
}

struct Error {
    ok:      bool      = true,
    offset:  i64       = 0,
    line:    i32       = 1,
    col:     i32       = 1,
    message: u8[..128] = "",
}

struct Nullable<T> {
    present: bool = false,
    value:   T,
}

fn ok_error() -> Error {
    return Error { ok: true, .. };
}

fn set_err(err: Error&, msg: const u8[:], m: yamltext::Mark) -> bool {
    err.ok = false;
    err.offset = m.offset;
    err.line = m.line;
    err.col = m.col;
    err.message.clear();
    let n = if msg.len <= 128 { msg.len } else { 128 };
    err.message.append(msg[..n]);
    return false;
}

fn set_err_at(src: const u8[:], err: Error&, msg: const u8[:], offset: u32) -> bool {
    return set_err(err, msg, yamltext::mark_at(src, offset));
}

fn set_syntax(err: Error&, se: const yamltext::SyntaxError&) -> bool {
    err.ok = false;
    err.offset = se.offset;
    err.line = se.line;
    err.col = se.col;
    err.message.clear();
    err.message.append(se.message);
    return false;
}
