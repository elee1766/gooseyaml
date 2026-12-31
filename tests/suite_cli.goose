// CLI runner for the official yaml-test-suite (`test.event` + `in.json` verification).
import std;
import os;
import gooseyaml from "..";

fn push_escaped_val(out: u8[>..]&, s: const u8[:]) {
    for c in s {
        if c == '\\' { out.append("\\\\"); }
        else if c == '\n' { out.append("\\n"); }
        else if c == '\r' { out.append("\\r"); }
        else if c == '\t' { out.append("\\t"); }
        else if c == 0x08 { out.append("\\b"); }
        else if c == 0 { out.append("\\0"); }
        else { out.push(c); }
    }
}

fn style_char(st: yamltext::ScalarStyle) -> u8 {
    match st {
        Plain        => { return ':'; },
        SingleQuoted => { return '\''; },
        DoubleQuoted => { return '"'; },
        Literal      => { return '|'; },
        Folded       => { return '>'; },
    }
}

fn main() {
    let argv = args();
    if argv.len < 3 {
        write_stderr("usage: suite_cli [--events|--json] <file.yaml>\n");
        abort("bad args");
    }
    let mode = argv[1];
    let path = argv[2];
    var src: u8[>..] = [];
    if !read_file(path, src) {
        write_stderr("failed to read file\n");
        abort("read_file");
    }

    if mode == "--json" {
        var out: u8[>..] = [];
        var err = yaml::ok_error();
        if !yaml::yaml_to_json(src, out, err) {
            write_stderr("ERROR: ");
            write_stderr(err.message);
            write_stderr("\n");
            exit(1);
        }
        write_stdout(out);
        return;
    }

    // --events: emit yaml-test-suite event format (resolve_aliases=false to emit =ALI)
    var dec = yamltext::Decoder { .. };
    yamltext::init_decoder(dec, src, false);
    var out: u8[>..] = [];
    while true {
        let ev, ok = yamltext::next_event(src, dec);
        if !ok {
            write_stderr("ERROR: ");
            write_stderr(yamltext::dec_error(dec).message);
            write_stderr("\n");
            exit(1);
        }
        match ev.kind {
            StreamStart => { out.append("+STR\n"); },
            StreamEnd   => { out.append("-STR\n"); break; },
            DocStart    => { out.append("+DOC\n"); },
            DocEnd      => { out.append("-DOC\n"); },
            SeqStart    => {
                out.append("+SEQ");
                if ev.anchor_len > 0 { out.append(" &"); out.append(yamltext::event_anchor(src, ev)); }
                if ev.tag_len > 0 { out.append(" <"); out.append(yamltext::event_tag(src, dec, ev)); out.push('>'); }
                out.push('\n');
            },
            SeqEnd      => { out.append("-SEQ\n"); },
            MapStart    => {
                out.append("+MAP");
                if ev.anchor_len > 0 { out.append(" &"); out.append(yamltext::event_anchor(src, ev)); }
                if ev.tag_len > 0 { out.append(" <"); out.append(yamltext::event_tag(src, dec, ev)); out.push('>'); }
                out.push('\n');
            },
            MapEnd      => { out.append("-MAP\n"); },
            Alias       => {
                out.append("=ALI *");
                out.append(yamltext::event_text(src, dec, ev));
                out.push('\n');
            },
            Scalar      => {
                out.append("=VAL");
                if ev.anchor_len > 0 { out.append(" &"); out.append(yamltext::event_anchor(src, ev)); }
                if ev.tag_len > 0 { out.append(" <"); out.append(yamltext::event_tag(src, dec, ev)); out.push('>'); }
                out.push(' ');
                out.push(style_char(ev.style));
                push_escaped_val(out, yamltext::event_text(src, dec, ev));
                out.push('\n');
            },
            None => {},
        }
    }
    write_stdout(out);
}
