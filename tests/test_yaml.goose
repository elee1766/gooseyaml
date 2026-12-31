// Comprehensive YAML 1.2 test suite for gooseyaml.
import std;
import gooseyaml from "..";

enum LogLevel { Debug, Info, Warn, Error }

fn yaml::unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: LogLevel&, opts: const yaml::Options&, err: yaml::Error&) -> bool {
    yaml::unmarshal_enum(src, dec, out, opts, err)
}

fn yaml::marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: LogLevel&, opts: const yaml::Options&) {
    yaml::marshal_enum(enc, out, v, opts);
}

struct DbConfig {
    host:     u8[..64] = "",
    port:     i32      = 5432,
    tls:      bool     = false,
    pool_max: u32      = 16,
}

root struct AppConfig {
    name:     u8[>..]               = [],
    version:  f64                   = 0.0,
    debug:    bool                  = false,
    level:    LogLevel              = LogLevel.Info,
    tags:     u8[..32][>..]         = [],
    ports:    i32[>..]              = [],
    note:     yaml::Nullable<i64>   = yaml::Nullable<i64> { value: 0, .. },
    db:       DbConfig              = DbConfig { .. },
}

struct ServiceCfg {
    host:    u8[..64] = "",
    port:    i32      = 0,
    retries: i32      = 0,
    timeout: f64      = 0.0,
}

struct DeployDoc {
    api_version: u8[..32] = "",
    kind:        u8[..32] = "",
    name:        u8[..64] = "",
    replicas:    i32      = 1,
    port:        i32      = 80,
    enabled:     bool     = true,
    ratio:       f64      = 0.5,
}

fn test_core_schema() {
    assert(yamltext::is_core_null(""));
    assert(yamltext::is_core_null("~"));
    assert(yamltext::is_core_null("null"));
    assert(yamltext::is_core_null("Null"));
    assert(yamltext::is_core_null("NULL"));
    assert(!yamltext::is_core_null("nil"));

    let b1, ok1 = yamltext::parse_core_bool("true");
    assert(ok1 && b1);
    let b2, ok2 = yamltext::parse_core_bool("False");
    assert(ok2 && !b2);
    // Strict YAML 1.2 Core Schema rejects YAML 1.1 yes/no/on/off!
    let _, ok_yes = yamltext::parse_core_bool("yes");
    let _, ok_off = yamltext::parse_core_bool("off");
    assert(!ok_yes && !ok_off);

    let i1, iok1 = yamltext::parse_core_i64("-42");
    assert(iok1 && i1 == -42);
    let i2, iok2 = yamltext::parse_core_i64("0xFF");
    assert(iok2 && i2 == 255);
    let i3, iok3 = yamltext::parse_core_i64("0o755");
    assert(iok3 && i3 == 493);
    // Strict YAML 1.2: leading zero "017" is decimal 17, NOT octal 15!
    let i4, iok4 = yamltext::parse_core_i64("017");
    assert(iok4 && i4 == 17);

    let f1, fok1 = yamltext::parse_core_f64("3.14159");
    assert(fok1 && f1 > 3.14 && f1 < 3.15);
    let f2, fok2 = yamltext::parse_core_f64(".inf");
    assert(fok2 && f2 > 1e300);
    let f3, fok3 = yamltext::parse_core_f64("-.Inf");
    assert(fok3 && f3 < -1e300);
    let f4, fok4 = yamltext::parse_core_f64(".nan");
    assert(fok4 && f4 != f4);
    print("  [ok] strict YAML 1.2 Core Schema\n");
}

fn test_struct_unmarshal_and_roundtrip() {
    let src = """
# Application configuration
name: "goose-service"
version: 2.5
debug: true
level: Warn
tags:
  - prod
  - "us-east-1"
  - 'high:prio'
ports: [8080, 8443, 0x2328]
note: 99
db:
  host: db.internal
  port: 5433
  tls: True
  pool_max: 64
""";
    var cfg = AppConfig { .. };
    let opts = yaml::Options { .. };
    var err = yaml::ok_error();
    assert(yaml::unmarshal_with(src, cfg, opts, err));
    assert(cfg.name == "goose-service");
    assert(cfg.version > 2.49 && cfg.version < 2.51);
    assert(cfg.debug);
    assert(cfg.level == LogLevel.Warn);
    assert(cfg.tags.len == 3 && cfg.tags[0] == "prod" && cfg.tags[1] == "us-east-1" && cfg.tags[2] == "high:prio");
    assert(cfg.ports.len == 3 && cfg.ports[0] == 8080 && cfg.ports[1] == 8443 && cfg.ports[2] == 9000);
    assert(cfg.note.present && cfg.note.value == 99);
    assert(cfg.db.host == "db.internal" && cfg.db.port == 5433 && cfg.db.tls && cfg.db.pool_max == 64);

    // Round-trip marshal (block) -> unmarshal
    var out: u8[>..] = [];
    yaml::marshal(cfg, out);
    var cfg2 = AppConfig { .. };
    assert(yaml::unmarshal(out, cfg2));
    assert(cfg2.name == cfg.name && cfg2.level == cfg.level && cfg2.db.port == cfg.db.port);
    assert(cfg2.tags.len == 3 && cfg2.tags[2] == "high:prio");
    assert(cfg2.ports.len == 3 && cfg2.ports[2] == 9000);

    // Round-trip marshal (flow) -> unmarshal
    var fout: u8[>..] = [];
    yaml::marshal_flow(cfg, fout);
    var cfg3 = AppConfig { .. };
    assert(yaml::unmarshal(fout, cfg3));
    assert(cfg3.name == cfg.name && cfg3.db.host == "db.internal" && cfg3.note.present && cfg3.note.value == 99);
    print("  [ok] zero-DOM const-for struct unmarshal + block/flow marshal round-trip\n");
}

root struct BlockStrings {
    lit_clip:  u8[>..] = [],
    lit_strip: u8[>..] = [],
    lit_keep:  u8[>..] = [],
    folded:    u8[>..] = [],
    escaped:   u8[>..] = [],
    single_q:  u8[>..] = [],
}

fn test_block_and_quoted_scalars() {
    let src = """
lit_clip: |
  line 1
  line 2
lit_strip: |-
  no trailing
  newline
lit_keep: |+
  keep two

folded: >
  hello
  world

  paragraph two
escaped: "tab:\there\nquote:\"ok\" utf:\u0041\U00000042"
single_q: 'it''s fine'
""";
    var bs = BlockStrings { .. };
    let opts = yaml::Options { .. };
    var err = yaml::ok_error();
    assert(yaml::unmarshal_with(src, bs, opts, err));
    assert(bs.lit_clip == "line 1\nline 2\n");
    assert(bs.lit_strip == "no trailing\nnewline");
    assert(bs.lit_keep == "keep two\n\n");
    assert(bs.folded == "hello world\nparagraph two\n");
    assert(bs.escaped == "tab:\there\nquote:\"ok\" utf:AB");
    assert(bs.single_q == "it's fine");

    // Round-trip multiline string through literal block marshaling
    var out: u8[>..] = [];
    yaml::marshal(bs, out);
    var bs2 = BlockStrings { .. };
    assert(yaml::unmarshal(out, bs2));
    assert(bs2.lit_clip == bs.lit_clip);
    assert(bs2.lit_strip == bs.lit_strip);
    assert(bs2.escaped == bs.escaped);
    assert(bs2.single_q == bs.single_q);
    print("  [ok] literal |, strip |-, keep |+, folded >, escapes, and single-quoted scalars\n");
}

struct ClusterCfg {
    defaults: ServiceCfg = ServiceCfg { .. },
    api:      ServiceCfg = ServiceCfg { .. },
    worker:   ServiceCfg = ServiceCfg { .. },
}

fn test_anchors_aliases_and_merge() {
    let src = """
defaults: &base
  host: 10.0.0.1
  port: 8000
  retries: 3
  timeout: 1.5
api:
  <<: *base
  port: 8080
worker:
  host: 10.0.0.2
  <<: [*base]
""";
    var cc = ClusterCfg { .. };
    let opts = yaml::Options { .. };
    var err = yaml::ok_error();
    assert(yaml::unmarshal_with(src, cc, opts, err));
    assert(cc.api.host == "10.0.0.1" && cc.api.port == 8080 && cc.api.retries == 3);
    assert(cc.worker.host == "10.0.0.2" && cc.worker.port == 8000 && cc.worker.retries == 3);

    // Billion-laughs / alias-bomb defense
    let bomb = """
a: &a ["x", "x", "x", "x", "x", "x", "x", "x", "x", "x"]
b: &b [*a, *a, *a, *a, *a, *a, *a, *a, *a, *a]
c: &c [*b, *b, *b, *b, *b, *b, *b, *b, *b, *b]
d: &d [*c, *c, *c, *c, *c, *c, *c, *c, *c, *c]
e: &e [*d, *d, *d, *d, *d, *d, *d, *d, *d, *d]
f: &f [*e, *e, *e, *e, *e, *e, *e, *e, *e, *e]
g: [*f, *f, *f, *f, *f, *f, *f, *f, *f, *f]
""";
    var dec = yamltext::Decoder { .. };
    yamltext::init_decoder(dec, bomb, true);
    var failed = false;
    while true {
        let ev, ok = yamltext::next_event(bomb, dec);
        if !ok { failed = true; break; }
        if ev.kind == yamltext::EventKind.StreamEnd { break; }
    }
    assert(failed);
    print("  [ok] &anchor, *alias, <<: merge keys, and billion-laughs protection\n");
}

fn test_dom_and_yaml_to_json() {
    let src = """
title: "Hello"
count: 42
active: true
empty: ~
nested:
  items: [1, 2, 3]
  str_num: !!str 123
""";
    var doc = yaml::YamlDoc { .. };
    var err = yaml::ok_error();
    assert(yaml::parse_dom(src, doc, err));
    assert(doc.roots.len == 1);
    let cnt = yaml::dom_get(doc, doc.roots[0], "count");
    assert(cnt);
    if cnt {
        match cnt {
            Int &v => { assert(v.v == 42); },
            _ => { assert(false); },
        }
    }

    var js: u8[>..] = [];
    assert(yaml::yaml_to_json(src, js, err));
    assert(js == "{\"title\":\"Hello\",\"count\":42,\"active\":true,\"empty\":null,\"nested\":{\"items\":[1,2,3],\"str_num\":\"123\"}}");
    print("  [ok] flat-arena YamlDoc DOM + zero-DOM yaml_to_json\n");
}

fn test_multidoc_and_parallel_stream() {
    // Generate a 200-document Kubernetes-style YAML stream
    var stream: u8[>..] = [];
    for i in 200 {
        stream.append("---\n");
        stream.append("api_version: apps/v1\n");
        stream.append("kind: Deployment\n");
        stream.append("name: svc-"); yamltext::append_i64(stream, i); stream.push('\n');
        stream.append("replicas: "); yamltext::append_i64(stream, (i % 7) + 1); stream.push('\n');
        stream.append("port: "); yamltext::append_i64(stream, 8000 + i); stream.push('\n');
        stream.append("enabled: "); stream.append(if i % 2 == 0 { "true\n" } else { "false\n" });
        stream.append("ratio: 0.75\n");
    }

    var seq_docs: DeployDoc[>..] = [];
    assert(yaml::unmarshal_stream(stream, seq_docs));
    assert(seq_docs.len == 200);

    var par_docs: DeployDoc[>..] = [];
    assert(yaml::unmarshal_stream_par(stream, par_docs));
    assert(par_docs.len == 200);

    for i in 200 {
        assert(par_docs[i].api_version == "apps/v1");
        assert(par_docs[i].kind == "Deployment");
        assert(par_docs[i].name == seq_docs[i].name);
        assert(par_docs[i].replicas == (i % 7) + 1);
        assert(par_docs[i].port == 8000 + i);
        assert(par_docs[i].enabled == (i % 2 == 0));
    }

    // Round-trip marshal_stream -> unmarshal_stream_par
    var re_encoded: u8[>..] = [];
    yaml::marshal_stream(par_docs, re_encoded);
    var par_docs2: DeployDoc[>..] = [];
    assert(yaml::unmarshal_stream_par(re_encoded, par_docs2));
    assert(par_docs2.len == 200 && par_docs2[199].port == 8199);

    print("  [ok] 200-doc multi-document stream (sequential + par for parallel + marshal_stream)\n");
}

fn test_syntax_errors() {
    var cfg = AppConfig { .. };
    let opts = yaml::Options { reject_unknown_names: true, .. };
    var err = yaml::ok_error();
    assert(!yaml::unmarshal_with("name: ok\nunknown_field: 1\n", cfg, opts, err));
    assert(!err.ok && err.line == 2);

    var err2 = yaml::ok_error();
    assert(!yaml::unmarshal_with("name: \"unterminated\n", cfg, opts, err2));
    assert(!err2.ok);

    var err3 = yaml::ok_error();
    assert(!yaml::unmarshal_with("name: a\nname: b\n", cfg, opts, err3));
    assert(!err3.ok && err3.line == 2);

    print("  [ok] error reporting (unknown field, unterminated string, duplicate key with line/col)\n");
}

fn test_yaml12_edge_cases() {
    var err = yaml::ok_error();
    var js: u8[>..] = [];

    // 1. Directives + indentless sequence + nested sequence + empty flow collections + trailing commas
    let y1 = "%YAML 1.2\n---\nitems:\n- 1\n- 2\nnested:\n  - - a\n    - b\nempty_s: []\nempty_m: {}\nflow_tr: [1, 2,]\nflow_map_in_seq: [k: v]\n";
    js.clear();
    assert(yaml::yaml_to_json(y1, js, err));
    assert(js == "{\"items\":[1,2],\"nested\":[[\"a\",\"b\"]],\"empty_s\":[],\"empty_m\":{},\"flow_tr\":[1,2],\"flow_map_in_seq\":[{\"k\":\"v\"}]}");

    // 2. Explicit key `?` + implicit null value + CRLF line endings + UTF-8 BOM
    let y2 = "\xEF\xBB\xBF? explicit_key\r\n: 7\r\nnull_val:\r\nnext: ok\r\n";
    js.clear();
    assert(yaml::yaml_to_json(y2, js, err));
    assert(js == "{\"explicit_key\":7,\"null_val\":null,\"next\":\"ok\"}");

    // 3. Explicit block indent indicator `|2` preserving leading spaces + UTF-16 surrogate pair
    let y3 = "code: |2\n    indented\n  base\nemoji: \"\\uD83D\\uDE00\"\nplain_multi:\n  hello\n  world\n";
    js.clear();
    assert(yaml::yaml_to_json(y3, js, err));
    assert(js == "{\"code\":\"  indented\\nbase\\n\",\"emoji\":\"\xF0\x9F\x98\x80\",\"plain_multi\":\"hello world\"}");

    // 4. Document `...` marker followed by second document
    let y4 = "---\na: 1\n...\n---\nb: 2\n...\n";
    var doc = yaml::YamlDoc { .. };
    assert(yaml::parse_dom(y4, doc, err));
    assert(doc.roots.len == 2);

    print("  [ok] YAML 1.2 edge cases (directives, indentless seq, ?, BOM/CRLF, |2, surrogates, multi-doc ...)\n");
}

fn main() {
    print("Running gooseyaml tests...\n");
    test_core_schema();
    test_struct_unmarshal_and_roundtrip();
    test_block_and_quoted_scalars();
    test_anchors_aliases_and_merge();
    test_dom_and_yaml_to_json();
    test_yaml12_edge_cases();
    test_multidoc_and_parallel_stream();
    test_syntax_errors();
    print("ALL GOOSEYAML TESTS PASSED!\n");
}
