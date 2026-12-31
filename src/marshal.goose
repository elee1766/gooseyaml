// Zero-DOM semantic YAML 1.2 marshaling via Goose `const for` reflection over `yamltext::Encoder`.
namespace yaml;

import std;
import .token;
import .encoder;
import .options;
import .unmarshal;

inline fn is_zero_val(v: i64&) -> bool { v == 0 }
inline fn is_zero_val(v: i32&) -> bool { v == 0 }
inline fn is_zero_val(v: i16&) -> bool { v == 0 }
inline fn is_zero_val(v: i8&)  -> bool { v == 0 }
inline fn is_zero_val(v: u64&) -> bool { v == 0 }
inline fn is_zero_val(v: u32&) -> bool { v == 0 }
inline fn is_zero_val(v: u16&) -> bool { v == 0 }
inline fn is_zero_val(v: u8&)  -> bool { v == 0 }
inline fn is_zero_val(v: f64&) -> bool { v == 0.0 }
inline fn is_zero_val(v: f32&) -> bool { v == 0.0 }
inline fn is_zero_val(v: bool&) -> bool { !v }
inline fn is_zero_val(v: (const u8[:])&) -> bool { v.len == 0 }
inline fn is_zero_val(v: u8[>..]&) -> bool { v.len == 0 }
inline fn is_zero_val<T>(v: T&) -> bool {
    const for <C> in [8, 16, 24, 32, 48, 64, 128, 256] {
        const if same<T, u8[..C]> { return v.len == 0; }
    }
    let _ = v;
    return false;
}

// --- Primitive marshal_yaml_to overloads ---

fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: i64&, opts: const Options&) {
    let _ = opts;
    yamltext::write_int(enc, out, v);
}

fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: i32&, opts: const Options&) {
    let _ = opts;
    yamltext::write_int(enc, out, v);
}

fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: i16&, opts: const Options&) {
    let _ = opts;
    yamltext::write_int(enc, out, v);
}

fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: i8&, opts: const Options&) {
    let _ = opts;
    yamltext::write_int(enc, out, v);
}

fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: u64&, opts: const Options&) {
    let _ = opts;
    yamltext::write_uint(enc, out, v);
}

fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: u32&, opts: const Options&) {
    let _ = opts;
    yamltext::write_uint(enc, out, v);
}

fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: u16&, opts: const Options&) {
    let _ = opts;
    yamltext::write_uint(enc, out, v);
}

fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: u8&, opts: const Options&) {
    let _ = opts;
    yamltext::write_uint(enc, out, v);
}

fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: f64&, opts: const Options&) {
    let _ = opts;
    yamltext::write_float(enc, out, v);
}

fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: f32&, opts: const Options&) {
    let _ = opts;
    yamltext::write_float(enc, out, v);
}

fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: bool&, opts: const Options&) {
    let _ = opts;
    yamltext::write_bool(enc, out, v);
}

fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: (const u8[:])&, opts: const Options&) {
    let _ = opts;
    yamltext::write_string(enc, out, v);
}

fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: u8[>..]&, opts: const Options&) {
    let _ = opts;
    yamltext::write_string(enc, out, v);
}

fn marshal_nullable<T>(enc: yamltext::Encoder&, out: u8[>..]&, v: Nullable<T>&, opts: const Options&) {
    if !v.present {
        yamltext::write_null(enc, out);
        return;
    }
    marshal_yaml_to(enc, out, v.value, opts);
}

fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: Nullable<i64>&, opts: const Options&) { marshal_nullable(enc, out, v, opts); }
fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: Nullable<i32>&, opts: const Options&) { marshal_nullable(enc, out, v, opts); }
fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: Nullable<u64>&, opts: const Options&) { marshal_nullable(enc, out, v, opts); }
fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: Nullable<f64>&, opts: const Options&) { marshal_nullable(enc, out, v, opts); }
fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: Nullable<bool>&, opts: const Options&) { marshal_nullable(enc, out, v, opts); }

fn marshal_array<T>(enc: yamltext::Encoder&, out: u8[>..]&, v: T[>..]&, opts: const Options&) {
    yamltext::write_seq_start(enc, out, opts.flow);
    for i in v.len {
        marshal_yaml_to(enc, out, v[i], opts);
    }
    yamltext::write_seq_end(enc, out);
}

fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: i64[>..]&, opts: const Options&) { marshal_array(enc, out, v, opts); }
fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: i32[>..]&, opts: const Options&) { marshal_array(enc, out, v, opts); }
fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: u64[>..]&, opts: const Options&) { marshal_array(enc, out, v, opts); }
fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: u32[>..]&, opts: const Options&) { marshal_array(enc, out, v, opts); }
fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: f64[>..]&, opts: const Options&) { marshal_array(enc, out, v, opts); }
fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: f32[>..]&, opts: const Options&) { marshal_array(enc, out, v, opts); }
fn marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: bool[>..]&, opts: const Options&) { marshal_array(enc, out, v, opts); }

// Enum helper: wire any unit enum with a 1-line `yaml::marshal_yaml_to` overload (matching `goosejson`).
fn marshal_enum<E>(enc: yamltext::Encoder&, out: u8[>..]&, v: E&, opts: const Options&) {
    let _ = opts;
    match v {
        const for <VN, V> in variants<E> {
            V => { yamltext::write_string(enc, out, VN); return; },
        },
    }
    yamltext::write_null(enc, out);
}

// Generic struct and fixed-cap string `u8[..C]` overload.
fn marshal_yaml_to<T>(enc: yamltext::Encoder&, out: u8[>..]&, v: T&, opts: const Options&) {
    const for <C> in [8, 16, 24, 32, 48, 64, 128, 256] {
        const if same<T, u8[..C]> {
            yamltext::write_string(enc, out, v);
            return;
        }
        const if same<T, u8[..C][>..]> {
            marshal_array(enc, out, v, opts);
            return;
        }
    }

    yamltext::write_map_start(enc, out, opts.flow);
    const for <N, A, U> in fields<T> {
        let wire = field_name(v, N);
        if wire.len > 0 {
            if !opts.omit_zero_struct_fields || !is_zero_val(v.A) {
                yamltext::write_key(enc, out, wire);
                marshal_yaml_to(enc, out, v.A, opts);
            }
        }
    }
    yamltext::write_map_end(enc, out);
}

fn marshal_with<T>(v: T&, out: u8[>..]&, opts: const Options&) {
    var enc = yamltext::Encoder { .. };
    yamltext::init_encoder(enc, opts.indent, opts.flow);
    marshal_yaml_to(enc, out, v, opts);
    if out.len > 0 && out[out.len - 1] != '\n' { out.push('\n'); }
}

fn marshal<T>(v: T&, out: u8[>..]&) {
    let opts = Options { .. };
    marshal_with(v, out, opts);
}

fn marshal_flow<T>(v: T&, out: u8[>..]&) {
    let opts = Options { flow: true, .. };
    marshal_with(v, out, opts);
}
