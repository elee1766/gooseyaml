// Pull-event YAML 1.2 parser (`yamltext::Decoder`) with zero-DOM streaming,
// flat single-pointer `DecoderState`, and lazy anchor/alias replay.
namespace yamltext;

import std;
import .token;
import .scanner;

inline fn dec_ok(dec: const Decoder&) -> bool {
    return dec.s.err.ok;
}

inline fn dec_error(dec: const Decoder&) -> const SyntaxError& {
    return dec.s.err;
}

inline fn event_text(src: const u8[:], dec: const Decoder&, ev: Event) -> const u8[:] {
    if ev.len == 0 { return ""; }
    if ev_in_decoded(ev) {
        return dec.decoded[ev.start..ev.start + ev.len];
    }
    return src[ev.start..ev.start + ev.len];
}

inline fn event_anchor(src: const u8[:], ev: Event) -> const u8[:] {
    if ev.anchor_len == 0 { return ""; }
    return src[ev.anchor_start..ev.anchor_start + ev.anchor_len];
}

inline fn event_tag(src: const u8[:], dec: const Decoder&, ev: Event) -> const u8[:] {
    if ev.tag_len == 0 { return ""; }
    if ev_tag_decoded(ev) {
        return dec.decoded[ev.tag_start..ev.tag_start + ev.tag_len];
    }
    return src[ev.tag_start..ev.tag_start + ev.tag_len];
}

inline fn pop_state(s: DecoderState&) -> PState {
    if s.states.len == 0 { return PState.End; }
    let st = s.states[s.states.len - 1];
    s.states.pop();
    return st;
}

inline fn push_state(s: DecoderState&, st: PState) -> bool {
    if s.states.len >= 256 {
        return sc_fail(s, "maximum YAML parser state depth exceeded");
    }
    s.states.push(st);
    return true;
}

inline fn empty_scalar_event(off: u32) -> Event {
    return Event {
        kind:   EventKind.Scalar,
        style:  ScalarStyle.Plain,
        offset: off,
        ..
    };
}

// Parse a node (fast-path for plain/quoted scalars with no &anchor or !tag).
fn parse_node(src: const u8[:], s: DecoderState&, decoded: u8[>..]&, allow_block: bool, indentless_seq: bool) -> Event, bool {
    let tok0, ok0 = sc_peek_token(src, s, decoded);
    if !ok0 { return Event { .. }, false; }

    // HOT PATH (95%+ of all YAML nodes): bare scalar with no anchor/tag!
    if tok0.kind == TokKind.Scalar {
        sc_consume_token(s);
        s.state = pop_state(s);
        return Event {
            start:  tok0.start,
            len:    tok0.len,
            offset: tok0.offset,
            kind:   EventKind.Scalar,
            style:  tok0.style,
            flags:  if tok0.in_decoded { EV_DECODED } else { 0 },
            ..
        }, true;
    }

    if tok0.kind == TokKind.Alias {
        sc_consume_token(s);
        s.state = pop_state(s);
        return Event {
            start:  tok0.start,
            len:    tok0.len,
            offset: tok0.offset,
            kind:   EventKind.Alias,
            ..
        }, true;
    }

    var anchor_s: u32 = 0;
    var anchor_l: u32 = 0;
    var tag_s: u32 = 0;
    var tag_l: u32 = 0;
    var prop_flags: u8 = 0;
    let start_off = tok0.offset;

    // Collect up to one anchor and one tag in either order (only entered when tok0 is Anchor or Tag)
    if tok0.kind == TokKind.Anchor || tok0.kind == TokKind.Tag {
        for _ in 2 {
            let t, ok = sc_peek_token(src, s, decoded);
            if !ok { return Event { .. }, false; }
            if t.kind == TokKind.Anchor && anchor_l == 0 {
                sc_consume_token(s);
                anchor_s = t.start;
                anchor_l = t.len;
            } else if t.kind == TokKind.Tag && tag_l == 0 {
                sc_consume_token(s);
                tag_s = t.start;
                tag_l = t.len;
                if t.in_decoded { prop_flags |= EV_TAG_DECODED; }
            } else {
                break;
            }
        }
    }

    let tok, ok = sc_peek_token(src, s, decoded);
    if !ok { return Event { .. }, false; }

    if indentless_seq && tok.kind == TokKind.BlockEntry {
        s.state = PState.IndentlessSeqEntry;
        return Event {
            anchor_start: anchor_s,
            anchor_len:   anchor_l,
            tag_start:    tag_s,
            tag_len:      tag_l,
            offset:       start_off,
            kind:         EventKind.SeqStart,
            flags:        prop_flags,
            ..
        }, true;
    }

    if tok.kind == TokKind.Scalar {
        sc_consume_token(s);
        s.state = pop_state(s);
        let fl: u8 = prop_flags | (if tok.in_decoded { EV_DECODED } else { 0 });
        return Event {
            start:        tok.start,
            len:          tok.len,
            anchor_start: anchor_s,
            anchor_len:   anchor_l,
            tag_start:    tag_s,
            tag_len:      tag_l,
            offset:       tok.offset,
            kind:         EventKind.Scalar,
            style:        tok.style,
            flags:        fl,
        }, true;
    }

    if tok.kind == TokKind.FlowSeqStart {
        sc_consume_token(s);
        s.state = PState.FlowSeqFirstEntry;
        return Event {
            anchor_start: anchor_s,
            anchor_len:   anchor_l,
            tag_start:    tag_s,
            tag_len:      tag_l,
            offset:       start_off,
            kind:         EventKind.SeqStart,
            flags:        prop_flags | EV_FLOW,
            ..
        }, true;
    }

    if tok.kind == TokKind.FlowMapStart {
        sc_consume_token(s);
        s.state = PState.FlowMapFirstKey;
        return Event {
            anchor_start: anchor_s,
            anchor_len:   anchor_l,
            tag_start:    tag_s,
            tag_len:      tag_l,
            offset:       start_off,
            kind:         EventKind.MapStart,
            flags:        prop_flags | EV_FLOW,
            ..
        }, true;
    }

    if allow_block && tok.kind == TokKind.BlockSeqStart {
        sc_consume_token(s);
        s.state = PState.BlockSeqFirstEntry;
        return Event {
            anchor_start: anchor_s,
            anchor_len:   anchor_l,
            tag_start:    tag_s,
            tag_len:      tag_l,
            offset:       start_off,
            kind:         EventKind.SeqStart,
            flags:        prop_flags,
            ..
        }, true;
    }

    if allow_block && tok.kind == TokKind.BlockMapStart {
        sc_consume_token(s);
        s.state = PState.BlockMapFirstKey;
        return Event {
            anchor_start: anchor_s,
            anchor_len:   anchor_l,
            tag_start:    tag_s,
            tag_len:      tag_l,
            offset:       start_off,
            kind:         EventKind.MapStart,
            flags:        prop_flags,
            ..
        }, true;
    }

    // Empty scalar (implicit null value/key, or anchor/tag with empty scalar)
    if anchor_l > 0 || tag_l > 0 || tok.kind == TokKind.BlockEnd || tok.kind == TokKind.Key
        || tok.kind == TokKind.Value || tok.kind == TokKind.BlockEntry || tok.kind == TokKind.FlowEntry
        || tok.kind == TokKind.FlowSeqEnd || tok.kind == TokKind.FlowMapEnd
        || tok.kind == TokKind.DocStart || tok.kind == TokKind.DocEnd || tok.kind == TokKind.Eof {
        s.state = pop_state(s);
        return Event {
            anchor_start: anchor_s,
            anchor_len:   anchor_l,
            tag_start:    tag_s,
            tag_len:      tag_l,
            offset:       start_off,
            kind:         EventKind.Scalar,
            style:        ScalarStyle.Plain,
            flags:        prop_flags,
            ..
        }, true;
    }

    let _ = sc_fail_off(src, s, "unexpected token while parsing node", tok.offset);
    return Event { .. }, false;
}

// Core LL(1) state-machine step producing one raw Event (takes ONLY flat DecoderState + decoded!).
fn parse_raw_event(src: const u8[:], s: DecoderState&, decoded: u8[>..]&) -> Event, bool {
    match s.state {
        BlockMapFirstKey, BlockMapKey => {
            let tok, ok = sc_peek_token(src, s, decoded);
            if !ok { return Event { .. }, false; }
            if tok.kind == TokKind.Key {
                sc_consume_token(s);
                let nxt, nok = sc_peek_token(src, s, decoded);
                if !nok { return Event { .. }, false; }
                // HOT PATH: plain/quoted scalar mapping key!
                if nxt.kind == TokKind.Scalar {
                    sc_consume_token(s);
                    s.state = PState.BlockMapValue;
                    return Event {
                        start:  nxt.start,
                        len:    nxt.len,
                        offset: nxt.offset,
                        kind:   EventKind.Scalar,
                        style:  nxt.style,
                        flags:  if nxt.in_decoded { EV_DECODED } else { 0 },
                        ..
                    }, true;
                }
                if nxt.kind == TokKind.Key || nxt.kind == TokKind.Value || nxt.kind == TokKind.BlockEnd {
                    s.state = PState.BlockMapValue;
                    return empty_scalar_event(nxt.offset), true;
                }
                if !push_state(s, PState.BlockMapValue) { return Event { .. }, false; }
                return parse_node(src, s, decoded, true, true);
            }
            if tok.kind == TokKind.Value {
                s.state = PState.BlockMapValue;
                return empty_scalar_event(tok.offset), true;
            }
            if tok.kind == TokKind.BlockEnd {
                sc_consume_token(s);
                s.state = pop_state(s);
                return Event { kind: EventKind.MapEnd, offset: tok.offset, .. }, true;
            }
            let _ = sc_fail_off(src, s, "expected mapping key or end of block mapping", tok.offset);
            return Event { .. }, false;
        },
        BlockMapValue => {
            let tok, ok = sc_peek_token(src, s, decoded);
            if !ok { return Event { .. }, false; }
            if tok.kind == TokKind.Value {
                sc_consume_token(s);
                let nxt, nok = sc_peek_token(src, s, decoded);
                if !nok { return Event { .. }, false; }
                // HOT PATH: bare scalar mapping value!
                if nxt.kind == TokKind.Scalar {
                    sc_consume_token(s);
                    s.state = PState.BlockMapKey;
                    return Event {
                        start:  nxt.start,
                        len:    nxt.len,
                        offset: nxt.offset,
                        kind:   EventKind.Scalar,
                        style:  nxt.style,
                        flags:  if nxt.in_decoded { EV_DECODED } else { 0 },
                        ..
                    }, true;
                }
                if nxt.kind == TokKind.Key || nxt.kind == TokKind.Value || nxt.kind == TokKind.BlockEnd {
                    s.state = PState.BlockMapKey;
                    return empty_scalar_event(nxt.offset), true;
                }
                if !push_state(s, PState.BlockMapKey) { return Event { .. }, false; }
                return parse_node(src, s, decoded, true, true);
            }
            s.state = PState.BlockMapKey;
            return empty_scalar_event(tok.offset), true;
        },
        BlockSeqFirstEntry, BlockSeqEntry => {
            let tok, ok = sc_peek_token(src, s, decoded);
            if !ok { return Event { .. }, false; }
            if tok.kind == TokKind.BlockEntry {
                sc_consume_token(s);
                let nxt, nok = sc_peek_token(src, s, decoded);
                if !nok { return Event { .. }, false; }
                if nxt.kind == TokKind.BlockEntry || nxt.kind == TokKind.BlockEnd {
                    s.state = PState.BlockSeqEntry;
                    return empty_scalar_event(nxt.offset), true;
                }
                if !push_state(s, PState.BlockSeqEntry) { return Event { .. }, false; }
                return parse_node(src, s, decoded, true, false);
            }
            if tok.kind == TokKind.BlockEnd {
                sc_consume_token(s);
                s.state = pop_state(s);
                return Event { kind: EventKind.SeqEnd, offset: tok.offset, .. }, true;
            }
            let _ = sc_fail_off(src, s, "expected '-' or end of block sequence", tok.offset);
            return Event { .. }, false;
        },
        IndentlessSeqEntry => {
            let tok, ok = sc_peek_token(src, s, decoded);
            if !ok { return Event { .. }, false; }
            if tok.kind == TokKind.BlockEntry {
                sc_consume_token(s);
                let nxt, nok = sc_peek_token(src, s, decoded);
                if !nok { return Event { .. }, false; }
                if nxt.kind == TokKind.BlockEntry || nxt.kind == TokKind.Key
                    || nxt.kind == TokKind.Value || nxt.kind == TokKind.BlockEnd {
                    s.state = PState.IndentlessSeqEntry;
                    return empty_scalar_event(nxt.offset), true;
                }
                if !push_state(s, PState.IndentlessSeqEntry) { return Event { .. }, false; }
                return parse_node(src, s, decoded, true, false);
            }
            s.state = pop_state(s);
            return Event { kind: EventKind.SeqEnd, offset: tok.offset, .. }, true;
        },
        StreamStart => {
            s.state = PState.ImplicitDocStart;
            return Event { kind: EventKind.StreamStart, offset: s.pos as! u32, .. }, true;
        },
        ImplicitDocStart, DocStart => {
            while true {
                let tok, ok = sc_peek_token(src, s, decoded);
                if !ok { return Event { .. }, false; }
                if tok.kind == TokKind.DocEnd {
                    sc_consume_token(s);
                    continue;
                }
                if tok.kind == TokKind.Eof {
                    s.state = PState.End;
                    return Event { kind: EventKind.StreamEnd, offset: tok.offset, .. }, true;
                }
                if tok.kind == TokKind.DocStart {
                    sc_consume_token(s);
                    if !push_state(s, PState.DocEnd) { return Event { .. }, false; }
                    s.state = PState.DocContent;
                    return Event { kind: EventKind.DocStart, offset: tok.offset, .. }, true;
                }
                if !push_state(s, PState.DocEnd) { return Event { .. }, false; }
                s.state = PState.BlockNode;
                return Event { kind: EventKind.DocStart, offset: tok.offset, .. }, true;
            }
            return Event { .. }, false;
        },
        DocContent => {
            let tok, ok = sc_peek_token(src, s, decoded);
            if !ok { return Event { .. }, false; }
            if tok.kind == TokKind.DocStart || tok.kind == TokKind.DocEnd || tok.kind == TokKind.Eof {
                s.state = pop_state(s);
                return empty_scalar_event(tok.offset), true;
            }
            return parse_node(src, s, decoded, true, false);
        },
        DocEnd => {
            let tok, ok = sc_peek_token(src, s, decoded);
            if !ok { return Event { .. }, false; }
            if tok.kind == TokKind.DocEnd {
                sc_consume_token(s);
            } else if tok.kind != TokKind.DocStart && tok.kind != TokKind.Eof {
                let _ = sc_fail_off(src, s, "unexpected content after document end", tok.offset);
                return Event { .. }, false;
            }
            s.state = PState.DocStart;
            return Event { kind: EventKind.DocEnd, offset: tok.offset, .. }, true;
        },
        BlockNode => {
            return parse_node(src, s, decoded, true, false);
        },
        BlockNodeOrIndentlessSeq => {
            return parse_node(src, s, decoded, true, true);
        },
        FlowNode => {
            return parse_node(src, s, decoded, false, false);
        },
        FlowSeqFirstEntry, FlowSeqEntry => {
            let is_first = s.state == PState.FlowSeqFirstEntry;
            let tok0, ok0 = sc_peek_token(src, s, decoded);
            if !ok0 { return Event { .. }, false; }
            if tok0.kind == TokKind.FlowSeqEnd {
                sc_consume_token(s);
                s.state = pop_state(s);
                return Event { kind: EventKind.SeqEnd, offset: tok0.offset, .. }, true;
            }
            if is_first && tok0.kind == TokKind.FlowEntry {
                let _ = sc_fail_off(src, s, "unexpected leading ',' in flow sequence", tok0.offset);
                return Event { .. }, false;
            }
            if !is_first {
                if tok0.kind != TokKind.FlowEntry {
                    let _ = sc_fail_off(src, s, "expected ',' or ']' in flow sequence", tok0.offset);
                    return Event { .. }, false;
                }
                sc_consume_token(s);
                let t2, ok2 = sc_peek_token(src, s, decoded);
                if !ok2 { return Event { .. }, false; }
                if t2.kind == TokKind.FlowSeqEnd {
                    sc_consume_token(s);
                    s.state = pop_state(s);
                    return Event { kind: EventKind.SeqEnd, offset: t2.offset, .. }, true;
                }
                if t2.kind == TokKind.FlowEntry {
                    let _ = sc_fail_off(src, s, "unexpected extra ',' in flow sequence", t2.offset);
                    return Event { .. }, false;
                }
            }
            let tok, ok = sc_peek_token(src, s, decoded);
            if !ok { return Event { .. }, false; }
            if tok.kind == TokKind.Key || tok.kind == TokKind.Value {
                s.state = PState.FlowSeqEntryMapKey;
                return Event { kind: EventKind.MapStart, flags: EV_FLOW, offset: tok.offset, .. }, true;
            }
            if !push_state(s, PState.FlowSeqEntry) { return Event { .. }, false; }
            return parse_node(src, s, decoded, false, false);
        },
        FlowSeqEntryMapKey => {
            let tok0, ok0 = sc_peek_token(src, s, decoded);
            if !ok0 { return Event { .. }, false; }
            if tok0.kind == TokKind.Value {
                s.state = PState.FlowSeqEntryMapValue;
                return empty_scalar_event(tok0.offset), true;
            }
            sc_consume_token(s); // consume Key
            let tok, ok = sc_peek_token(src, s, decoded);
            if !ok { return Event { .. }, false; }
            if tok.kind == TokKind.Value || tok.kind == TokKind.FlowEntry || tok.kind == TokKind.FlowSeqEnd {
                s.state = PState.FlowSeqEntryMapValue;
                return empty_scalar_event(tok.offset), true;
            }
            if !push_state(s, PState.FlowSeqEntryMapValue) { return Event { .. }, false; }
            return parse_node(src, s, decoded, false, false);
        },
        FlowSeqEntryMapValue => {
            let tok, ok = sc_peek_token(src, s, decoded);
            if !ok { return Event { .. }, false; }
            if tok.kind == TokKind.Value {
                sc_consume_token(s);
                let nxt, nok = sc_peek_token(src, s, decoded);
                if !nok { return Event { .. }, false; }
                if nxt.kind == TokKind.FlowEntry || nxt.kind == TokKind.FlowSeqEnd {
                    s.state = PState.FlowSeqEntryMapEnd;
                    return empty_scalar_event(nxt.offset), true;
                }
                if !push_state(s, PState.FlowSeqEntryMapEnd) { return Event { .. }, false; }
                return parse_node(src, s, decoded, false, false);
            }
            s.state = PState.FlowSeqEntryMapEnd;
            return empty_scalar_event(tok.offset), true;
        },
        FlowSeqEntryMapEnd => {
            let tok, ok = sc_peek_token(src, s, decoded);
            if !ok { return Event { .. }, false; }
            s.state = PState.FlowSeqEntry;
            return Event { kind: EventKind.MapEnd, offset: tok.offset, .. }, true;
        },
        FlowMapFirstKey, FlowMapKey => {
            let is_first = s.state == PState.FlowMapFirstKey;
            let tok0, ok0 = sc_peek_token(src, s, decoded);
            if !ok0 { return Event { .. }, false; }
            if tok0.kind == TokKind.FlowMapEnd {
                sc_consume_token(s);
                s.state = pop_state(s);
                return Event { kind: EventKind.MapEnd, offset: tok0.offset, .. }, true;
            }
            if is_first && tok0.kind == TokKind.FlowEntry {
                let _ = sc_fail_off(src, s, "unexpected leading ',' in flow mapping", tok0.offset);
                return Event { .. }, false;
            }
            if !is_first {
                if tok0.kind != TokKind.FlowEntry {
                    let _ = sc_fail_off(src, s, "expected ',' or '}' in flow mapping", tok0.offset);
                    return Event { .. }, false;
                }
                sc_consume_token(s);
                let t2, ok2 = sc_peek_token(src, s, decoded);
                if !ok2 { return Event { .. }, false; }
                if t2.kind == TokKind.FlowMapEnd {
                    sc_consume_token(s);
                    s.state = pop_state(s);
                    return Event { kind: EventKind.MapEnd, offset: t2.offset, .. }, true;
                }
                if t2.kind == TokKind.FlowEntry {
                    let _ = sc_fail_off(src, s, "unexpected extra ',' in flow mapping", t2.offset);
                    return Event { .. }, false;
                }
            }
            let tok, ok = sc_peek_token(src, s, decoded);
            if !ok { return Event { .. }, false; }
            if tok.kind == TokKind.Key {
                sc_consume_token(s);
                let nxt, nok = sc_peek_token(src, s, decoded);
                if !nok { return Event { .. }, false; }
                if nxt.kind == TokKind.Value || nxt.kind == TokKind.FlowEntry || nxt.kind == TokKind.FlowMapEnd {
                    s.state = PState.FlowMapValue;
                    return empty_scalar_event(nxt.offset), true;
                }
                if !push_state(s, PState.FlowMapValue) { return Event { .. }, false; }
                return parse_node(src, s, decoded, false, false);
            }
            if tok.kind == TokKind.Value {
                s.state = PState.FlowMapValue;
                return empty_scalar_event(tok.offset), true;
            }
            if !push_state(s, PState.FlowMapEmptyValue) { return Event { .. }, false; }
            return parse_node(src, s, decoded, false, false);
        },
        FlowMapValue => {
            let tok, ok = sc_peek_token(src, s, decoded);
            if !ok { return Event { .. }, false; }
            if tok.kind == TokKind.Value {
                sc_consume_token(s);
                let nxt, nok = sc_peek_token(src, s, decoded);
                if !nok { return Event { .. }, false; }
                if nxt.kind == TokKind.FlowEntry || nxt.kind == TokKind.FlowMapEnd {
                    s.state = PState.FlowMapKey;
                    return empty_scalar_event(nxt.offset), true;
                }
                if !push_state(s, PState.FlowMapKey) { return Event { .. }, false; }
                return parse_node(src, s, decoded, false, false);
            }
            s.state = PState.FlowMapKey;
            return empty_scalar_event(tok.offset), true;
        },
        FlowMapEmptyValue => {
            let tok, ok = sc_peek_token(src, s, decoded);
            if !ok { return Event { .. }, false; }
            s.state = PState.FlowMapKey;
            return empty_scalar_event(tok.offset), true;
        },
        End => {
            return Event { kind: EventKind.StreamEnd, offset: s.pos as! u32, .. }, true;
        },
    }
}

fn find_anchor(src: const u8[:], dec: const Decoder&, name: const u8[:]) -> i32 {
    var i = (dec.anchors.len as! i32) - 1;
    while i >= 0 {
        let a = dec.anchors[i];
        if src[a.name_start..a.name_start + a.name_len] == name {
            return i;
        }
        i -= 1;
    }
    return -1;
}

fn maybe_record_anchor(dec: Decoder&, ev: Event) {
    if ev.anchor_len > 0 {
        let aid = dec.anchors.len as! i32;
        dec.anchors.push(AnchorDef {
            name_start: ev.anchor_start,
            name_len:   ev.anchor_len,
            ev_off:     dec.anchor_events.len as! u32,
            ev_len:     0,
        });
        if dec.s.rec_stack.len < 32 {
            dec.s.rec_stack.push(RecordSlot { anchor_idx: aid, depth: 0 });
        }
    }
    if dec.s.rec_stack.len == 0 { return; }

    var rec_ev = ev;
    rec_ev.anchor_start = 0;
    rec_ev.anchor_len = 0;
    dec.anchor_events.push(rec_ev);

    let delta: i32 = if ev.kind == EventKind.SeqStart || ev.kind == EventKind.MapStart { 1 }
        else if ev.kind == EventKind.SeqEnd || ev.kind == EventKind.MapEnd { -1 }
        else { 0 };

    var i = dec.s.rec_stack.len;
    while i > 0 {
        i -= 1;
        dec.s.rec_stack[i].depth += delta;
        let aid = dec.s.rec_stack[i].anchor_idx;
        dec.anchors[aid].ev_len = (dec.anchor_events.len as! u32) - dec.anchors[aid].ev_off;
        if dec.s.rec_stack[i].depth <= 0 {
            let last = dec.s.rec_stack.len - 1;
            if i != last { dec.s.rec_stack[i] = dec.s.rec_stack[last]; }
            dec.s.rec_stack.pop();
        }
    }
}

// Slow path for `next_event` when document contains `&anchor` / `*alias` (keeps hot path tiny!).
fn next_event_anchored(src: const u8[:], dec: Decoder&) -> Event, bool {
    while true {
        if dec.s.replay_stk.len > 0 {
            let top = dec.s.replay_stk.len - 1;
            if dec.s.replay_stk[top].cur >= dec.s.replay_stk[top].end {
                dec.s.replay_stk.pop();
                continue;
            }
            if dec.s.replay_budget <= 0 {
                let _ = sc_fail(dec.s, "alias expansion exceeded safety budget (alias bomb)");
                return Event { .. }, false;
            }
            dec.s.replay_budget -= 1;
            let ev = dec.anchor_events[dec.s.replay_stk[top].cur];
            dec.s.replay_stk[top].cur += 1;
            if ev.kind == EventKind.Alias && dec.s.resolve_aliases {
                let aname = src[ev.start..ev.start + ev.len];
                let aid = find_anchor(src, dec, aname);
                if aid < 0 {
                    let _ = sc_fail_off(src, dec.s, "unknown alias", ev.offset);
                    return Event { .. }, false;
                }
                if dec.s.replay_stk.len >= 16 {
                    let _ = sc_fail_off(src, dec.s, "recursive or excessively nested alias", ev.offset);
                    return Event { .. }, false;
                }
                let ad = dec.anchors[aid];
                dec.s.replay_stk.push(ReplayFrame { cur: ad.ev_off, end: ad.ev_off + ad.ev_len });
                continue;
            }
            return ev, true;
        }

        let ev, ok = parse_raw_event(src, dec.s, dec.decoded);
        if !ok { return ev, false; }

        if ev.kind == EventKind.DocEnd {
            dec.anchors.clear();
            dec.anchor_events.clear();
            dec.s.rec_stack.clear();
            dec.s.has_anchors = false;
            return ev, true;
        }

        if ev.kind == EventKind.Alias && dec.s.resolve_aliases {
            if dec.s.rec_stack.len > 0 { maybe_record_anchor(dec, ev); }
            let aname = src[ev.start..ev.start + ev.len];
            let aid = find_anchor(src, dec, aname);
            if aid < 0 {
                let _ = sc_fail_off(src, dec.s, "unknown alias", ev.offset);
                return Event { .. }, false;
            }
            let ad = dec.anchors[aid];
            if ad.ev_len == 0 {
                let _ = sc_fail_off(src, dec.s, "self-referential alias inside its own anchor", ev.offset);
                return Event { .. }, false;
            }
            dec.s.replay_stk.push(ReplayFrame { cur: ad.ev_off, end: ad.ev_off + ad.ev_len });
            continue;
        }

        maybe_record_anchor(dec, ev);
        return ev, true;
    }
    return Event { .. }, false;
}

// Pull the next YAML 1.2 Event (O(1) fast path when document has no anchors!).
inline fn next_event(src: const u8[:], dec: Decoder&) -> Event, bool {
    if dec.s.has_peek {
        dec.s.has_peek = false;
        return dec.s.peek_ev, true;
    }
    if !dec.s.has_anchors {
        let ev, ok = parse_raw_event(src, dec.s, dec.decoded);
        if !ok { return ev, false; }
        // If scanner just encountered the very first `&anchor` or `*alias` on this event, handle it!
        if dec.s.has_anchors {
            if ev.kind == EventKind.Alias && dec.s.resolve_aliases {
                let _ = sc_fail_off(src, dec.s, "unknown alias", ev.offset);
                return Event { .. }, false;
            }
            maybe_record_anchor(dec, ev);
        }
        return ev, true;
    }
    return next_event_anchored(src, dec);
}

inline fn peek_event(src: const u8[:], dec: Decoder&) -> Event, bool {
    if !dec.s.has_peek {
        let ev, ok = next_event(src, dec);
        if !ok { return ev, false; }
        dec.s.peek_ev = ev;
        dec.s.has_peek = true;
    }
    return dec.s.peek_ev, true;
}

// Skip one complete YAML value (scalar, sequence, or mapping).
fn skip_value(src: const u8[:], dec: Decoder&) -> bool {
    let ev, ok = next_event(src, dec);
    if !ok { return false; }
    if ev.kind == EventKind.Scalar || ev.kind == EventKind.Alias {
        return true;
    }
    if ev.kind != EventKind.SeqStart && ev.kind != EventKind.MapStart {
        return false;
    }
    var depth: i32 = 1;
    while depth > 0 {
        let e, ok2 = next_event(src, dec);
        if !ok2 { return false; }
        if e.kind == EventKind.SeqStart || e.kind == EventKind.MapStart { depth += 1; }
        else if e.kind == EventKind.SeqEnd || e.kind == EventKind.MapEnd { depth -= 1; }
        else if e.kind == EventKind.StreamEnd || e.kind == EventKind.DocEnd { return false; }
    }
    return true;
}
