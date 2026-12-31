// gooseyaml: Fast, idiomatic Goose YAML 1.2 library
// - `yamltext`: SIMD-accelerated streaming YAML 1.2 pull-event Decoder & Encoder
// - `yaml`: Zero-DOM `const for` struct unmarshal/marshal, flat-arena DOM, YAML->JSON, and `par for` multi-doc streams
import .src.token;
import .src.simd_scan;
import .src.schema;
import .src.scanner;
import .src.decoder;
import .src.encoder;
import .src.options;
import .src.unmarshal;
import .src.marshal;
import .src.dom;
import .src.stream;