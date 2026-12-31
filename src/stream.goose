// Multi-document YAML 1.2 streams (`---` separated documents) + parallel multi-core decoding (`par for`).
namespace yaml;

import std;
import .token;
import .simd_scan;
import .schema;
import .scanner;
import .decoder;
import .encoder;
import .options;
import .unmarshal;
import .marshal;

// Sequential multi-document unmarshal: decodes every `---` document in `src` directly into `out`.
fn unmarshal_stream_with<T>(src: const u8[:], out: T[>..]&, opts: const Options&, err: Error&) -> bool {
    out.clear();
    var dec = yamltext::Decoder { .. };
    yamltext::init_decoder(dec, src, opts.resolve_aliases);
    let e0, ok0 = yamltext::next_event(src, dec);
    guard ok0 && e0.kind == yamltext::EventKind.StreamStart else { return set_syntax(err, dec.s.err); }
    while true {
        let ev, ok = yamltext::next_event(src, dec);
        guard ok else { return set_syntax(err, dec.s.err); }
        if ev.kind == yamltext::EventKind.StreamEnd { return true; }
        guard ev.kind == yamltext::EventKind.DocStart else { return set_err_at(src, err, "expected document start", ev.offset); }
        out.push(default_value<T>());
        let idx = out.len - 1;
        guard unmarshal_yaml_from(src, dec, out[idx], opts, err) else {
            out.pop();
            return false;
        }
        let e2, ok2 = yamltext::next_event(src, dec);
        guard ok2 && e2.kind == yamltext::EventKind.DocEnd else { return set_syntax(err, dec.s.err); }
    }
    return true;
}

fn unmarshal_stream<T>(src: const u8[:], out: T[>..]&) -> bool {
    let opts = Options { .. };
    var err = ok_error();
    return unmarshal_stream_with(src, out, opts, err);
}

// Marshal a slice of items as a `---`-delimited multi-document YAML 1.2 stream.
fn marshal_stream_with<T>(items: T[:], out: u8[>..]&, opts: const Options&) {
    var enc = yamltext::Encoder { .. };
    yamltext::init_encoder(enc, opts.indent, opts.flow);
    for i in items.len {
        yamltext::write_doc_start(enc, out);
        marshal_yaml_to(enc, out, items[i], opts);
        if out.len > 0 && out[out.len - 1] != '\n' { out.push('\n'); }
    }
}

fn marshal_stream<T>(items: T[:], out: u8[>..]&) {
    let opts = Options { .. };
    marshal_stream_with(items, out, opts);
}

// ============================================================================
// Stackless Fast-Path Decoder for `par for` Multi-Document Parallel Unmarshal
// ============================================================================
// Designed for flat structs (scalars + fixed-cap `u8[..C]` strings + unit enums + nested flat structs)
// inside Kubernetes / config multi-doc streams (`---` separated).
// Uses ZERO heap/growable allocations so it runs directly inside Goose `par for` across all CPU cores!

inline fn trim_yaml_val(s: const u8[:]) -> const u8[:] {
    var lo: i64 = 0;
    var hi: i64 = s.len;
    while lo < hi && (s[lo] == ' ' || s[lo] == '\t') { lo += 1; }
    while hi > lo && (s[hi - 1] == ' ' || s[hi - 1] == '\t' || s[hi - 1] == '\r') { hi -= 1; }
    // Strip trailing unquoted comment (` #...`)
    if hi > lo && s[lo] != '"' && s[lo] != '\'' {
        for i in lo..hi {
            if s[i] == '#' && i > lo && (s[i - 1] == ' ' || s[i - 1] == '\t') {
                hi = i;
                while hi > lo && (s[hi - 1] == ' ' || s[hi - 1] == '\t') { hi -= 1; }
                break;
            }
        }
    }
    return s[lo..hi];
}

// Unquote simple single/double-quoted scalar without escape sequences (returns false if slow path needed).
inline fn unquote_simple(s: const u8[:]) -> const u8[:], bool, bool {
    if s.len >= 2 && s[0] == '"' && s[s.len - 1] == '"' {
        let inner = s[1..s.len - 1];
        for c in inner { if c == '\\' { return inner, true, false; } }
        return inner, true, true;
    }
    if s.len >= 2 && s[0] == '\'' && s[s.len - 1] == '\'' {
        let inner = s[1..s.len - 1];
        for c in inner { if c == '\'' { return inner, true, false; } }
        return inner, true, true;
    }
    return s, false, true;
}

fn fast_decode_scalar(val: const u8[:], quoted: bool, out: i64&) -> bool {
    if !quoted && yamltext::is_core_null(val) { out = 0; return true; }
    let v, ok = yamltext::parse_core_i64(val);
    if !ok { return false; }
    out = v;
    return true;
}

fn fast_decode_scalar(val: const u8[:], quoted: bool, out: i32&) -> bool {
    var v: i64 = 0;
    if !fast_decode_scalar(val, quoted, v) { return false; }
    if v < -2147483648 || v > 2147483647 { return false; }
    out = v as! i32;
    return true;
}

fn fast_decode_scalar(val: const u8[:], quoted: bool, out: u64&) -> bool {
    if !quoted && yamltext::is_core_null(val) { out = 0; return true; }
    let v, ok = yamltext::parse_core_u64(val);
    if !ok { return false; }
    out = v;
    return true;
}

fn fast_decode_scalar(val: const u8[:], quoted: bool, out: u32&) -> bool {
    var v: u64 = 0;
    if !fast_decode_scalar(val, quoted, v) { return false; }
    if v > 4294967295 { return false; }
    out = v as! u32;
    return true;
}

fn fast_decode_scalar(val: const u8[:], quoted: bool, out: f64&) -> bool {
    if !quoted && yamltext::is_core_null(val) { out = 0.0; return true; }
    let v, ok = yamltext::parse_core_f64(val);
    if !ok { return false; }
    out = v;
    return true;
}

fn fast_decode_scalar(val: const u8[:], quoted: bool, out: f32&) -> bool {
    var v: f64 = 0.0;
    if !fast_decode_scalar(val, quoted, v) { return false; }
    out = v as! f32;
    return true;
}

fn fast_decode_scalar(val: const u8[:], quoted: bool, out: bool&) -> bool {
    if !quoted && yamltext::is_core_null(val) { out = false; return true; }
    let v, ok = yamltext::parse_core_bool(val);
    if !ok { return false; }
    out = v;
    return true;
}

fn fast_decode_scalar<T>(val: const u8[:], quoted: bool, out: T&) -> bool {
    const for <C> in [8, 16, 24, 32, 48, 64, 128, 256] {
        const if same<T, u8[..C]> {
            out.clear();
            if !quoted && yamltext::is_core_null(val) { return true; }
            if val.len > C { return false; }
            out.append(val);
            return true;
        }
    }
    let _ = val;
    let _ = quoted;
    let _ = out;
    return false;
}

// Stackless single-document flat block-mapping decoder (returns false to signal fallback to full Decoder).
fn fast_decode_doc<T>(doc: const u8[:], base_indent: i32, start_pos: i64, out: T&, next_pos: i64&) -> bool {
    let n = doc.len;
    var p = start_pos;
    var expected_indent: i32 = -1;

    while p < n {
        let line_start = p;
        let line_end = yamltext::find_newline_simd(doc, p);
        var after_nl = line_end;
        if after_nl < n && doc[after_nl] == '\r' { after_nl += 1; }
        if after_nl < n && doc[after_nl] == '\n' { after_nl += 1; }

        let sp = yamltext::skip_spaces_simd(doc, line_start);
        if sp >= line_end || doc[sp] == '#' {
            p = after_nl;
            continue;
        }
        let ind = (sp - line_start) as! i32;
        if ind == 0 && line_end - sp >= 3 {
            let s3 = doc[sp..sp + 3];
            if (s3 == "---" || s3 == "...") && (line_end - sp == 3 || doc[sp + 3] == ' ' || doc[sp + 3] == '\t') {
                p = after_nl;
                continue;
            }
        }
        if ind < base_indent {
            next_pos = line_start;
            return true;
        }
        if expected_indent < 0 { expected_indent = ind; }
        if ind < expected_indent {
            next_pos = line_start;
            return true;
        }
        if ind > expected_indent { return false; }

        // Reject anchors/tags/aliases/flow on fast path (fall back cleanly to full Decoder)
        let first = doc[sp];
        if first == '&' || first == '*' || first == '!' || first == '{' || first == '[' || first == '?' || first == '-' {
            return false;
        }

        // Find ':' separator on this line
        var colon: i64 = -1;
        for i in sp..line_end {
            if doc[i] == ':' && (i + 1 == line_end || doc[i + 1] == ' ' || doc[i + 1] == '\t') {
                colon = i;
                break;
            }
        }
        if colon < 0 { return false; }

        let key = trim_yaml_val(doc[sp..colon]);
        if key == "<<" { return false; }
        let raw_val = trim_yaml_val(doc[colon + 1..line_end]);

        if raw_val.len > 0 {
            let vf = raw_val[0];
            if vf == '|' || vf == '>' || vf == '&' || vf == '*' || vf == '!' || vf == '{' || vf == '[' {
                return false;
            }
        }

        p = after_nl;
        let val, quoted, uok = unquote_simple(raw_val);
        if !uok { return false; }

        var matched = false;
        const for <N, A, U> in fields<T> {
            if !matched && key == N {
                matched = true;
                const if same<U, i64> || same<U, i32> || same<U, u64> || same<U, u32>
                      || same<U, f64> || same<U, f32> || same<U, bool> {
                    if !fast_decode_scalar(val, quoted, out.A) { return false; }
                } else {
                    var handled = false;
                    const for <C> in [8, 16, 24, 32, 48, 64, 128, 256] {
                        const if same<U, u8[..C]> {
                            if !fast_decode_scalar(val, quoted, out.A) { return false; }
                            handled = true;
                        }
                    }
                    if !handled {
                        return false;
                    }
                }
            }
        }
        // Unknown key with nested block children: skip indented lines
        if !matched && raw_val.len == 0 {
            while p < n {
                let ls = p;
                let le = yamltext::find_newline_simd(doc, p);
                var an = le;
                if an < n && doc[an] == '\r' { an += 1; }
                if an < n && doc[an] == '\n' { an += 1; }
                let s2 = yamltext::skip_spaces_simd(doc, ls);
                if s2 >= le || doc[s2] == '#' { p = an; continue; }
                if (s2 - ls) <= expected_indent { break; }
                p = an;
            }
        }
    }
    next_pos = p;
    return true;
}

// Parallel multi-document YAML unmarshaler (`par for` across SIMD-sharded `---` documents!).
// Fast-path decodes flat/nested block-mapping documents in parallel across all CPU cores;
// any document using complex YAML features (anchors, merges, block scalars, arrays) falls back
// transparently to the full YAML 1.2 streaming `Decoder`.
fn unmarshal_stream_par<T>(src: distinct const u8[:], out: T[>..]&) -> bool {
    out.clear();
    var starts: i64[>..] = [];
    var ends: i64[>..] = [];
    yamltext::find_doc_boundaries(src, starts, ends);
    let ndocs = starts.len;
    if ndocs == 0 { return true; }

    // Pre-size output array with default values so `par for` writes disjoint slots lock-free!
    for _ in ndocs {
        out.push(default_value<T>());
    }
    var ok_flags: u8[>..] = [];
    for _ in ndocs { ok_flags.push(0); }

    let starts_v: const i64[:] = starts;
    let ends_v: const i64[:] = ends;
    let out_mut: T[:] = out;
    let flags_mut: u8[:] = ok_flags;

    if ndocs >= 16 {
        par for i in 0..ndocs {
            var next_p: i64 = 0;
            let doc = src[starts_v[i]..ends_v[i]];
            if fast_decode_doc(doc, 0, 0, out_mut[i], next_p) {
                flags_mut[i] = 1;
            }
        }
    } else {
        for i in ndocs {
            var next_p: i64 = 0;
            let doc = src[starts_v[i]..ends_v[i]];
            if fast_decode_doc(doc, 0, 0, out_mut[i], next_p) {
                flags_mut[i] = 1;
            }
        }
    }

    // Fallback with full YAML 1.2 Decoder for any complex documents (anchors, merges, block scalars, etc.)
    let opts = Options { .. };
    var err = ok_error();
    for i in ndocs {
        if ok_flags[i] == 0 {
            out[i] = default_value<T>();
            if !unmarshal_with(src[starts[i]..ends[i]], out[i], opts, err) {
                return false;
            }
        }
    }
    return true;
}
