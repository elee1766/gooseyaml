// Compact Token, Event, ScalarStyle, and stack-resident SyntaxError definitions for yamltext.
// Designed for Goose's memory model:
// - Token is 16 bytes, Event is 32 bytes (u32 spans + packed flags; lazy line/col on error)
// - SyntaxError uses stack-resident `u8[..128]` (zero heap allocation!)
namespace yamltext;

import std;

enum ScalarStyle {
    Plain,
    SingleQuoted,
    DoubleQuoted,
    Literal,
    Folded,
}

enum EventKind {
    None,
    StreamStart,
    StreamEnd,
    DocStart,
    DocEnd,
    SeqStart,
    SeqEnd,
    MapStart,
    MapEnd,
    Scalar,
    Alias,
}

enum TokKind {
    Eof,
    DocStart,      // ---
    DocEnd,        // ...
    BlockSeqStart,
    BlockMapStart,
    BlockEnd,
    FlowSeqStart,  // [
    FlowSeqEnd,    // ]
    FlowMapStart,  // {
    FlowMapEnd,    // }
    BlockEntry,    // -
    FlowEntry,     // ,
    Key,           // ? or backpatched implicit key
    Value,         // :
    Anchor,        // &name
    Tag,           // !tag / !!str / !<verbatim>
    Alias,         // *name
    Scalar,
}

const EV_DECODED:     u8 = 1;
const EV_FLOW:        u8 = 2;
const EV_TAG_DECODED: u8 = 4;

struct Mark {
    offset: i64 = 0,
    line:   i32 = 1,
    col:    i32 = 1,
}

// Compute 1-based line and column lazily on error (zero cost on the happy path).
fn mark_at(src: const u8[:], offset: i64) -> Mark {
    let lim = if offset < src.len { offset } else { src.len };
    var line: i32 = 1;
    var col: i32 = 1;
    var i: i64 = 0;
    while i < lim {
        if src[i] == '\r' {
            if i + 1 < lim && src[i + 1] == '\n' { i += 1; }
            line += 1;
            col = 1;
        } else if src[i] == '\n' {
            line += 1;
            col = 1;
        } else {
            col += 1;
        }
        i += 1;
    }
    return Mark { offset: offset, line: line, col: col };
}

struct SyntaxError {
    ok:      bool     = true,
    offset:  i64      = 0,
    line:    i32      = 1,
    col:     i32      = 1,
    message: u8[..128] = "",
}

fn syntax_ok() -> SyntaxError {
    return SyntaxError { ok: true, .. };
}

fn syntax_err(msg: const u8[:], m: Mark) -> SyntaxError {
    var s: u8[..128] = "";
    let n = if msg.len <= 128 { msg.len } else { 128 };
    s.append(msg[..n]);
    return SyntaxError {
        ok:      false,
        offset:  m.offset,
        line:    m.line,
        col:     m.col,
        message: s,
    };
}

// Compact 16-byte scanned token referencing `src[start..start+len]` or `decoder.decoded[start..start+len]`.
struct Token {
    kind:       TokKind     = TokKind.Eof,
    style:      ScalarStyle = ScalarStyle.Plain,
    in_decoded: bool        = false,
    start:      u32         = 0,
    len:        u32         = 0,
    offset:     u32         = 0,
}

// Compact 32-byte pull-stream parser event.
struct Event {
    start:        u32         = 0,
    len:          u32         = 0,
    anchor_start: u32         = 0,
    anchor_len:   u32         = 0,
    tag_start:    u32         = 0,
    tag_len:      u32         = 0,
    offset:       u32         = 0,
    kind:         EventKind   = EventKind.None,
    style:        ScalarStyle = ScalarStyle.Plain,
    flags:        u8          = 0,
}

inline fn ev_in_decoded(ev: Event) -> bool { return (ev.flags & EV_DECODED) != 0; }
inline fn ev_is_flow(ev: Event) -> bool { return (ev.flags & EV_FLOW) != 0; }
inline fn ev_tag_decoded(ev: Event) -> bool { return (ev.flags & EV_TAG_DECODED) != 0; }
