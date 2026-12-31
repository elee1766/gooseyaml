// Position-independent flat-arena YAML 1.2 DOM (`YamlDoc` with `YamlVal..[>..]` & 4-byte `&<u32>` links)
// plus zero-DOM streaming `yaml_to_json` converter.
namespace yaml;

import std;
import .token;
import .schema;
import .scanner;
import .decoder;
import .options;

enum YamlVal {
    Null,
    Bool  { v: bool },
    Int   { v: i64 },
    Uint  { v: u64 },
    Float { v: f64 },
    Str   { off: u32, len: u32 },
    Seq   { head: const YamlVal..&<u32>? },
    Map   { head: const YamlVal..&<u32>? },
    Elem  { val: const YamlVal..&<u32>, next: const YamlVal..&<u32>? },
    Pair  { key: const YamlVal..&<u32>, val: const YamlVal..&<u32>, next: const YamlVal..&<u32>? },
}

root struct YamlDoc {
    nodes: YamlVal..[>..]       = [],
    pool:  u8[>..]              = [],
    roots: const YamlVal..&[>..] = [],
}

inline fn dom_str(doc: const YamlDoc&, off: u32, len: u32) -> const u8[:] {
    if len == 0 { return ""; }
    return doc.pool[off..off + len];
}

fn dom_put_str(doc: YamlDoc&, s: const u8[:]) -> u32, u32 {
    if s.len == 0 { return 0, 0; }
    let off = doc.pool.len as! u32;
    doc.pool.append(s);
    return off, s.len as! u32;
}

fn dom_push_scalar(src: const u8[:], dec: const yamltext::Decoder&, doc: YamlDoc&, ev: yamltext::Event) -> const YamlVal..& {
    let s = yamltext::event_text(src, dec, ev);
    let tag = yamltext::event_tag(src, dec, ev);

    // Respect explicit standard tags (`!!str`, `!!null`, `!!bool`, `!!int`, `!!float`)
    if tag == "!!str" || ev.style != yamltext::ScalarStyle.Plain {
        let off, len = dom_put_str(doc, s);
        return doc.nodes.push(YamlVal.Str { off: off, len: len });
    }
    if tag == "!!null" {
        return doc.nodes.push(YamlVal.Null {});
    }
    if tag == "!!bool" {
        let bv, bok = yamltext::parse_core_bool(s);
        if bok { return doc.nodes.push(YamlVal.Bool { v: bv }); }
    }
    if tag == "!!int" {
        let iv, iok = yamltext::parse_core_i64(s);
        if iok { return doc.nodes.push(YamlVal.Int { v: iv }); }
        let uv, uok = yamltext::parse_core_u64(s);
        if uok { return doc.nodes.push(YamlVal.Uint { v: uv }); }
    }
    if tag == "!!float" {
        let fv, fok = yamltext::parse_core_f64(s);
        if fok { return doc.nodes.push(YamlVal.Float { v: fv }); }
    }

    // YAML 1.2 Core Schema resolution for plain scalars
    match yamltext::classify_core_plain(s) {
        Null  => { return doc.nodes.push(YamlVal.Null {}); },
        Bool  => {
            let bv, _ = yamltext::parse_core_bool(s);
            return doc.nodes.push(YamlVal.Bool { v: bv });
        },
        Int   => {
            let iv, _ = yamltext::parse_core_i64(s);
            return doc.nodes.push(YamlVal.Int { v: iv });
        },
        Uint  => {
            let uv, _ = yamltext::parse_core_u64(s);
            return doc.nodes.push(YamlVal.Uint { v: uv });
        },
        Float => {
            let fv, _ = yamltext::parse_core_f64(s);
            return doc.nodes.push(YamlVal.Float { v: fv });
        },
        Str   => {
            let off, len = dom_put_str(doc, s);
            return doc.nodes.push(YamlVal.Str { off: off, len: len });
        },
    }
}

recursive fn dom_parse_node(
    src: const u8[:],
    dec: yamltext::Decoder&,
    doc: YamlDoc&,
    err: Error&,
) -> const YamlVal..&? {
    let ev, ok = yamltext::next_event(src, dec);
    if !ok { let _ = set_syntax(err, dec.s.err); return null; }

    if ev.kind == yamltext::EventKind.Scalar {
        let r = dom_push_scalar(src, dec, doc, ev);
        return r;
    }

    if ev.kind == yamltext::EventKind.SeqStart {
        // Collect elements in reverse-linked list, then reverse to source order (keeps `doc.nodes` flat & grow-only!)
        var head: const YamlVal..&? = null;
        while true {
            let pev, pok = yamltext::peek_event(src, dec);
            if !pok { let _ = set_syntax(err, dec.s.err); return null; }
            if pev.kind == yamltext::EventKind.SeqEnd {
                let _, _ = yamltext::next_event(src, dec);
                break;
            }
            let elem = dom_parse_node(src, dec, doc, err);
            guard elem else { return null; }
            head .= doc.nodes.push(YamlVal.Elem { val: elem, next: head });
        }
        return doc.nodes.push(YamlVal.Seq { head: head });
    }

    if ev.kind == yamltext::EventKind.MapStart {
        var head: const YamlVal..&? = null;
        while true {
            let pev, pok = yamltext::peek_event(src, dec);
            if !pok { let _ = set_syntax(err, dec.s.err); return null; }
            if pev.kind == yamltext::EventKind.MapEnd {
                let _, _ = yamltext::next_event(src, dec);
                break;
            }
            let k = dom_parse_node(src, dec, doc, err);
            guard k else { return null; }
            let v = dom_parse_node(src, dec, doc, err);
            guard v else { return null; }
            head .= doc.nodes.push(YamlVal.Pair { key: k, val: v, next: head });
        }
        return doc.nodes.push(YamlVal.Map { head: head });
    }

    let _ = set_err_at(src, err, "unexpected event while building YAML DOM", ev.offset);
    return null;
}

// Parse all documents in `src` into flat-arena `doc` (pass a fresh `YamlDoc { .. }`).
fn parse_dom(src: const u8[:], doc: YamlDoc&, err: Error&) -> bool {
    var dec = yamltext::Decoder { .. };
    yamltext::init_decoder(dec, src, true);
    let e0, ok0 = yamltext::next_event(src, dec);
    guard ok0 && e0.kind == yamltext::EventKind.StreamStart else { return set_syntax(err, dec.s.err); }
    while true {
        let ev, ok = yamltext::next_event(src, dec);
        guard ok else { return set_syntax(err, dec.s.err); }
        if ev.kind == yamltext::EventKind.StreamEnd { return true; }
        if ev.kind == yamltext::EventKind.DocStart {
            let root = dom_parse_node(src, dec, doc, err);
            guard root else { return false; }
            doc.roots.push(root);
            let e_end, ok_end = yamltext::next_event(src, dec);
            guard ok_end && e_end.kind == yamltext::EventKind.DocEnd else { return set_syntax(err, dec.s.err); }
        }
    }
    return true;
}

// Lookup a string key in a `YamlVal.Map` node (returns value node or null).
fn dom_get(doc: const YamlDoc&, m: const YamlVal..&, key: const u8[:]) -> const YamlVal..&? {
    match m {
        Map &mp => {
            var cur: const YamlVal..&? = mp.head;
            while cur {
                match cur {
                    Pair &p => {
                        match p.key {
                            Str &ks => {
                                if dom_str(doc, ks.off, ks.len) == key {
                                    return p.val;
                                }
                            },
                            _ => {},
                        }
                        cur .= p.next;
                    },
                    _ => { break; },
                }
            }
        },
        _ => {},
    }
    return null;
}

// ============================================================================
// Streaming Zero-DOM YAML 1.2 -> JSON Converter
// ============================================================================

fn json_write_str(out: u8[>..]&, s: const u8[:]) {
    out.push('"');
    for c in s {
        if c == '"' { out.append("\\\""); }
        else if c == '\\' { out.append("\\\\"); }
        else if c == '\n' { out.append("\\n"); }
        else if c == '\r' { out.append("\\r"); }
        else if c == '\t' { out.append("\\t"); }
        else if c == 0x08 { out.append("\\b"); }
        else if c == 0x0C { out.append("\\f"); }
        else if c < 32 {
            const HEX: const u8[:] = "0123456789abcdef";
            out.append("\\u00");
            out.push(HEX[(c >> 4) & 0xF]);
            out.push(HEX[c & 0xF]);
        } else {
            out.push(c);
        }
    }
    out.push('"');
}

fn json_write_scalar(src: const u8[:], dec: const yamltext::Decoder&, ev: yamltext::Event, out: u8[>..]&, as_key: bool) {
    let s = yamltext::event_text(src, dec, ev);
    let tag = yamltext::event_tag(src, dec, ev);
    if as_key || tag == "!" || tag == "!!str" || tag == "tag:yaml.org,2002:str" || ev.style != yamltext::ScalarStyle.Plain {
        json_write_str(out, s);
        return;
    }
    match yamltext::classify_core_plain(s) {
        Null  => { out.append("null"); },
        Bool  => {
            let bv, _ = yamltext::parse_core_bool(s);
            out.append(if bv { "true" } else { "false" });
        },
        Int   => {
            let iv, _ = yamltext::parse_core_i64(s);
            yamltext::append_i64(out, iv);
        },
        Uint  => {
            let uv, _ = yamltext::parse_core_u64(s);
            yamltext::append_u64(out, uv);
        },
        Float => {
            let fv, _ = yamltext::parse_core_f64(s);
            if fv != fv || fv > 1.7976931348623157e308 || fv < -1.7976931348623157e308 {
                out.append("null");
            } else {
                format(out, fv);
            }
        },
        Str   => { json_write_str(out, s); },
    }
}

recursive fn emit_json_node(src: const u8[:], dec: yamltext::Decoder&, out: u8[>..]&, err: Error&) -> bool {
    let ev, ok = yamltext::next_event(src, dec);
    guard ok else { return set_syntax(err, dec.s.err); }

    if ev.kind == yamltext::EventKind.Scalar {
        json_write_scalar(src, dec, ev, out, false);
        return true;
    }
    if ev.kind == yamltext::EventKind.SeqStart {
        out.push('[');
        var first = true;
        while true {
            let pev, pok = yamltext::peek_event(src, dec);
            guard pok else { return set_syntax(err, dec.s.err); }
            if pev.kind == yamltext::EventKind.SeqEnd {
                let _, _ = yamltext::next_event(src, dec);
                break;
            }
            if !first { out.push(','); }
            first = false;
            guard emit_json_node(src, dec, out, err) else { return false; }
        }
        out.push(']');
        return true;
    }
    if ev.kind == yamltext::EventKind.MapStart {
        out.push('{');
        var first = true;
        while true {
            let pev, pok = yamltext::peek_event(src, dec);
            guard pok else { return set_syntax(err, dec.s.err); }
            if pev.kind == yamltext::EventKind.MapEnd {
                let _, _ = yamltext::next_event(src, dec);
                break;
            }
            let kev, kok = yamltext::next_event(src, dec);
            guard kok else { return set_syntax(err, dec.s.err); }
            guard kev.kind == yamltext::EventKind.Scalar else {
                return set_err_at(src, err, "JSON requires scalar object keys", kev.offset);
            }
            if !first { out.push(','); }
            first = false;
            json_write_scalar(src, dec, kev, out, true);
            out.push(':');
            guard emit_json_node(src, dec, out, err) else { return false; }
        }
        out.push('}');
        return true;
    }
    return set_err_at(src, err, "unexpected event converting YAML to JSON", ev.offset);
}

// Stream-convert the first YAML document in `src` directly to JSON bytes (zero DOM!).
fn yaml_to_json(src: const u8[:], out: u8[>..]&, err: Error&) -> bool {
    var dec = yamltext::Decoder { .. };
    yamltext::init_decoder(dec, src, true);
    let e0, ok0 = yamltext::next_event(src, dec);
    guard ok0 && e0.kind == yamltext::EventKind.StreamStart else { return set_syntax(err, dec.s.err); }
    let e1, ok1 = yamltext::next_event(src, dec);
    guard ok1 else { return set_syntax(err, dec.s.err); }
    if e1.kind == yamltext::EventKind.StreamEnd {
        out.append("null");
        return true;
    }
    guard e1.kind == yamltext::EventKind.DocStart else { return set_err_at(src, err, "expected document start", e1.offset); }
    guard emit_json_node(src, dec, out, err) else { return false; }
    let e2, ok2 = yamltext::next_event(src, dec);
    guard ok2 && e2.kind == yamltext::EventKind.DocEnd else { return set_syntax(err, dec.s.err); }
    return true;
}
