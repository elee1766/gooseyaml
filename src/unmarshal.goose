// Zero-DOM semantic YAML 1.2 unmarshaling via Goose `const for` reflection over `yamltext::Decoder`.
// Optimized for Goose's memory model:
// - Zero-copy scalar key matching (no `kbuf` copy on hot path)
// - Ordered-field `next_fidx` hint (O(1) first-check match for ordered YAML structs)
// - In-place array emplacement (`out.push(default)` -> decode directly into `out[len-1]`)
// - Zero `peek_event` overhead in mapping loops
namespace yaml;

import std;
import .token;
import .schema;
import .scanner;
import .decoder;
import .options;

// Construct default/zero value for T (honoring struct field `= ...` defaults).
fn default_value<T>() -> T {
    const if same<T, i64> || same<T, i32> || same<T, i16> || same<T, i8>
          || same<T, u64> || same<T, u32> || same<T, u16> || same<T, u8> {
        return 0;
    } else const if same<T, f64> || same<T, f32> {
        return 0.0;
    } else const if same<T, bool> {
        return false;
    } else const if same<T, u8[>..]> {
        var s: u8[>..] = [];
        return s;
    } else {
        const for <C> in [8, 16, 24, 32, 48, 64, 128, 256] {
            const if same<T, u8[..C]> {
                var s: u8[..C] = "";
                return s;
            }
        }
        return T {
            const for <N, A, U> in fields<T> {
                const if !has_default<A> {
                    A: default_value<U>(),
                },
            },
            ..
        };
    }
}

fn eq_fold_ascii(a: const u8[:], b: const u8[:]) -> bool {
    guard a.len == b.len else { return false; }
    for i in a.len {
        var ca = a[i];
        var cb = b[i];
        if ca >= 'A' && ca <= 'Z' { ca += 32; }
        if cb >= 'A' && cb <= 'Z' { cb += 32; }
        if ca != cb { return false; }
    }
    return true;
}

inline fn key_matches(key: const u8[:], field_name: const u8[:], ci: bool) -> bool {
    if !ci { return key == field_name; }
    return eq_fold_ascii(key, field_name);
}

// Optional field-name mapping hook (override `fn yaml::field_name(v: MyType&, name: const u8[:]) -> const u8[:]`).
inline fn field_name<T>(v: T&, name: const u8[:]) -> const u8[:] {
    let _ = v;
    return name;
}

// --- Primitive unmarshal_yaml_from overloads ---

fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: i64&, opts: const Options&, err: Error&) -> bool {
    let _ = opts;
    let ev, ok = yamltext::next_event(src, dec);
    guard ok else { return set_syntax(err, dec.s.err); }
    guard ev.kind == yamltext::EventKind.Scalar else { return set_err_at(src, err, "expected integer scalar", ev.offset); }
    let s = yamltext::event_text(src, dec, ev);
    if ev.style == yamltext::ScalarStyle.Plain && yamltext::is_core_null(s) {
        out = 0;
        return true;
    }
    let v, iok = yamltext::parse_core_i64(s);
    guard iok else { return set_err_at(src, err, "invalid i64 scalar", ev.offset); }
    out = v;
    return true;
}

fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: i32&, opts: const Options&, err: Error&) -> bool {
    let _ = opts;
    let ev, ok = yamltext::next_event(src, dec);
    guard ok else { return set_syntax(err, dec.s.err); }
    guard ev.kind == yamltext::EventKind.Scalar else { return set_err_at(src, err, "expected integer scalar", ev.offset); }
    let s = yamltext::event_text(src, dec, ev);
    if ev.style == yamltext::ScalarStyle.Plain && yamltext::is_core_null(s) {
        out = 0;
        return true;
    }
    let v, iok = yamltext::parse_core_i64(s);
    guard iok && v >= -2147483648 && v <= 2147483647 else { return set_err_at(src, err, "invalid or overflowing i32 scalar", ev.offset); }
    out = v as! i32;
    return true;
}

fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: i16&, opts: const Options&, err: Error&) -> bool {
    var v: i64 = 0;
    guard unmarshal_yaml_from(src, dec, v, opts, err) else { return false; }
    guard v >= -32768 && v <= 32767 else { return set_err(err, "i16 overflow", yamltext::sc_mark(dec.s)); }
    out = v as! i16;
    return true;
}

fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: i8&, opts: const Options&, err: Error&) -> bool {
    var v: i64 = 0;
    guard unmarshal_yaml_from(src, dec, v, opts, err) else { return false; }
    guard v >= -128 && v <= 127 else { return set_err(err, "i8 overflow", yamltext::sc_mark(dec.s)); }
    out = v as! i8;
    return true;
}

fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: u64&, opts: const Options&, err: Error&) -> bool {
    let _ = opts;
    let ev, ok = yamltext::next_event(src, dec);
    guard ok else { return set_syntax(err, dec.s.err); }
    guard ev.kind == yamltext::EventKind.Scalar else { return set_err_at(src, err, "expected unsigned integer scalar", ev.offset); }
    let s = yamltext::event_text(src, dec, ev);
    if ev.style == yamltext::ScalarStyle.Plain && yamltext::is_core_null(s) {
        out = 0;
        return true;
    }
    let v, uok = yamltext::parse_core_u64(s);
    guard uok else { return set_err_at(src, err, "invalid u64 scalar", ev.offset); }
    out = v;
    return true;
}

fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: u32&, opts: const Options&, err: Error&) -> bool {
    var v: u64 = 0;
    guard unmarshal_yaml_from(src, dec, v, opts, err) else { return false; }
    guard v <= 4294967295 else { return set_err(err, "u32 overflow", yamltext::sc_mark(dec.s)); }
    out = v as! u32;
    return true;
}

fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: u16&, opts: const Options&, err: Error&) -> bool {
    var v: u64 = 0;
    guard unmarshal_yaml_from(src, dec, v, opts, err) else { return false; }
    guard v <= 65535 else { return set_err(err, "u16 overflow", yamltext::sc_mark(dec.s)); }
    out = v as! u16;
    return true;
}

fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: u8&, opts: const Options&, err: Error&) -> bool {
    var v: u64 = 0;
    guard unmarshal_yaml_from(src, dec, v, opts, err) else { return false; }
    guard v <= 255 else { return set_err(err, "u8 overflow", yamltext::sc_mark(dec.s)); }
    out = v as! u8;
    return true;
}

fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: f64&, opts: const Options&, err: Error&) -> bool {
    let _ = opts;
    let ev, ok = yamltext::next_event(src, dec);
    guard ok else { return set_syntax(err, dec.s.err); }
    guard ev.kind == yamltext::EventKind.Scalar else { return set_err_at(src, err, "expected float scalar", ev.offset); }
    let s = yamltext::event_text(src, dec, ev);
    if ev.style == yamltext::ScalarStyle.Plain && yamltext::is_core_null(s) {
        out = 0.0;
        return true;
    }
    let v, fok = yamltext::parse_core_f64(s);
    guard fok else { return set_err_at(src, err, "invalid f64 scalar", ev.offset); }
    out = v;
    return true;
}

fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: f32&, opts: const Options&, err: Error&) -> bool {
    var v: f64 = 0.0;
    guard unmarshal_yaml_from(src, dec, v, opts, err) else { return false; }
    out = v as! f32;
    return true;
}

fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: bool&, opts: const Options&, err: Error&) -> bool {
    let _ = opts;
    let ev, ok = yamltext::next_event(src, dec);
    guard ok else { return set_syntax(err, dec.s.err); }
    guard ev.kind == yamltext::EventKind.Scalar else { return set_err_at(src, err, "expected bool scalar", ev.offset); }
    let s = yamltext::event_text(src, dec, ev);
    if ev.style == yamltext::ScalarStyle.Plain && yamltext::is_core_null(s) {
        out = false;
        return true;
    }
    let v, bok = yamltext::parse_core_bool(s);
    guard bok else { return set_err_at(src, err, "invalid YAML 1.2 Core Schema bool scalar", ev.offset); }
    out = v;
    return true;
}

fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: u8[>..]&, opts: const Options&, err: Error&) -> bool {
    let _ = opts;
    let ev, ok = yamltext::next_event(src, dec);
    guard ok else { return set_syntax(err, dec.s.err); }
    guard ev.kind == yamltext::EventKind.Scalar else { return set_err_at(src, err, "expected string scalar", ev.offset); }
    out.clear();
    let s = yamltext::event_text(src, dec, ev);
    if ev.style == yamltext::ScalarStyle.Plain && yamltext::is_core_null(s) {
        return true;
    }
    out.append(s);
    return true;
}

// Nullable<T> helper + primitive overloads.
fn unmarshal_nullable<T>(src: const u8[:], dec: yamltext::Decoder&, out: Nullable<T>&, opts: const Options&, err: Error&) -> bool {
    let pev, ok = yamltext::peek_event(src, dec);
    guard ok else { return set_syntax(err, dec.s.err); }
    if pev.kind == yamltext::EventKind.Scalar && pev.style == yamltext::ScalarStyle.Plain {
        let s = yamltext::event_text(src, dec, pev);
        if yamltext::is_core_null(s) {
            let _, _ = yamltext::next_event(src, dec);
            out.present = false;
            return true;
        }
    }
    guard unmarshal_yaml_from(src, dec, out.value, opts, err) else { return false; }
    out.present = true;
    return true;
}

fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: Nullable<i64>&, opts: const Options&, err: Error&) -> bool { unmarshal_nullable(src, dec, out, opts, err) }
fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: Nullable<i32>&, opts: const Options&, err: Error&) -> bool { unmarshal_nullable(src, dec, out, opts, err) }
fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: Nullable<u64>&, opts: const Options&, err: Error&) -> bool { unmarshal_nullable(src, dec, out, opts, err) }
fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: Nullable<f64>&, opts: const Options&, err: Error&) -> bool { unmarshal_nullable(src, dec, out, opts, err) }
fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: Nullable<bool>&, opts: const Options&, err: Error&) -> bool { unmarshal_nullable(src, dec, out, opts, err) }

// Dynamic sequence helper with IN-PLACE emplacement (zero element copy on push!).
fn unmarshal_array<T>(src: const u8[:], dec: yamltext::Decoder&, out: T[>..]&, opts: const Options&, err: Error&) -> bool {
    let ev, ok = yamltext::next_event(src, dec);
    guard ok else { return set_syntax(err, dec.s.err); }
    out.clear();
    if ev.kind == yamltext::EventKind.Scalar && ev.style == yamltext::ScalarStyle.Plain
        && yamltext::is_core_null(yamltext::event_text(src, dec, ev)) {
        return true;
    }
    guard ev.kind == yamltext::EventKind.SeqStart else {
        return set_err_at(src, err, "expected YAML sequence", ev.offset);
    }
    while true {
        let pev, pok = yamltext::peek_event(src, dec);
        guard pok else { return set_syntax(err, dec.s.err); }
        if pev.kind == yamltext::EventKind.SeqEnd {
            let _, _ = yamltext::next_event(src, dec);
            return true;
        }
        out.push(default_value<T>());
        let idx = out.len - 1;
        guard unmarshal_yaml_from(src, dec, out[idx], opts, err) else {
            out.pop();
            return false;
        }
    }
    return true;
}

fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: i64[>..]&, opts: const Options&, err: Error&) -> bool { unmarshal_array(src, dec, out, opts, err) }
fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: i32[>..]&, opts: const Options&, err: Error&) -> bool { unmarshal_array(src, dec, out, opts, err) }
fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: u64[>..]&, opts: const Options&, err: Error&) -> bool { unmarshal_array(src, dec, out, opts, err) }
fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: u32[>..]&, opts: const Options&, err: Error&) -> bool { unmarshal_array(src, dec, out, opts, err) }
fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: f64[>..]&, opts: const Options&, err: Error&) -> bool { unmarshal_array(src, dec, out, opts, err) }
fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: f32[>..]&, opts: const Options&, err: Error&) -> bool { unmarshal_array(src, dec, out, opts, err) }
fn unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: bool[>..]&, opts: const Options&, err: Error&) -> bool { unmarshal_array(src, dec, out, opts, err) }

// Helper: decode mapping pairs of a struct directly with ZERO key copy, ZERO peek_event,
// and an ordered-field `next_fidx` hint (matches in 1 comparison for ordered YAML!).
recursive fn unmarshal_struct_pairs<T>(
    src: const u8[:],
    dec: yamltext::Decoder&,
    out: T&,
    opts: const Options&,
    err: Error&,
    explicit_mask: u64&,
    merged_mask: u64&,
    is_merge: bool,
) -> bool {
    var next_fidx: u64 = 0;
    while true {
        let kev, kok = yamltext::next_event(src, dec);
        guard kok else { return set_syntax(err, dec.s.err); }
        if kev.kind == yamltext::EventKind.MapEnd {
            return true;
        }
        guard kev.kind == yamltext::EventKind.Scalar else {
            return set_err_at(src, err, "expected scalar mapping key for struct", kev.offset);
        }

        // Handle YAML merge key `<<` (only when plain scalar `<<`, not quoted `"<<"`)
        if kev.style == yamltext::ScalarStyle.Plain && kev.len == 2 {
            let ks = yamltext::event_text(src, dec, kev);
            if ks[0] == '<' && ks[1] == '<' {
                let vpev, vpok = yamltext::peek_event(src, dec);
                guard vpok else { return set_syntax(err, dec.s.err); }
                if vpev.kind == yamltext::EventKind.MapStart {
                    let _, _ = yamltext::next_event(src, dec);
                    guard unmarshal_struct_pairs(src, dec, out, opts, err, explicit_mask, merged_mask, true) else { return false; }
                    continue;
                }
                if vpev.kind == yamltext::EventKind.SeqStart {
                    let _, _ = yamltext::next_event(src, dec);
                    while true {
                        let mev, mok = yamltext::next_event(src, dec);
                        guard mok else { return set_syntax(err, dec.s.err); }
                        if mev.kind == yamltext::EventKind.SeqEnd { break; }
                        guard mev.kind == yamltext::EventKind.MapStart else {
                            return set_err_at(src, err, "merge sequence item must be a mapping", mev.offset);
                        }
                        guard unmarshal_struct_pairs(src, dec, out, opts, err, explicit_mask, merged_mask, true) else { return false; }
                    }
                    continue;
                }
                return set_err_at(src, err, "merge key '<<' value must be a mapping or sequence of mappings", vpev.offset);
            }
        }

        // Fast path: check expected ordered field `next_fidx` first, then fallback scan (ZERO key copy!)
        var matched = false;
        var fidx: u64 = 0;
        const for <N, A, U> in fields<T> {
            if !matched && fidx == next_fidx {
                let wire = field_name(out, N);
                if wire.len > 0 && key_matches(yamltext::event_text(src, dec, kev), wire, opts.match_case_insensitive_names) {
                    matched = true;
                    next_fidx = fidx + 1;
                    let bit: u64 = if fidx < 64 { (1 as u64) << fidx } else { 0 };
                    if is_merge {
                        if (explicit_mask & bit) != 0 || (merged_mask & bit) != 0 {
                            guard yamltext::skip_value(src, dec) else { return set_syntax(err, dec.s.err); }
                        } else {
                            guard unmarshal_yaml_from(src, dec, out.A, opts, err) else { return false; }
                            merged_mask |= bit;
                        }
                    } else {
                        if !opts.allow_duplicate_names && bit != 0 && (explicit_mask & bit) != 0 {
                            return set_err_at(src, err, "duplicate mapping key", kev.offset);
                        }
                        guard unmarshal_yaml_from(src, dec, out.A, opts, err) else { return false; }
                        explicit_mask |= bit;
                    }
                }
            }
            fidx += 1;
        }
        if !matched {
            fidx = 0;
            const for <N, A, U> in fields<T> {
                if !matched {
                    let wire = field_name(out, N);
                    if wire.len > 0 && key_matches(yamltext::event_text(src, dec, kev), wire, opts.match_case_insensitive_names) {
                        matched = true;
                        next_fidx = fidx + 1;
                        let bit: u64 = if fidx < 64 { (1 as u64) << fidx } else { 0 };
                        if is_merge {
                            if (explicit_mask & bit) != 0 || (merged_mask & bit) != 0 {
                                guard yamltext::skip_value(src, dec) else { return set_syntax(err, dec.s.err); }
                            } else {
                                guard unmarshal_yaml_from(src, dec, out.A, opts, err) else { return false; }
                                merged_mask |= bit;
                            }
                        } else {
                            if !opts.allow_duplicate_names && bit != 0 && (explicit_mask & bit) != 0 {
                                return set_err_at(src, err, "duplicate mapping key", kev.offset);
                            }
                            guard unmarshal_yaml_from(src, dec, out.A, opts, err) else { return false; }
                            explicit_mask |= bit;
                        }
                    }
                }
                fidx += 1;
            }
        }
        if !matched {
            if opts.reject_unknown_names && !is_merge {
                return set_err_at(src, err, "unknown struct field in YAML mapping", kev.offset);
            }
            guard yamltext::skip_value(src, dec) else { return set_syntax(err, dec.s.err); }
        }
    }
    return true;
}

// Enum helper: wire any unit enum with a 1-line `yaml::unmarshal_yaml_from` overload (matching `goosejson`).
fn unmarshal_enum<E>(src: const u8[:], dec: yamltext::Decoder&, out: E&, opts: const Options&, err: Error&) -> bool {
    let ev, ok = yamltext::next_event(src, dec);
    guard ok else { return set_syntax(err, dec.s.err); }
    guard ev.kind == yamltext::EventKind.Scalar else { return set_err_at(src, err, "expected enum string scalar", ev.offset); }
    let s = yamltext::event_text(src, dec, ev);
    const for <VN, V> in variants<E> {
        if key_matches(s, VN, opts.match_case_insensitive_names) {
            out = V;
            return true;
        }
    }
    return set_err_at(src, err, "unknown enum variant", ev.offset);
}

// Generic struct and fixed-cap string `u8[..C]` overload.
fn unmarshal_yaml_from<T>(src: const u8[:], dec: yamltext::Decoder&, out: T&, opts: const Options&, err: Error&) -> bool {
    // Fixed-capacity strings `u8[..C]` and arrays of them `u8[..C][>..]`
    const for <C> in [8, 16, 24, 32, 48, 64, 128, 256] {
        const if same<T, u8[..C]> {
            let ev, ok = yamltext::next_event(src, dec);
            guard ok else { return set_syntax(err, dec.s.err); }
            guard ev.kind == yamltext::EventKind.Scalar else { return set_err_at(src, err, "expected string scalar", ev.offset); }
            let s = yamltext::event_text(src, dec, ev);
            out.clear();
            if ev.style == yamltext::ScalarStyle.Plain && yamltext::is_core_null(s) {
                return true;
            }
            guard s.len <= C else { return set_err_at(src, err, "string exceeds fixed capacity", ev.offset); }
            out.append(s);
            return true;
        }
        const if same<T, u8[..C][>..]> {
            return unmarshal_array(src, dec, out, opts, err);
        }
    }

    // Struct mapping
    let ev, ok = yamltext::next_event(src, dec);
    guard ok else { return set_syntax(err, dec.s.err); }
    if ev.kind == yamltext::EventKind.Scalar && ev.style == yamltext::ScalarStyle.Plain
        && yamltext::is_core_null(yamltext::event_text(src, dec, ev)) {
        return true;
    }
    guard ev.kind == yamltext::EventKind.MapStart else {
        return set_err_at(src, err, "expected YAML mapping for struct", ev.offset);
    }
    var explicit_mask: u64 = 0;
    var merged_mask: u64 = 0;
    return unmarshal_struct_pairs(src, dec, out, opts, err, explicit_mask, merged_mask, false);
}

// Top-level unmarshal of the first document in `src` directly into `out` (zero DOM!).
fn unmarshal_with<T>(src: const u8[:], out: T&, opts: const Options&, err: Error&) -> bool {
    var dec = yamltext::Decoder { .. };
    yamltext::init_decoder(dec, src, opts.resolve_aliases);
    let e0, ok0 = yamltext::next_event(src, dec);
    guard ok0 && e0.kind == yamltext::EventKind.StreamStart else { return set_syntax(err, dec.s.err); }
    let e1, ok1 = yamltext::next_event(src, dec);
    guard ok1 else { return set_syntax(err, dec.s.err); }
    if e1.kind == yamltext::EventKind.StreamEnd {
        return true;
    }
    guard e1.kind == yamltext::EventKind.DocStart else { return set_err_at(src, err, "expected document start", e1.offset); }
    guard unmarshal_yaml_from(src, dec, out, opts, err) else { return false; }
    let e2, ok2 = yamltext::next_event(src, dec);
    guard ok2 && e2.kind == yamltext::EventKind.DocEnd else { return set_syntax(err, dec.s.err); }
    return true;
}

fn unmarshal<T>(src: const u8[:], out: T&) -> bool {
    let opts = Options { .. };
    var err = ok_error();
    return unmarshal_with(src, out, opts, err);
}
