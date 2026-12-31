// Streaming YAML 1.2 Encoder (`yamltext::Encoder`):
// Supports clean 2-space block style, compact flow style (`{a: 1, b: [2, 3]}`),
// auto-quoting under YAML 1.2 Core Schema, literal `|` block scalars for multiline strings,
// and multi-document `---` streams.
namespace yamltext;

import std;
import .token;
import .schema;

enum EncFrameKind {
    Doc,
    BlockMap,
    BlockSeq,
    FlowMap,
    FlowSeq,
}

struct EncFrame {
    kind:       EncFrameKind = EncFrameKind.Doc,
    indent:     i32          = 0,
    count:      i64          = 0,
    expect_val: bool         = false,
    after_key:  bool         = false,
}

root struct Encoder {
    indent_step: i32           = 2,
    flow_mode:   bool          = false,
    stack:       EncFrame[>..] = [],
    doc_count:   i32           = 0,
    err:         SyntaxError   = SyntaxError { ok: true, .. },
}

fn init_encoder(enc: Encoder&, indent_step: i32 = 2, flow_mode: bool = false) {
    enc.indent_step = if indent_step > 0 { indent_step } else { 2 };
    enc.flow_mode = flow_mode;
    enc.stack.clear();
    enc.doc_count = 0;
    enc.err = syntax_ok();
    enc.stack.push(EncFrame { kind: EncFrameKind.Doc, indent: 0, .. });
}

fn push_indent(out: u8[>..]&, n: i32) {
    for _ in n { out.push(' '); }
}

fn append_i64(out: u8[>..]&, v: i64) {
    if v == 0 { out.push('0'); return; }
    var x: u64 = 0;
    if v < 0 {
        out.push('-');
        x = ((-(v + 1)) as! u64) + 1;
    } else {
        x = v as! u64;
    }
    var tmp: u8[..24] = [];
    while x > 0 {
        tmp.push(('0' + (x % 10)) as! u8);
        x /= 10;
    }
    var k = tmp.len - 1;
    while k >= 0 { out.push(tmp[k]); k -= 1; }
}

fn append_u64(out: u8[>..]&, v: u64) {
    if v == 0 { out.push('0'); return; }
    var x = v;
    var tmp: u8[..24] = [];
    while x > 0 {
        tmp.push(('0' + (x % 10)) as! u8);
        x /= 10;
    }
    var k = tmp.len - 1;
    while k >= 0 { out.push(tmp[k]); k -= 1; }
}

fn append_f64(out: u8[>..]&, v: f64) {
    if v != v { out.append(".nan"); return; }
    if v > 1.7976931348623157e308 { out.append(".inf"); return; }
    if v < -1.7976931348623157e308 { out.append("-.inf"); return; }
    format(out, v);
}

fn write_double_quoted(out: u8[>..]&, s: const u8[:]) {
    out.push('"');
    for c in s {
        if c == '"' { out.append("\\\""); }
        else if c == '\\' { out.append("\\\\"); }
        else if c == '\n' { out.append("\\n"); }
        else if c == '\r' { out.append("\\r"); }
        else if c == '\t' { out.append("\\t"); }
        else if c == 0 { out.append("\\0"); }
        else if c < 32 || c == 127 {
            const HEX: const u8[:] = "0123456789abcdef";
            out.append("\\x");
            out.push(HEX[(c >> 4) & 0xF]);
            out.push(HEX[c & 0xF]);
        } else {
            out.push(c);
        }
    }
    out.push('"');
}

fn has_newline_only_printable(s: const u8[:]) -> bool {
    var has_nl = false;
    for c in s {
        if c == '\n' { has_nl = true; continue; }
        if c < 32 && c != '\t' { return false; }
        if c == 127 { return false; }
    }
    return has_nl;
}

// Emit structural prefix before writing a scalar or starting a nested container.
fn enc_before_item(enc: Encoder&, out: u8[>..]&, is_container: bool) -> i32 {
    let top = enc.stack.len - 1;
    let fk = enc.stack[top].kind;
    let ind = enc.stack[top].indent;

    match fk {
        Doc => {
            enc.stack[top].count += 1;
            return ind;
        },
        FlowSeq => {
            if enc.stack[top].count > 0 { out.append(", "); }
            enc.stack[top].count += 1;
            return ind;
        },
        FlowMap => {
            if !enc.stack[top].expect_val {
                if enc.stack[top].count > 0 { out.append(", "); }
                enc.stack[top].expect_val = true;
            } else {
                out.append(": ");
                enc.stack[top].expect_val = false;
                enc.stack[top].count += 1;
            }
            return ind;
        },
        BlockSeq => {
            if enc.stack[top].count > 0 || (out.len > 0 && out[out.len - 1] != '\n' && out[out.len - 1] != ' ') {
                if out.len > 0 && out[out.len - 1] != '\n' { out.push('\n'); }
                push_indent(out, ind);
            } else if out.len > 0 && out[out.len - 1] == '\n' {
                push_indent(out, ind);
            }
            out.append("- ");
            enc.stack[top].count += 1;
            return ind + enc.indent_step;
        },
        BlockMap => {
            if !enc.stack[top].expect_val {
                if enc.stack[top].count > 0 {
                    if out.len > 0 && out[out.len - 1] != '\n' { out.push('\n'); }
                    push_indent(out, ind);
                } else if out.len > 0 && out[out.len - 1] == '\n' {
                    push_indent(out, ind);
                }
                enc.stack[top].expect_val = true;
                return ind;
            } else {
                if is_container {
                    out.append(":\n");
                } else {
                    out.append(": ");
                }
                enc.stack[top].expect_val = false;
                enc.stack[top].count += 1;
                return ind + enc.indent_step;
            }
        },
    }
}

fn write_doc_start(enc: Encoder&, out: u8[>..]&) {
    if out.len > 0 && out[out.len - 1] != '\n' { out.push('\n'); }
    out.append("---\n");
    enc.doc_count += 1;
}

fn write_map_start(enc: Encoder&, out: u8[>..]&, flow: bool = false) {
    let use_flow = flow || enc.flow_mode || (enc.stack.len > 0 && (
        enc.stack[enc.stack.len - 1].kind == EncFrameKind.FlowMap
        || enc.stack[enc.stack.len - 1].kind == EncFrameKind.FlowSeq
    ));
    let next_ind = enc_before_item(enc, out, !use_flow);
    if use_flow {
        out.push('{');
        enc.stack.push(EncFrame { kind: EncFrameKind.FlowMap, indent: next_ind, .. });
    } else {
        enc.stack.push(EncFrame { kind: EncFrameKind.BlockMap, indent: next_ind, .. });
    }
}

fn write_map_end(enc: Encoder&, out: u8[>..]&) {
    let top = enc.stack.len - 1;
    let f = enc.stack[top];
    enc.stack.pop();
    if f.kind == EncFrameKind.FlowMap {
        out.push('}');
    } else if f.kind == EncFrameKind.BlockMap && f.count == 0 {
        // Empty mapping: replace trailing ":\n" with ": {}" or write "{}"
        if out.len >= 2 && out[out.len - 2] == ':' && out[out.len - 1] == '\n' {
            out.pop();
            out.append(" {}");
        } else {
            out.append("{}");
        }
    }
}

fn write_seq_start(enc: Encoder&, out: u8[>..]&, flow: bool = false) {
    let use_flow = flow || enc.flow_mode || (enc.stack.len > 0 && (
        enc.stack[enc.stack.len - 1].kind == EncFrameKind.FlowMap
        || enc.stack[enc.stack.len - 1].kind == EncFrameKind.FlowSeq
    ));
    let next_ind = enc_before_item(enc, out, !use_flow);
    if use_flow {
        out.push('[');
        enc.stack.push(EncFrame { kind: EncFrameKind.FlowSeq, indent: next_ind, .. });
    } else {
        enc.stack.push(EncFrame { kind: EncFrameKind.BlockSeq, indent: next_ind, .. });
    }
}

fn write_seq_end(enc: Encoder&, out: u8[>..]&) {
    let top = enc.stack.len - 1;
    let f = enc.stack[top];
    enc.stack.pop();
    if f.kind == EncFrameKind.FlowSeq {
        out.push(']');
    } else if f.kind == EncFrameKind.BlockSeq && f.count == 0 {
        if out.len >= 2 && out[out.len - 2] == ':' && out[out.len - 1] == '\n' {
            out.pop();
            out.append(" []");
        } else {
            out.append("[]");
        }
    }
}

fn write_null(enc: Encoder&, out: u8[>..]&) {
    let _ = enc_before_item(enc, out, false);
    out.append("null");
}

fn write_bool(enc: Encoder&, out: u8[>..]&, v: bool) {
    let _ = enc_before_item(enc, out, false);
    out.append(if v { "true" } else { "false" });
}

fn write_int(enc: Encoder&, out: u8[>..]&, v: i64) {
    let _ = enc_before_item(enc, out, false);
    append_i64(out, v);
}

fn write_uint(enc: Encoder&, out: u8[>..]&, v: u64) {
    let _ = enc_before_item(enc, out, false);
    append_u64(out, v);
}

fn write_float(enc: Encoder&, out: u8[>..]&, v: f64) {
    let _ = enc_before_item(enc, out, false);
    append_f64(out, v);
}

fn write_string(enc: Encoder&, out: u8[>..]&, s: const u8[:]) {
    let top = enc.stack.len - 1;
    let in_flow = enc.flow_mode
        || enc.stack[top].kind == EncFrameKind.FlowMap
        || enc.stack[top].kind == EncFrameKind.FlowSeq;
    let is_key = (enc.stack[top].kind == EncFrameKind.BlockMap || enc.stack[top].kind == EncFrameKind.FlowMap)
        && !enc.stack[top].expect_val;
    let child_ind = enc_before_item(enc, out, false);

    // Use clean literal `|` block scalar for multiline printable values in block mode
    if !in_flow && !is_key && has_newline_only_printable(s) {
        let ends_nl = s.len > 0 && s[s.len - 1] == '\n';
        let ends_2nl = s.len >= 2 && s[s.len - 1] == '\n' && s[s.len - 2] == '\n';
        if !ends_nl { out.append("|-\n"); }
        else if ends_2nl { out.append("|+\n"); }
        else { out.append("|\n"); }

        let limit = if ends_nl && !ends_2nl { s.len - 1 } else { s.len };
        var i: i64 = 0;
        while i < limit {
            var e = i;
            while e < limit && s[e] != '\n' { e += 1; }
            if e > i {
                push_indent(out, child_ind);
                out.append(s[i..e]);
            }
            if e < limit { out.push('\n'); }
            i = e + 1;
        }
        return;
    }

    if !needs_yaml_quoting(s) {
        out.append(s);
    } else {
        write_double_quoted(out, s);
    }
}

fn write_key(enc: Encoder&, out: u8[>..]&, key: const u8[:]) {
    write_string(enc, out, key);
}
