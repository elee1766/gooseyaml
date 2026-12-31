// Stateful SIMD-accelerated YAML 1.2 scanner (libyaml architecture) optimized for Goose's memory model:
// - Flat non-`root` `DecoderState` (single pointer arg in C; stack-resident fixed-cap stacks + 128-slot ring)
// - Zero heap allocations for normal documents (no escapes/block scalars/anchors)
// - One-shot block-mapping `key: ` fast-path emitting [BlockMapStart,] Key, Scalar, Value with zero queue shifts
// - 100% YAML 1.2 yaml-test-suite compliance (402/402)
namespace yamltext;

import std;
import .token;
import .simd_scan;
import .schema;

struct SimpleKey {
    offset:    u32  = 0,
    token_num: u32  = 0,
    line:      i32  = 1,
    col:       i32  = 1,
    possible:  bool = false,
    required:  bool = false,
}

enum PState {
    StreamStart,
    ImplicitDocStart,
    DocStart,
    DocContent,
    DocEnd,
    BlockNode,
    BlockNodeOrIndentlessSeq,
    FlowNode,
    BlockSeqFirstEntry,
    BlockSeqEntry,
    IndentlessSeqEntry,
    BlockMapFirstKey,
    BlockMapKey,
    BlockMapValue,
    FlowSeqFirstEntry,
    FlowSeqEntry,
    FlowSeqEntryMapKey,
    FlowSeqEntryMapValue,
    FlowSeqEntryMapEnd,
    FlowMapFirstKey,
    FlowMapKey,
    FlowMapValue,
    FlowMapEmptyValue,
    End,
}

struct AnchorDef {
    name_start: u32 = 0,
    name_len:   u32 = 0,
    ev_off:     u32 = 0,
    ev_len:     u32 = 0,
}

struct RecordSlot {
    anchor_idx: i32 = -1,
    depth:      i32 = 0,
}

struct ReplayFrame {
    cur: u32 = 0,
    end: u32 = 0,
}

struct TagHandle {
    h_start: u32 = 0,
    h_len:   u32 = 0,
    p_start: u32 = 0,
    p_len:   u32 = 0,
}

// Flat, stack-resident decoder state (NO `[>..]` growables -> passed as a single C pointer in 1 register!).
struct DecoderState {
    pos:                i64              = 0,
    line_start:         i64              = 0,
    line:               i32              = 1,
    flow_level:         i32              = 0,
    indent:             i32              = -1,
    block_ind_line:     i32              = 0,
    tab_after_ind_line: i32              = 0,
    tok_head:           i32              = 0,
    tok_len:            i32              = 0,
    tok_emitted:        u32              = 0,
    active_simple_keys: i32              = 0,
    flow_map_mask:      u64              = 0,
    stream_done:        bool             = false,
    allow_simple:       bool             = true,
    adjacent_value:     bool             = false,
    has_yaml_dir:       bool             = false,
    has_pending_dir:    bool             = false,
    in_doc:             bool             = false,
    state:              PState           = PState.StreamStart,
    has_peek:           bool             = false,
    resolve_aliases:    bool             = true,
    has_anchors:        bool             = false,
    peek_ev:            Event            = Event { .. },
    err:                SyntaxError      = SyntaxError { ok: true, .. },
    replay_budget:      i64              = 1000000,
    indents:            i32[..128]       = [],
    simple_keys:        SimpleKey[..64]  = [],
    states:             PState[..256]    = [],
    tag_handles:        TagHandle[..32]  = [],
    rec_stack:          RecordSlot[..32] = [],
    replay_stk:         ReplayFrame[..32]= [],
    tok_ring:           Token[128]       = [Token { .. }; 128],
}

// Root Decoder: only 4 fields (flat DecoderState + 3 lazy growables that remain empty on simple YAML).
root struct Decoder {
    s:             DecoderState   = DecoderState { .. },
    decoded:       u8[>..]        = [],
    anchors:       AnchorDef[>..] = [],
    anchor_events: Event[>..]     = [],
}

fn init_decoder(dec: Decoder&, src: const u8[:], resolve_aliases: bool = true) {
    dec.s.pos = 0;
    dec.s.line_start = 0;
    dec.s.line = 1;
    dec.s.flow_level = 0;
    dec.s.indent = -1;
    dec.s.block_ind_line = 0;
    dec.s.tab_after_ind_line = 0;
    dec.s.tok_head = 0;
    dec.s.tok_len = 0;
    dec.s.tok_emitted = 0;
    dec.s.active_simple_keys = 0;
    dec.s.flow_map_mask = 0;
    dec.s.stream_done = false;
    dec.s.allow_simple = true;
    dec.s.adjacent_value = false;
    dec.s.has_yaml_dir = false;
    dec.s.has_pending_dir = false;
    dec.s.in_doc = false;
    dec.s.state = PState.StreamStart;
    dec.s.has_peek = false;
    dec.s.resolve_aliases = resolve_aliases;
    dec.s.has_anchors = false;
    dec.s.err = syntax_ok();
    dec.s.replay_budget = 1000000;
    dec.s.indents.clear();
    dec.s.simple_keys.clear();
    dec.s.states.clear();
    dec.s.tag_handles.clear();
    dec.s.rec_stack.clear();
    dec.s.replay_stk.clear();
    dec.decoded.clear();
    dec.anchors.clear();
    dec.anchor_events.clear();
    // Skip UTF-8 BOM if present
    if src.len >= 3 && src[0] == 0xEF && src[1] == 0xBB && src[2] == 0xBF {
        dec.s.pos = 3;
        dec.s.line_start = 3;
    }
    dec.s.simple_keys.push(SimpleKey { .. });
}

inline fn sc_col0(s: const DecoderState&) -> i32 {
    return (s.pos - s.line_start) as! i32;
}

inline fn sc_mark(s: const DecoderState&) -> Mark {
    return Mark { offset: s.pos, line: s.line, col: sc_col0(s) + 1 };
}

fn sc_fail(s: DecoderState&, msg: const u8[:]) -> bool {
    if s.err.ok {
        s.err = syntax_err(msg, sc_mark(s));
    }
    return false;
}

fn sc_fail_off(src: const u8[:], s: DecoderState&, msg: const u8[:], offset: u32) -> bool {
    if s.err.ok {
        s.err = syntax_err(msg, mark_at(src, offset));
    }
    return false;
}

inline fn is_blank(c: u8) -> bool {
    return c == ' ' || c == '\t';
}

inline fn is_break(c: u8) -> bool {
    return c == '\n' || c == '\r';
}

inline fn is_blankz(src: const u8[:], p: i64) -> bool {
    if p >= src.len { return true; }
    let c = src[p];
    return c == ' ' || c == '\t' || c == '\n' || c == '\r';
}

inline fn is_flow_indicator(c: u8) -> bool {
    return c == ',' || c == '[' || c == ']' || c == '{' || c == '}';
}

inline fn is_anchor_char(c: u8) -> bool {
    return c > 32 && !is_flow_indicator(c);
}

inline fn is_tag_char(c: u8) -> bool {
    return c > 32 && !is_flow_indicator(c);
}

// Consume one line break (\r\n, \r, or \n).
inline fn sc_consume_break(src: const u8[:], s: DecoderState&) -> bool {
    if s.pos >= src.len { return false; }
    let c = src[s.pos];
    if c == '\n' {
        s.pos += 1;
        s.line += 1;
        s.line_start = s.pos;
        return true;
    }
    if c == '\r' {
        s.pos += 1;
        if s.pos < src.len && src[s.pos] == '\n' { s.pos += 1; }
        s.line += 1;
        s.line_start = s.pos;
        return true;
    }
    return false;
}

// Push token onto circular 128-slot ring buffer.
inline fn sc_push_token(s: DecoderState&, tok: Token) -> bool {
    if s.tok_len >= 128 {
        return sc_fail(s, "token lookahead queue overflow");
    }
    let idx = (s.tok_head + s.tok_len) & 127;
    s.tok_ring[idx] = tok;
    s.tok_len += 1;
    return true;
}

// Insert token into ring buffer at relative offset `rel` (0..s.tok_len).
fn sc_insert_token(s: DecoderState&, rel: i32, tok: Token) -> bool {
    if s.tok_len >= 128 {
        return sc_fail(s, "token lookahead queue overflow");
    }
    var i = s.tok_len;
    while i > rel {
        s.tok_ring[(s.tok_head + i) & 127] = s.tok_ring[(s.tok_head + i - 1) & 127];
        i -= 1;
    }
    s.tok_ring[(s.tok_head + rel) & 127] = tok;
    s.tok_len += 1;
    return true;
}

// Remove stale simple key candidates (YAML 1.2: block & flow-seq implicit keys cannot span lines or > 1024 bytes).
fn sc_stale_simple_keys(src: const u8[:], s: DecoderState&) -> bool {
    if s.active_simple_keys == 0 { return true; }
    for i in s.simple_keys.len {
        let sk = s.simple_keys[i];
        if !sk.possible { continue; }
        let allow_multiline = i > 0 && i <= 64 && ((s.flow_map_mask >> ((i - 1) as! u64)) & 1) != 0;
        let stale_line = !allow_multiline && sk.line < s.line;
        if stale_line || (s.pos - sk.offset) > 1024 {
            if sk.required {
                return sc_fail_off(src, s, "could not find expected ':' for simple key", sk.offset);
            }
            s.simple_keys[i].possible = false;
            s.active_simple_keys -= 1;
        }
    }
    return true;
}

fn sc_remove_simple_key(src: const u8[:], s: DecoderState&) -> bool {
    if s.active_simple_keys == 0 { return true; }
    let top = s.simple_keys.len - 1;
    let sk = s.simple_keys[top];
    if sk.possible {
        if sk.required {
            return sc_fail_off(src, s, "could not find expected ':'", sk.offset);
        }
        s.simple_keys[top].possible = false;
        s.active_simple_keys -= 1;
    }
    return true;
}

fn sc_save_simple_key(src: const u8[:], s: DecoderState&) -> bool {
    let col0 = sc_col0(s);
    let required = s.flow_level == 0 && col0 == s.indent;
    if s.allow_simple {
        if !sc_remove_simple_key(src, s) { return false; }
        let tok_num = s.tok_emitted + (s.tok_len as! u32);
        let top = s.simple_keys.len - 1;
        s.simple_keys[top] = SimpleKey {
            offset:    s.pos as! u32,
            token_num: tok_num,
            line:      s.line,
            col:       col0 + 1,
            possible:  true,
            required:  required,
        };
        s.active_simple_keys += 1;
    }
    return true;
}

inline fn sc_unroll_indent(s: DecoderState&, col0: i32) -> bool {
    if s.flow_level != 0 { return true; }
    while s.indent > col0 {
        if !sc_push_token(s, Token { kind: TokKind.BlockEnd, offset: s.pos as! u32, .. }) { return false; }
        s.indent = s.indents[s.indents.len - 1];
        s.indents.pop();
    }
    return true;
}

fn sc_roll_indent(s: DecoderState&, col0: i32, tok_num: i64, kind: TokKind, off: u32) -> bool {
    if s.flow_level != 0 { return true; }
    if s.indent < col0 {
        if s.indents.len >= 128 {
            return sc_fail(s, "maximum YAML nesting depth exceeded");
        }
        s.indents.push(s.indent);
        s.indent = col0;
        let tok = Token { kind: kind, offset: off, .. };
        if tok_num < 0 {
            return sc_push_token(s, tok);
        }
        let rel = ((tok_num as! u32) - s.tok_emitted) as! i32;
        return sc_insert_token(s, rel, tok);
    }
    return true;
}

// Skip whitespace, line breaks, and `#` comments until the next significant byte.
fn sc_scan_to_next_token(src: const u8[:], s: DecoderState&) -> bool {
    let n = src.len;
    var at_line_start = s.pos == s.line_start;
    while s.pos < n {
        let next_p = skip_spaces_simd(src, s.pos);
        s.pos = next_p;
        if s.pos >= n { break; }
        let c = src[s.pos];
        if c == '\n' {
            s.pos += 1;
            s.line += 1;
            s.line_start = s.pos;
            at_line_start = true;
            if s.flow_level == 0 { s.allow_simple = true; }
            continue;
        }
        if c == '\r' {
            s.pos += 1;
            if s.pos < n && src[s.pos] == '\n' { s.pos += 1; }
            s.line += 1;
            s.line_start = s.pos;
            at_line_start = true;
            if s.flow_level == 0 { s.allow_simple = true; }
            continue;
        }
        if c == '\t' {
            if s.flow_level == 0 && s.block_ind_line == s.line {
                s.tab_after_ind_line = s.line;
            }
            let col0 = sc_col0(s);
            let flow_tab_ok = s.flow_level > 0 && (!at_line_start || s.indent < 0 || col0 > s.indent);
            let block_tab_ok = s.flow_level == 0 && (!s.allow_simple || col0 > s.indent);
            if flow_tab_ok || block_tab_ok {
                s.pos += 1;
                continue;
            }
            var look = s.pos;
            while look < n && (src[look] == ' ' || src[look] == '\t') { look += 1; }
            if look >= n || is_break(src[look]) || src[look] == '#'
                || (s.indent < 0 && (src[look] == '[' || src[look] == '{')) {
                s.pos += 1;
                continue;
            }
            return sc_fail(s, "tab character cannot be used for indentation");
        }
        if c == '#' {
            let sep_before = s.pos == 0 || s.pos == s.line_start
                || is_blank(src[s.pos - 1]) || is_break(src[s.pos - 1]);
            if !sep_before {
                return sc_fail(s, "comment '#' must be preceded by whitespace");
            }
            s.pos = find_newline_simd(src, s.pos);
            if sc_consume_break(src, s) {
                at_line_start = true;
                if s.flow_level == 0 { s.allow_simple = true; }
                continue;
            }
            break;
        }
        break;
    }
    return true;
}

inline fn is_doc_marker(src: const u8[:], p: i64, ch: u8) -> bool {
    if p + 3 > src.len { return false; }
    if src[p] != ch || src[p + 1] != ch || src[p + 2] != ch { return false; }
    return is_blankz(src, p + 3);
}

// Scan `%YAML ...` or `%TAG ...` directive line with YAML 1.2 validation and tag handle registration.
fn sc_scan_directive(src: const u8[:], s: DecoderState&) -> bool {
    if s.in_doc {
        return sc_fail(s, "directive is not allowed mid-document without '...'");
    }
    if !sc_unroll_indent(s, -1) { return false; }
    if !sc_remove_simple_key(src, s) { return false; }
    s.allow_simple = false;
    let off = s.pos as! u32;
    let nl = find_newline_simd(src, s.pos);
    let line = src[s.pos..nl];
    let line_off = s.pos;

    var i: i64 = 1;
    let ns = i;
    while i < line.len && !is_blank(line[i]) { i += 1; }
    let name = line[ns..i];
    if name.len == 0 { return sc_fail_off(src, s, "empty directive name", off); }

    if name == "YAML" {
        if s.has_yaml_dir { return sc_fail_off(src, s, "duplicate %YAML directive", off); }
        s.has_yaml_dir = true;
        if i >= line.len || !is_blank(line[i]) { return sc_fail_off(src, s, "expected whitespace after %YAML", off); }
        while i < line.len && is_blank(line[i]) { i += 1; }
        let vs = i;
        while i < line.len && !is_blank(line[i]) { i += 1; }
        let ver = line[vs..i];
        var dot_idx: i64 = -1;
        for k in ver.len {
            if ver[k] == '.' {
                if dot_idx >= 0 { return sc_fail_off(src, s, "invalid %YAML version", off); }
                dot_idx = k;
            } else if ver[k] < '0' || ver[k] > '9' {
                return sc_fail_off(src, s, "invalid character in %YAML version", off);
            }
        }
        if dot_idx <= 0 || dot_idx + 1 >= ver.len { return sc_fail_off(src, s, "invalid %YAML version", off); }
        while i < line.len && is_blank(line[i]) { i += 1; }
        if i < line.len && line[i] != '#' {
            return sc_fail_off(src, s, "unexpected trailing content on %YAML directive", off);
        }
    } else if name == "TAG" {
        if i >= line.len || !is_blank(line[i]) { return sc_fail_off(src, s, "expected whitespace after %TAG", off); }
        while i < line.len && is_blank(line[i]) { i += 1; }
        let hs = i;
        while i < line.len && !is_blank(line[i]) { i += 1; }
        let hlen = i - hs;
        if hlen == 0 || line[hs] != '!' { return sc_fail_off(src, s, "invalid %TAG handle", off); }
        if hlen > 1 && line[hs + hlen - 1] != '!' { return sc_fail_off(src, s, "invalid %TAG handle", off); }
        if i >= line.len || !is_blank(line[i]) { return sc_fail_off(src, s, "expected whitespace after %TAG handle", off); }
        while i < line.len && is_blank(line[i]) { i += 1; }
        let ps = i;
        while i < line.len && !is_blank(line[i]) { i += 1; }
        let plen = i - ps;
        if plen == 0 { return sc_fail_off(src, s, "missing %TAG prefix", off); }
        while i < line.len && is_blank(line[i]) { i += 1; }
        if i < line.len && line[i] != '#' {
            return sc_fail_off(src, s, "unexpected trailing content on %TAG directive", off);
        }
        if s.tag_handles.len >= 32 {
            return sc_fail_off(src, s, "too many %TAG directives", off);
        }
        s.tag_handles.push(TagHandle {
            h_start: (line_off + hs) as! u32,
            h_len:   hlen as! u32,
            p_start: (line_off + ps) as! u32,
            p_len:   plen as! u32,
        });
    }

    s.has_pending_dir = true;
    s.pos = nl;
    let _ = sc_consume_break(src, s);
    s.allow_simple = true;
    return true;
}

// Scan `&anchor` or `*alias`.
fn sc_scan_anchor(src: const u8[:], s: DecoderState&, is_alias: bool) -> bool {
    if !sc_save_simple_key(src, s) { return false; }
    s.allow_simple = is_alias;
    s.has_anchors = true;
    let off = s.pos as! u32;
    s.pos += 1; // skip '&' or '*'
    let start = s.pos;
    while s.pos < src.len && is_anchor_char(src[s.pos]) {
        s.pos += 1;
    }
    if s.pos == start {
        return sc_fail_off(src, s, "expected non-empty anchor/alias name", off);
    }
    return sc_push_token(s, Token {
        kind:       if is_alias { TokKind.Alias } else { TokKind.Anchor },
        in_decoded: false,
        start:      start as! u32,
        len:        (s.pos - start) as! u32,
        offset:     off,
        ..
    });
}

fn append_tag_suffix_uri(out: u8[>..]&, s: const u8[:]) -> bool {
    var i: i64 = 0;
    while i < s.len {
        if s[i] == '%' {
            let cp, ok = parse_hex_n(s, i + 1, 2);
            if !ok { return false; }
            out.push(cp as! u8);
            i += 3;
        } else {
            out.push(s[i]);
            i += 1;
        }
    }
    return true;
}

// Scan `!tag`, `!!str`, `!<verbatim>`, or `!`, expanding `%TAG` handles.
fn sc_scan_tag(src: const u8[:], s: DecoderState&, decoded: u8[>..]&) -> bool {
    if !sc_save_simple_key(src, s) { return false; }
    s.allow_simple = false;
    let off = s.pos as! u32;
    let start = s.pos;
    s.pos += 1; // skip '!'
    if s.pos < src.len && src[s.pos] == '<' {
        s.pos += 1;
        let vs = s.pos;
        while s.pos < src.len && src[s.pos] != '>' && !is_break(src[s.pos]) && !is_blank(src[s.pos]) {
            s.pos += 1;
        }
        if s.pos >= src.len || src[s.pos] != '>' || s.pos == vs {
            return sc_fail_off(src, s, "invalid verbatim tag", off);
        }
        let vlen = s.pos - vs;
        s.pos += 1; // skip '>'
        return sc_push_token(s, Token {
            kind:       TokKind.Tag,
            in_decoded: false,
            start:      vs as! u32,
            len:        vlen as! u32,
            offset:     off,
            ..
        });
    }

    while s.pos < src.len && is_tag_char(src[s.pos]) {
        s.pos += 1;
    }
    if s.pos < src.len && (src[s.pos] == '{' || src[s.pos] == '[' || src[s.pos] == '}' || src[s.pos] == ']') {
        if s.flow_level == 0 {
            return sc_fail_off(src, s, "invalid character in tag", off);
        }
    }

    let raw_tag = src[start..s.pos];
    if raw_tag.len == 1 {
        return sc_push_token(s, Token { kind: TokKind.Tag, start: start as! u32, len: 1, offset: off, .. });
    }
    var handle_end: i64 = 1;
    for k in 1..raw_tag.len {
        if raw_tag[k] == '!' {
            handle_end = k + 1;
            break;
        }
    }
    let handle = raw_tag[..handle_end];
    let suffix = raw_tag[handle_end..];

    var hi = (s.tag_handles.len as! i32) - 1;
    while hi >= 0 {
        let th = s.tag_handles[hi];
        if src[th.h_start..th.h_start + th.h_len] == handle {
            let out_s = decoded.len;
            decoded.append(src[th.p_start..th.p_start + th.p_len]);
            if !append_tag_suffix_uri(decoded, suffix) {
                return sc_fail_off(src, s, "invalid percent-escape in tag", off);
            }
            return sc_push_token(s, Token {
                kind:       TokKind.Tag,
                in_decoded: true,
                start:      out_s as! u32,
                len:        (decoded.len - out_s) as! u32,
                offset:     off,
                ..
            });
        }
        hi -= 1;
    }

    if handle.len > 2 {
        return sc_fail_off(src, s, "undefined tag handle", off);
    }

    var has_pct = false;
    for b in suffix { if b == '%' { has_pct = true; break; } }
    if has_pct {
        let out_s = decoded.len;
        decoded.append(handle);
        if !append_tag_suffix_uri(decoded, suffix) {
            return sc_fail_off(src, s, "invalid percent-escape in tag", off);
        }
        return sc_push_token(s, Token {
            kind:       TokKind.Tag,
            in_decoded: true,
            start:      out_s as! u32,
            len:        (decoded.len - out_s) as! u32,
            offset:     off,
            ..
        });
    }

    return sc_push_token(s, Token {
        kind:       TokKind.Tag,
        in_decoded: false,
        start:      start as! u32,
        len:        (s.pos - start) as! u32,
        offset:     off,
        ..
    });
}

// Scan block scalar (`|` literal or `>` folded) with optional chomping (`-`/`+`) and indent (`1`..`9`).
fn sc_scan_block_scalar(src: const u8[:], s: DecoderState&, decoded: u8[>..]&, folded: bool) -> bool {
    if !sc_remove_simple_key(src, s) { return false; }
    s.allow_simple = true;
    let off = s.pos as! u32;
    s.pos += 1; // skip '|' or '>'

    var chomp: i32 = 0; // 0=clip, -1=strip, 1=keep
    var explicit_indent: i32 = 0;

    for _ in 2 {
        if s.pos >= src.len { break; }
        let c = src[s.pos];
        if (c == '+' || c == '-') && chomp == 0 {
            chomp = if c == '+' { 1 } else { -1 };
            s.pos += 1;
        } else if c >= '1' && c <= '9' && explicit_indent == 0 {
            explicit_indent = c - '0';
            s.pos += 1;
        }
    }

    var had_space = false;
    while s.pos < src.len && is_blank(src[s.pos]) {
        s.pos += 1;
        had_space = true;
    }
    if s.pos < src.len && src[s.pos] == '#' {
        if !had_space {
            return sc_fail(s, "comment '#' in block scalar header must be preceded by whitespace");
        }
        s.pos = find_newline_simd(src, s.pos);
    }
    if s.pos < src.len && !is_break(src[s.pos]) {
        return sc_fail(s, "unexpected character in block scalar header");
    }
    let _ = sc_consume_break(src, s);

    let min_indent = if s.indent >= 0 { s.indent + 1 } else { 0 };
    var content_indent: i32 = if explicit_indent > 0 {
        (if s.indent >= 0 { s.indent } else { 0 }) + explicit_indent
    } else {
        -1
    };

    let out_start = decoded.len;
    var trailing_breaks: i32 = 0;
    var max_blank_indent: i32 = 0;
    var prev_more_indented = false;
    var have_content = false;

    while s.pos < src.len {
        if is_doc_marker(src, s.pos, '-') || is_doc_marker(src, s.pos, '.') {
            break;
        }
        let sp_end = skip_spaces_simd(src, s.pos);
        let sp_cnt = (sp_end - s.pos) as! i32;
        if sp_end >= src.len || is_break(src[sp_end]) {
            if content_indent < 0 {
                if sp_cnt > max_blank_indent { max_blank_indent = sp_cnt; }
            }
            if content_indent >= 0 && sp_cnt > content_indent {
                if have_content {
                    for _ in trailing_breaks + 1 { decoded.push('\n'); }
                } else {
                    for _ in trailing_breaks { decoded.push('\n'); }
                }
                trailing_breaks = 0;
                for _ in (sp_cnt - content_indent) { decoded.push(' '); }
                have_content = true;
                prev_more_indented = true;
            } else {
                trailing_breaks += 1;
            }
            s.pos = sp_end;
            if !sc_consume_break(src, s) { break; }
            continue;
        }

        if content_indent < 0 {
            if sp_cnt < min_indent {
                if !have_content && src[sp_end] == '\t' {
                    return sc_fail(s, "tab character cannot be used for block scalar indentation");
                }
                break;
            }
            if sp_cnt < max_blank_indent {
                return sc_fail(s, "leading all-spaces line in block scalar exceeds content indentation");
            }
            content_indent = sp_cnt;
        } else {
            if sp_cnt < content_indent {
                if !have_content && src[sp_end] == '\t' {
                    return sc_fail(s, "tab character cannot be used for block scalar indentation");
                }
                break;
            }
        }

        let extra_spaces = sp_cnt - content_indent;
        let more_indented = extra_spaces > 0 || src[sp_end] == '\t';

        if have_content {
            if !folded || prev_more_indented || more_indented {
                for _ in trailing_breaks + 1 { decoded.push('\n'); }
            } else {
                if trailing_breaks == 0 {
                    decoded.push(' ');
                } else {
                    for _ in trailing_breaks { decoded.push('\n'); }
                }
            }
        } else {
            for _ in trailing_breaks { decoded.push('\n'); }
        }
        trailing_breaks = 0;

        let line_content_start = s.pos + content_indent;
        let line_end = find_newline_simd(src, line_content_start);
        decoded.append(src[line_content_start..line_end]);
        have_content = true;
        prev_more_indented = more_indented;

        s.pos = line_end;
        if !sc_consume_break(src, s) { break; }
    }

    if chomp == 1 {
        if have_content { decoded.push('\n'); }
        for _ in trailing_breaks { decoded.push('\n'); }
    } else if chomp == 0 {
        if have_content { decoded.push('\n'); }
    }

    return sc_push_token(s, Token {
        kind:       TokKind.Scalar,
        style:      if folded { ScalarStyle.Folded } else { ScalarStyle.Literal },
        in_decoded: true,
        start:      out_start as! u32,
        len:        (decoded.len - out_start) as! u32,
        offset:     off,
    });
}

// Scan single-quoted scalar ('...'), using SIMD fast-path for zero-copy single-line strings.
fn sc_scan_single_quoted(src: const u8[:], s: DecoderState&, decoded: u8[>..]&) -> bool {
    if !sc_save_simple_key(src, s) { return false; }
    s.allow_simple = false;
    let off = s.pos as! u32;
    s.pos += 1; // skip opening '\''

    let fast_start = s.pos;
    let stop = scan_squote_fast(src, s.pos);
    if stop < src.len && src[stop] == '\'' && !(stop + 1 < src.len && src[stop + 1] == '\'') {
        s.pos = stop + 1;
        s.adjacent_value = true;
        return sc_push_token(s, Token {
            kind:       TokKind.Scalar,
            style:      ScalarStyle.SingleQuoted,
            in_decoded: false,
            start:      fast_start as! u32,
            len:        (stop - fast_start) as! u32,
            offset:     off,
        });
    }

    let out_start = decoded.len;
    while s.pos < src.len {
        let next = scan_squote_fast(src, s.pos);
        if next > s.pos {
            decoded.append(src[s.pos..next]);
            s.pos = next;
        }
        if s.pos >= src.len { break; }
        let c = src[s.pos];
        if c == '\'' {
            if s.pos + 1 < src.len && src[s.pos + 1] == '\'' {
                decoded.push('\'');
                s.pos += 2;
                continue;
            }
            s.pos += 1;
            s.adjacent_value = true;
            return sc_push_token(s, Token {
                kind:       TokKind.Scalar,
                style:      ScalarStyle.SingleQuoted,
                in_decoded: true,
                start:      out_start as! u32,
                len:        (decoded.len - out_start) as! u32,
                offset:     off,
            });
        }
        if is_break(c) {
            while decoded.len > out_start && is_blank(decoded[decoded.len - 1]) {
                decoded.pop();
            }
            var breaks: i32 = 0;
            var lead_spaces: i32 = 0;
            var saw_tab = false;
            while s.pos < src.len {
                if sc_consume_break(src, s) {
                    breaks += 1;
                    lead_spaces = 0;
                    saw_tab = false;
                    if is_doc_marker(src, s.pos, '-') || is_doc_marker(src, s.pos, '.') {
                        return sc_fail(s, "document marker inside single-quoted scalar");
                    }
                } else if src[s.pos] == ' ' {
                    if !saw_tab { lead_spaces += 1; }
                    s.pos += 1;
                } else if src[s.pos] == '\t' {
                    saw_tab = true;
                    s.pos += 1;
                } else {
                    break;
                }
            }
            if s.indent >= 0 && lead_spaces <= s.indent {
                return sc_fail(s, "wrongly indented multiline single-quoted scalar");
            }
            if breaks == 1 { decoded.push(' '); }
            else { for _ in breaks - 1 { decoded.push('\n'); } }
            continue;
        }
    }
    return sc_fail_off(src, s, "unterminated single-quoted scalar", off);
}

// Scan double-quoted scalar ("..."), using SIMD fast-path for zero-copy strings without escapes.
fn sc_scan_double_quoted(src: const u8[:], s: DecoderState&, decoded: u8[>..]&) -> bool {
    if !sc_save_simple_key(src, s) { return false; }
    s.allow_simple = false;
    let off = s.pos as! u32;
    s.pos += 1; // skip opening '"'

    let fast_start = s.pos;
    let stop = scan_dquote_fast(src, s.pos);
    if stop < src.len && src[stop] == '"' {
        s.pos = stop + 1;
        s.adjacent_value = true;
        return sc_push_token(s, Token {
            kind:       TokKind.Scalar,
            style:      ScalarStyle.DoubleQuoted,
            in_decoded: false,
            start:      fast_start as! u32,
            len:        (stop - fast_start) as! u32,
            offset:     off,
        });
    }

    let out_start = decoded.len;
    var protected_len = out_start;
    while s.pos < src.len {
        let next = scan_dquote_fast(src, s.pos);
        if next > s.pos {
            decoded.append(src[s.pos..next]);
            s.pos = next;
        }
        if s.pos >= src.len { break; }
        let c = src[s.pos];
        if c == '"' {
            s.pos += 1;
            s.adjacent_value = true;
            return sc_push_token(s, Token {
                kind:       TokKind.Scalar,
                style:      ScalarStyle.DoubleQuoted,
                in_decoded: true,
                start:      out_start as! u32,
                len:        (decoded.len - out_start) as! u32,
                offset:     off,
            });
        }
        if c == '\\' {
            s.pos += 1;
            if s.pos >= src.len { return sc_fail_off(src, s, "unterminated escape in double-quoted scalar", off); }
            let ec = src[s.pos];
            if is_break(ec) {
                let _ = sc_consume_break(src, s);
                if is_doc_marker(src, s.pos, '-') || is_doc_marker(src, s.pos, '.') {
                    return sc_fail(s, "document marker inside double-quoted scalar");
                }
                while s.pos < src.len && is_blank(src[s.pos]) { s.pos += 1; }
                protected_len = decoded.len;
                continue;
            }
            s.pos += 1;
            if ec == '0' { decoded.push(0); }
            else if ec == 'a' { decoded.push(0x07); }
            else if ec == 'b' { decoded.push(0x08); }
            else if ec == 't' || ec == '\t' { decoded.push('\t'); }
            else if ec == 'n' { decoded.push('\n'); }
            else if ec == 'v' { decoded.push(0x0B); }
            else if ec == 'f' { decoded.push(0x0C); }
            else if ec == 'r' { decoded.push('\r'); }
            else if ec == 'e' { decoded.push(0x1B); }
            else if ec == ' ' { decoded.push(' '); }
            else if ec == '"' { decoded.push('"'); }
            else if ec == '/' { decoded.push('/'); }
            else if ec == '\\' { decoded.push('\\'); }
            else if ec == 'N' { push_utf8(decoded, 0x85); }
            else if ec == '_' { push_utf8(decoded, 0xA0); }
            else if ec == 'L' { push_utf8(decoded, 0x2028); }
            else if ec == 'P' { push_utf8(decoded, 0x2029); }
            else if ec == 'x' {
                let cp, ok = parse_hex_n(src, s.pos, 2);
                if !ok { return sc_fail(s, "invalid \\x escape"); }
                s.pos += 2;
                push_utf8(decoded, cp);
            } else if ec == 'u' {
                let cp, ok = parse_hex_n(src, s.pos, 4);
                if !ok { return sc_fail(s, "invalid \\u escape"); }
                s.pos += 4;
                if cp >= 0xD800 && cp <= 0xDBFF && s.pos + 6 <= src.len && src[s.pos] == '\\' && src[s.pos + 1] == 'u' {
                    let lo, lok = parse_hex_n(src, s.pos + 2, 4);
                    if lok && lo >= 0xDC00 && lo <= 0xDFFF {
                        s.pos += 6;
                        let full = 0x10000 + (((cp - 0xD800) << 10) | (lo - 0xDC00));
                        push_utf8(decoded, full);
                        protected_len = decoded.len;
                        continue;
                    }
                }
                push_utf8(decoded, cp);
            } else if ec == 'U' {
                let cp, ok = parse_hex_n(src, s.pos, 8);
                if !ok || cp > 0x10FFFF { return sc_fail(s, "invalid \\U escape"); }
                s.pos += 8;
                push_utf8(decoded, cp);
            } else {
                return sc_fail(s, "unknown escape sequence in double-quoted scalar");
            }
            protected_len = decoded.len;
            continue;
        }
        if is_break(c) {
            while decoded.len > protected_len && is_blank(decoded[decoded.len - 1]) {
                decoded.pop();
            }
            var breaks: i32 = 0;
            var lead_spaces: i32 = 0;
            var saw_tab = false;
            while s.pos < src.len {
                if sc_consume_break(src, s) {
                    breaks += 1;
                    lead_spaces = 0;
                    saw_tab = false;
                    if is_doc_marker(src, s.pos, '-') || is_doc_marker(src, s.pos, '.') {
                        return sc_fail(s, "document marker inside double-quoted scalar");
                    }
                } else if src[s.pos] == ' ' {
                    if !saw_tab { lead_spaces += 1; }
                    s.pos += 1;
                } else if src[s.pos] == '\t' {
                    saw_tab = true;
                    s.pos += 1;
                } else {
                    break;
                }
            }
            if s.indent >= 0 && lead_spaces <= s.indent {
                return sc_fail(s, "wrongly indented multiline double-quoted scalar");
            }
            if breaks == 1 { decoded.push(' '); }
            else { for _ in breaks - 1 { decoded.push('\n'); } }
            continue;
        }
    }
    return sc_fail_off(src, s, "unterminated double-quoted scalar", off);
}

// Scan a plain (unquoted) scalar with SIMD fast-path + one-shot block `key: ` emission!
fn sc_scan_plain_scalar(src: const u8[:], s: DecoderState&, decoded: u8[>..]&) -> bool {
    let off = s.pos as! u32;
    let col0 = sc_col0(s);
    let min_indent = s.indent + 1;
    let in_flow = s.flow_level > 0;
    let n = src.len;

    // Fast path for single-line block plain scalar (98%+ of YAML keys and values, ZERO copies!)
    let fast_start = s.pos;
    if !in_flow {
        var p = s.pos;
        var last_non_blank = p;
        while p < n {
            let stop = scan_plain_block_fast(src, p);
            if stop > p {
                var k = stop;
                while k > p && is_blank(src[k - 1]) { k -= 1; }
                if k > p { last_non_blank = k; }
                p = stop;
            }
            if p >= n { break; }
            let c = src[p];
            if c == '\n' || c == '\r' { break; }
            if c == ':' && is_blankz(src, p + 1) { break; }
            if c == '#' && p > fast_start && is_blank(src[p - 1]) { break; }
            p += 1;
            last_non_blank = p;
        }

        // ONE-SHOT BLOCK MAPPING KEY FAST PATH (`key: `):
        // Emits [BlockMapStart,] Key, Scalar, Value directly with ZERO simple-key bookkeeping & ZERO queue shifts!
        if s.allow_simple && p < n && src[p] == ':' && is_blankz(src, p + 1)
            && (p - fast_start) <= 1024 && s.tab_after_ind_line != s.line {
            if !sc_remove_simple_key(src, s) { return false; }
            if s.indent < col0 {
                if s.indents.len >= 128 {
                    return sc_fail(s, "maximum YAML nesting depth exceeded");
                }
                s.indents.push(s.indent);
                s.indent = col0;
                if !sc_push_token(s, Token { kind: TokKind.BlockMapStart, offset: off, .. }) { return false; }
            }
            if !sc_push_token(s, Token { kind: TokKind.Key, offset: off, .. }) { return false; }
            if !sc_push_token(s, Token {
                kind:       TokKind.Scalar,
                style:      ScalarStyle.Plain,
                in_decoded: false,
                start:      fast_start as! u32,
                len:        (last_non_blank - fast_start) as! u32,
                offset:     off,
            }) { return false; }
            if !sc_push_token(s, Token { kind: TokKind.Value, offset: p as! u32, .. }) { return false; }
            s.allow_simple = false;
            s.block_ind_line = s.line;
            s.pos = p + 1;
            return true;
        }

        // Check if this plain scalar ends on the current line (no indented continuation line follows)
        var multiline = false;
        if p < n && is_break(src[p]) {
            var look = p;
            if src[look] == '\r' { look += 1; }
            if look < n && src[look] == '\n' { look += 1; }
            while look < n {
                let sp = skip_spaces_simd(src, look);
                if sp < n && is_break(src[sp]) {
                    look = sp + 1;
                    if src[sp] == '\r' && look < n && src[look] == '\n' { look += 1; }
                    continue;
                }
                let ind = (sp - look) as! i32;
                if sp < n && src[sp] != '#' && ind >= min_indent
                    && !(ind == 0 && (is_doc_marker(src, sp, '-') || is_doc_marker(src, sp, '.'))) {
                    multiline = true;
                }
                break;
            }
        }
        if !multiline {
            if !sc_save_simple_key(src, s) { return false; }
            s.allow_simple = false;
            s.pos = last_non_blank;
            return sc_push_token(s, Token {
                kind:       TokKind.Scalar,
                style:      ScalarStyle.Plain,
                in_decoded: false,
                start:      fast_start as! u32,
                len:        (last_non_blank - fast_start) as! u32,
                offset:     off,
            });
        }
    }

    if !sc_save_simple_key(src, s) { return false; }
    s.allow_simple = false;

    // General path (flow mode or multiline plain scalar folding into `decoded`)
    let out_start = decoded.len;
    var spaces_start = s.pos;
    var has_spaces = false;
    var line_breaks: i32 = 0;

    while s.pos < n {
        if s.pos == s.line_start && (is_doc_marker(src, s.pos, '-') || is_doc_marker(src, s.pos, '.')) {
            break;
        }
        if src[s.pos] == '#' { break; }

        let seg_start = s.pos;
        while s.pos < n {
            let c = src[s.pos];
            if is_blank(c) || is_break(c) { break; }
            if c == ':' && (is_blankz(src, s.pos + 1) || (in_flow && s.pos + 1 < n && is_flow_indicator(src[s.pos + 1]))) {
                break;
            }
            if in_flow && is_flow_indicator(c) { break; }
            s.pos += 1;
        }
        if s.pos == seg_start { break; }

        if decoded.len > out_start {
            if line_breaks == 1 {
                decoded.push(' ');
            } else if line_breaks > 1 {
                for _ in line_breaks - 1 { decoded.push('\n'); }
            } else if has_spaces {
                decoded.append(src[spaces_start..seg_start]);
            }
        }
        decoded.append(src[seg_start..s.pos]);
        has_spaces = false;
        line_breaks = 0;

        spaces_start = s.pos;
        let saved_pos = s.pos;
        let saved_line = s.line;
        let saved_ls = s.line_start;
        while s.pos < n && (is_blank(src[s.pos]) || is_break(src[s.pos])) {
            if is_blank(src[s.pos]) {
                s.pos += 1;
                has_spaces = true;
            } else {
                let _ = sc_consume_break(src, s);
                line_breaks += 1;
                has_spaces = false;
                if s.pos == s.line_start && (is_doc_marker(src, s.pos, '-') || is_doc_marker(src, s.pos, '.')) {
                    s.pos = saved_pos; s.line = saved_line; s.line_start = saved_ls;
                    break;
                }
            }
        }
        if line_breaks > 0 {
            if !in_flow && sc_col0(s) < min_indent {
                s.pos = saved_pos; s.line = saved_line; s.line_start = saved_ls;
                break;
            }
            if s.pos >= n || src[s.pos] == '#' {
                s.pos = saved_pos; s.line = saved_line; s.line_start = saved_ls;
                break;
            }
        }
    }

    return sc_push_token(s, Token {
        kind:       TokKind.Scalar,
        style:      ScalarStyle.Plain,
        in_decoded: true,
        start:      out_start as! u32,
        len:        (decoded.len - out_start) as! u32,
        offset:     off,
    });
}

// Fetch the next structural or scalar token into `s.tok_ring`.
fn sc_fetch_next_token(src: const u8[:], s: DecoderState&, decoded: u8[>..]&) -> bool {
    let start_line = s.line;
    if !sc_scan_to_next_token(src, s) { return false; }
    if !sc_stale_simple_keys(src, s) { return false; }
    let col0 = sc_col0(s);
    if !sc_unroll_indent(s, col0) { return false; }

    if s.pos >= src.len {
        if s.has_pending_dir {
            return sc_fail(s, "directive without document");
        }
        if s.flow_level > 0 {
            return sc_fail(s, "unterminated flow collection at end of stream");
        }
        if !sc_unroll_indent(s, -1) { return false; }
        if !sc_remove_simple_key(src, s) { return false; }
        s.allow_simple = false;
        if !sc_push_token(s, Token { kind: TokKind.Eof, offset: s.pos as! u32, .. }) { return false; }
        s.stream_done = true;
        return true;
    }

    if s.flow_level > 0 && s.indent >= 0 && s.line > start_line && col0 <= s.indent {
        return sc_fail(s, "wrongly indented line inside flow collection");
    }

    let c = src[s.pos];
    let off = s.pos as! u32;

    // Column-0 directives and document markers
    if col0 == 0 {
        if c == '%' {
            return sc_scan_directive(src, s);
        }
        if c == '-' && is_doc_marker(src, s.pos, '-') {
            if !sc_unroll_indent(s, -1) { return false; }
            if !sc_remove_simple_key(src, s) { return false; }
            s.allow_simple = false;
            s.adjacent_value = false;
            if !s.has_pending_dir {
                s.has_yaml_dir = false;
                s.tag_handles.clear();
            }
            s.has_pending_dir = false;
            s.in_doc = true;
            s.pos += 3;
            return sc_push_token(s, Token { kind: TokKind.DocStart, offset: off, .. });
        }
        if c == '.' && is_doc_marker(src, s.pos, '.') {
            if s.has_pending_dir {
                return sc_fail(s, "directive cannot be followed directly by '...'");
            }
            if !sc_unroll_indent(s, -1) { return false; }
            if !sc_remove_simple_key(src, s) { return false; }
            s.allow_simple = false;
            s.adjacent_value = false;
            s.in_doc = false;
            s.has_yaml_dir = false;
            s.tag_handles.clear();
            s.pos += 3;
            let nl = find_newline_simd(src, s.pos);
            var k = s.pos;
            while k < nl && is_blank(src[k]) { k += 1; }
            if k < nl && src[k] != '#' {
                return sc_fail(s, "unexpected content after '...' document end marker");
            }
            return sc_push_token(s, Token { kind: TokKind.DocEnd, offset: off, .. });
        }
    }

    if s.has_pending_dir {
        return sc_fail(s, "expected '---' after directives");
    }
    s.in_doc = true;
    let was_adjacent = s.adjacent_value;
    s.adjacent_value = false;

    // Flow collection delimiters
    if c == '[' || c == '{' {
        if !sc_save_simple_key(src, s) { return false; }
        if s.flow_level >= 63 || s.simple_keys.len >= 64 {
            return sc_fail(s, "maximum flow nesting depth exceeded");
        }
        let bit = (1 as u64) << (s.flow_level as! u64);
        if c == '{' { s.flow_map_mask |= bit; } else { s.flow_map_mask &= ~bit; }
        s.flow_level += 1;
        s.simple_keys.push(SimpleKey { .. });
        s.allow_simple = true;
        s.pos += 1;
        return sc_push_token(s, Token {
            kind:   if c == '[' { TokKind.FlowSeqStart } else { TokKind.FlowMapStart },
            offset: off,
            ..
        });
    }
    if c == ']' || c == '}' {
        if !sc_remove_simple_key(src, s) { return false; }
        if s.flow_level > 0 {
            s.flow_level -= 1;
            s.simple_keys.pop();
        }
        s.allow_simple = false;
        s.adjacent_value = true;
        s.pos += 1;
        return sc_push_token(s, Token {
            kind:   if c == ']' { TokKind.FlowSeqEnd } else { TokKind.FlowMapEnd },
            offset: off,
            ..
        });
    }
    if c == ',' {
        if !sc_remove_simple_key(src, s) { return false; }
        s.allow_simple = true;
        s.pos += 1;
        return sc_push_token(s, Token { kind: TokKind.FlowEntry, offset: off, .. });
    }

    // Block sequence entry `- `
    if c == '-' && (is_blankz(src, s.pos + 1) || (s.flow_level > 0 && s.pos + 1 < src.len && is_flow_indicator(src[s.pos + 1]))) {
        if s.flow_level > 0 {
            return sc_fail(s, "'-' is not allowed as a plain scalar before flow indicator or whitespace");
        }
        if !s.allow_simple || s.tab_after_ind_line == s.line {
            return sc_fail(s, "block sequence entries are not allowed in this context");
        }
        if !sc_roll_indent(s, col0, -1, TokKind.BlockSeqStart, off) { return false; }
        if !sc_remove_simple_key(src, s) { return false; }
        s.allow_simple = true;
        s.block_ind_line = s.line;
        s.pos += 1;
        return sc_push_token(s, Token { kind: TokKind.BlockEntry, offset: off, .. });
    }

    // Explicit mapping key `? `
    if c == '?' && is_blankz(src, s.pos + 1) {
        if s.flow_level == 0 {
            if !s.allow_simple || s.tab_after_ind_line == s.line {
                return sc_fail(s, "mapping keys are not allowed in this context");
            }
            if !sc_roll_indent(s, col0, -1, TokKind.BlockMapStart, off) { return false; }
            s.block_ind_line = s.line;
        }
        if !sc_remove_simple_key(src, s) { return false; }
        s.allow_simple = s.flow_level == 0;
        s.pos += 1;
        return sc_push_token(s, Token { kind: TokKind.Key, offset: off, .. });
    }

    // Mapping value `:`
    let colon_ok = is_blankz(src, s.pos + 1)
        || (s.flow_level > 0 && (was_adjacent || (s.pos + 1 < src.len && is_flow_indicator(src[s.pos + 1]))));
    if c == ':' && colon_ok {
        let top = s.simple_keys.len - 1;
        let sk = s.simple_keys[top];
        if sk.possible {
            if s.flow_level == 0 && sk.line == s.tab_after_ind_line {
                return sc_fail(s, "tab cannot separate block indicator from nested block mapping");
            }
            let rel = (sk.token_num - s.tok_emitted) as! i32;
            if !sc_insert_token(s, rel, Token { kind: TokKind.Key, offset: sk.offset, .. }) { return false; }
            if !sc_roll_indent(s, sk.col - 1, sk.token_num, TokKind.BlockMapStart, sk.offset) { return false; }
            s.simple_keys[top].possible = false;
            s.active_simple_keys -= 1;
            s.allow_simple = false;
            if s.flow_level == 0 { s.block_ind_line = s.line; }
        } else {
            if s.flow_level == 0 {
                if !s.allow_simple || s.tab_after_ind_line == s.line {
                    return sc_fail(s, "mapping values are not allowed in this context");
                }
                if !sc_roll_indent(s, col0, -1, TokKind.BlockMapStart, off) { return false; }
                s.block_ind_line = s.line;
            }
            s.allow_simple = s.flow_level == 0;
        }
        s.pos += 1;
        return sc_push_token(s, Token { kind: TokKind.Value, offset: off, .. });
    }

    // Anchors, aliases, tags
    if c == '*' { return sc_scan_anchor(src, s, true); }
    if c == '&' { return sc_scan_anchor(src, s, false); }
    if c == '!' { return sc_scan_tag(src, s, decoded); }

    // Block scalars `|` and `>`
    if (c == '|' || c == '>') && s.flow_level == 0 {
        return sc_scan_block_scalar(src, s, decoded, c == '>');
    }

    // Quoted scalars
    if c == '\'' { return sc_scan_single_quoted(src, s, decoded); }
    if c == '"'  { return sc_scan_double_quoted(src, s, decoded); }

    // Plain scalar
    if c == '@' || c == '`' {
        return sc_fail(s, "reserved indicator cannot start a plain scalar");
    }
    if c == '\t' {
        return sc_fail(s, "tab character cannot be used for indentation");
    }
    return sc_scan_plain_scalar(src, s, decoded);
}

fn sc_needs_more_tokens_slow(src: const u8[:], s: DecoderState&) -> bool {
    if s.stream_done { return false; }
    if s.tok_len == 0 { return true; }
    if s.active_simple_keys == 0 { return false; }
    let _ = sc_stale_simple_keys(src, s);
    if s.active_simple_keys == 0 { return false; }
    for sk in s.simple_keys {
        if sk.possible && sk.token_num == s.tok_emitted {
            return true;
        }
    }
    return false;
}

// Peek at the next ready token (O(1) 1-branch fast path when ring has token & no active simple key!).
inline fn sc_peek_token(src: const u8[:], s: DecoderState&, decoded: u8[>..]&) -> Token, bool {
    if s.tok_len > 0 && s.active_simple_keys == 0 {
        return s.tok_ring[s.tok_head], true;
    }
    while sc_needs_more_tokens_slow(src, s) {
        if !sc_fetch_next_token(src, s, decoded) {
            return Token { kind: TokKind.Eof, .. }, false;
        }
        if !s.err.ok {
            return Token { kind: TokKind.Eof, .. }, false;
        }
    }
    if s.tok_len == 0 {
        return Token { kind: TokKind.Eof, .. }, true;
    }
    return s.tok_ring[s.tok_head], true;
}

// Consume the already-peeked head token in O(1) (no extra peek!).
inline fn sc_consume_token(s: DecoderState&) {
    if s.tok_len > 0 {
        s.tok_head = (s.tok_head + 1) & 127;
        s.tok_len -= 1;
        s.tok_emitted += 1;
    }
}

// Consume and return the next ready token.
inline fn sc_next_token(src: const u8[:], s: DecoderState&, decoded: u8[>..]&) -> Token, bool {
    let tok, ok = sc_peek_token(src, s, decoded);
    if !ok { return tok, false; }
    sc_consume_token(s);
    return tok, true;
}
