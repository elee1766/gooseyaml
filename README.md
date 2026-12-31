# gooseyaml

A fast, zero-dependency, idiomatic [Goose](https://aardappel.github.io/goose/) **YAML 1.2** library modeled on `goosejson` (`jsontext` + `json`):

- **Zero-DOM streaming `yamltext` layer**: Stateful `libyaml`-architecture YAML 1.2 scanner & pull-event `Decoder` + `Encoder` with `simd for` 32-byte structural/whitespace/scalar scanning and zero-copy scalar spans.
- **Zero-boilerplate `const for` struct `marshal` / `unmarshal`**: Decode and encode arbitrary Goose structs, nested structs, `Nullable<T>`, `T[>..]`, fixed-cap `u8[..C]` strings, and unit enums straight from/to the pull stream with no intermediate DOM.
- **Strict YAML 1.2 Core Schema**: `null`/`~`/`Null`/`NULL`, `true`/`false` (rejecting YAML 1.1 `yes`/`off`), decimal / `0x` hex / `0o` octal (`017` is decimal `17`), floats including `.inf`, `-.inf`, `.nan`.
- **Full YAML 1.2 constructs**: Block & flow sequences/mappings, all 5 scalar styles (plain, `'single'`, `"double"` with full `\u`/`\U`/surrogate escapes, literal `|` and folded `>` block scalars with `-`/`+` chomping & explicit indent indicators), `&anchor` / `*alias` transparent streaming replay with alias-bomb protection, `<<` merge keys (`<<: *base` and `<<: [*a, *b]`), directives (`%YAML`, `%TAG`), document markers (`---`, `...`), explicit keys (`?`), UTF-8 BOM, CRLF, and line/column syntax errors.
- **Optional flat-arena DOM & YAML -> JSON**: `YamlDoc` (`YamlVal..[>..]` with 4-byte `&<u32>` links) and zero-DOM streaming `yaml::yaml_to_json`.
- **Multi-document streams & `par for` parallelism**: `yaml::unmarshal_stream`, `yaml::marshal_stream`, and `yaml::unmarshal_stream_par` (SIMD `---` document sharding + `par for` multi-core decoding, transparently falling back to the full YAML 1.2 `Decoder` for complex documents).

## Usage

```goose
import gooseyaml from "github.com/elee1766/gooseyaml@master";

struct DbConfig {
    host: u8[..64] = "",
    port: i32      = 5432,
    tls:  bool     = false,
}

root struct AppConfig {
    name:  u8[>..]  = [],
    ports: i32[>..] = [],
    db:    DbConfig = DbConfig { .. },
}

fn main() {
    let src = "name: api\nports: [8080, 8443]\ndb:\n  host: db.local\n  tls: true\n";
    var cfg = AppConfig { .. };
    assert(yaml::unmarshal(src, cfg));

    var out: u8[>..] = [];
    yaml::marshal(cfg, out);
}
```

Multi-document parallel stream decoding (`par for`):

```goose
var docs: DeployDoc[>..] = [];
assert(yaml::unmarshal_stream_par(k8s_manifest_bytes, docs));
```

## Run Tests & Benchmarks

```zsh
./test.sh

# Official YAML 1.2 yaml-test-suite (https://github.com/yaml/yaml-test-suite, data branch)
goose build tests/suite_cli.goose
python3 tests/run_yaml_test_suite.py /path/to/yaml-test-suite

# Benchmark vs C libyaml 0.2.5
goose build bench/bench_goose.goose
cc -O3 bench/bench_libyaml.c -lyaml -o bench/bench_libyaml
./bench/bench_goose
./bench/bench_libyaml
```

## YAML 1.2 Compliance (`yaml-test-suite`)

Measured against the official [YAML Test Suite](https://github.com/yaml/yaml-test-suite) (`data` branch, 402 cases: 308 valid + 94 error):

| Metric | `gooseyaml` | C `libyaml 0.2.5` |
|---|---:|---:|
| Valid documents parsed | **308 / 308 (100.0%)** | 257 / 308 (83.4%) |
| Valid event streams exact (`test.event`) | **308 / 308 (100.0%)** | 252 / 308 (81.8%) |
| Single-doc JSON equality (`in.json`) | **256 / 256 (100.0%)** | — |
| Invalid inputs rejected (`error`) | **94 / 94 (100.0%)** | 78 / 94 (83.0%) |
| **Overall pass/reject** | **402 / 402 (100.0%)** | **335 / 402 (83.3%)** |

## Benchmark vs C `libyaml 0.2.5` (`gcc -O3`)

Measured in-process on Linux (average of 15 iterations, excluding process startup and file I/O):

| Workload | Implementation | Time / iter | Throughput | Notes |
|---|---|---:|---:|---|
| Single-doc event scan (278 KB, 32,009 events) | **`gooseyaml` (`yamltext::Decoder`)** | **0.87 ms** | **305.3 MB/s** | **4.02× vs `libyaml`** |
| Single-doc event scan (278 KB, 32,009 events) | C `libyaml 0.2.5` (`gcc -O3`) | 3.50 ms | 76.0 MB/s | exact event parity |
| Single-doc zero-DOM struct unmarshal (2,000 structs) | **`gooseyaml` (`yaml::unmarshal`)** | **1.02 ms** | **261.3 MB/s** | **3.44× vs `libyaml` scan** |
| Single-doc struct marshal (2,000 structs) | **`gooseyaml` (`yaml::marshal`)** | **0.47 ms** | **564.5 MB/s** | 2-space block YAML |
| Multi-doc event scan (464 KB, 4,000 docs, 72,002 events) | **`gooseyaml` (`yamltext::Decoder`)** | **1.32 ms** | **335.5 MB/s** | **5.16× vs `libyaml`** |
| Multi-doc event scan (464 KB, 4,000 docs, 72,002 events) | C `libyaml 0.2.5` (`gcc -O3`) | 6.81 ms | 65.0 MB/s | exact event parity |
| Multi-doc sequential struct unmarshal (4,000 docs) | **`gooseyaml` (`yaml::unmarshal_stream`)** | **1.91 ms** | **231.1 MB/s** | **3.56× vs `libyaml` scan** |
| Multi-doc parallel struct unmarshal (4,000 docs) | **`gooseyaml` (`yaml::unmarshal_stream_par`)** | **0.64 ms** | **691.7 MB/s** | **10.65× vs `libyaml` scan** |
