// In-process benchmark for gooseyaml (excludes startup and file I/O):
//   1. Single-doc large YAML (2,000 service entries): streaming event scan, zero-DOM struct unmarshal, marshal
//   2. Multi-doc K8s-style YAML stream (4,000 documents): sequential vs `par for` parallel unmarshal
import std;
import os;
import gooseyaml from "..";

struct ServiceEntry {
    name:     u8[..32] = "",
    region:   u8[..16] = "",
    host:     u8[..64] = "",
    port:     i32      = 0,
    replicas: i32      = 0,
    tls:      bool     = false,
    weight:   f64      = 0.0,
}

root struct ServiceList {
    services: ServiceEntry[>..] = [],
}

fn yaml::unmarshal_yaml_from(src: const u8[:], dec: yamltext::Decoder&, out: ServiceEntry[>..]&, opts: const yaml::Options&, err: yaml::Error&) -> bool {
    yaml::unmarshal_array(src, dec, out, opts, err)
}

fn yaml::marshal_yaml_to(enc: yamltext::Encoder&, out: u8[>..]&, v: ServiceEntry[>..]&, opts: const yaml::Options&) {
    yaml::marshal_array(enc, out, v, opts);
}

fn build_single_doc(count: i32, out: u8[>..]&) {
    out.append("services:\n");
    for i in count {
        out.append("  - name: service-"); yamltext::append_i64(out, i); out.push('\n');
        out.append("    region: us-east-1\n");
        out.append("    host: svc-"); yamltext::append_i64(out, i); out.append(".prod.internal\n");
        out.append("    port: "); yamltext::append_i64(out, 8000 + (i % 1000)); out.push('\n');
        out.append("    replicas: "); yamltext::append_i64(out, (i % 8) + 1); out.push('\n');
        out.append("    tls: "); out.append(if i % 2 == 0 { "true\n" } else { "false\n" });
        out.append("    weight: 1.25\n");
    }
}

fn build_multi_doc(count: i32, out: u8[>..]&) {
    for i in count {
        out.append("---\n");
        out.append("name: service-"); yamltext::append_i64(out, i); out.push('\n');
        out.append("region: us-east-1\n");
        out.append("host: svc-"); yamltext::append_i64(out, i); out.append(".prod.internal\n");
        out.append("port: "); yamltext::append_i64(out, 8000 + (i % 1000)); out.push('\n');
        out.append("replicas: "); yamltext::append_i64(out, (i % 8) + 1); out.push('\n');
        out.append("tls: "); out.append(if i % 2 == 0 { "true\n" } else { "false\n" });
        out.append("weight: 1.25\n");
    }
}

fn count_events(src: const u8[:]) -> i64 {
    var dec = yamltext::Decoder { .. };
    yamltext::init_decoder(dec, src, false);
    var cnt: i64 = 0;
    while true {
        let ev, ok = yamltext::next_event(src, dec);
        assert(ok);
        cnt += 1;
        if ev.kind == yamltext::EventKind.StreamEnd { break; }
    }
    return cnt;
}

fn main() {
    var single_src: u8[>..] = [];
    build_single_doc(2000, single_src);
    let _ = write_file("/tmp/gy_bench_single.yaml", single_src);

    var multi_src: u8[>..] = [];
    build_multi_doc(4000, multi_src);
    let _ = write_file("/tmp/gy_bench_multi.yaml", multi_src);

    print("Single-doc payload: ", single_src.len, " bytes (2000 entries)\n");
    print("Multi-doc payload:  ", multi_src.len, " bytes (4000 docs)\n");

    let iters = 15;

    // 1. Streaming event scan (apples-to-apples with libyaml yaml_parser_parse)
    let ev0 = count_events(single_src);
    let t0 = clock_ns();
    var ev_sum: i64 = 0;
    for _ in iters { ev_sum += count_events(single_src); }
    let dt_scan = (clock_ns() - t0) / 1000000.0 / iters;
    let mbps_scan = (single_src.len / (1024.0 * 1024.0)) / (dt_scan / 1000.0);
    print("gooseyaml event-scan (single): ", dt_scan, " ms/iter (", mbps_scan, " MB/s, events=", ev0, ")\n");

    // 2. Zero-DOM const-for struct unmarshal (single-doc)
    var sl = ServiceList { .. };
    assert(yaml::unmarshal(single_src, sl) && sl.services.len == 2000);
    let t1 = clock_ns();
    for _ in iters {
        assert(yaml::unmarshal(single_src, sl));
    }
    let dt_unm = (clock_ns() - t1) / 1000000.0 / iters;
    let mbps_unm = (single_src.len / (1024.0 * 1024.0)) / (dt_unm / 1000.0);
    print("gooseyaml unmarshal  (single): ", dt_unm, " ms/iter (", mbps_unm, " MB/s)\n");

    // 3. Marshal (single-doc)
    var mout: u8[>..] = [];
    yaml::marshal(sl, mout);
    let t2 = clock_ns();
    for _ in iters {
        mout.clear();
        yaml::marshal(sl, mout);
    }
    let dt_mar = (clock_ns() - t2) / 1000000.0 / iters;
    let mbps_mar = (mout.len / (1024.0 * 1024.0)) / (dt_mar / 1000.0);
    print("gooseyaml marshal    (single): ", dt_mar, " ms/iter (", mbps_mar, " MB/s, out=", mout.len, " B)\n");

    // 4. Multi-doc sequential event scan
    let mev0 = count_events(multi_src);
    let t3 = clock_ns();
    for _ in iters { ev_sum += count_events(multi_src); }
    let dt_mscan = (clock_ns() - t3) / 1000000.0 / iters;
    let mbps_mscan = (multi_src.len / (1024.0 * 1024.0)) / (dt_mscan / 1000.0);
    print("gooseyaml event-scan (multi):  ", dt_mscan, " ms/iter (", mbps_mscan, " MB/s, events=", mev0, ")\n");

    // 5. Multi-doc sequential struct unmarshal
    var docs: ServiceEntry[>..] = [];
    assert(yaml::unmarshal_stream(multi_src, docs) && docs.len == 4000);
    let t4 = clock_ns();
    for _ in iters {
        assert(yaml::unmarshal_stream(multi_src, docs));
    }
    let dt_mseq = (clock_ns() - t4) / 1000000.0 / iters;
    let mbps_mseq = (multi_src.len / (1024.0 * 1024.0)) / (dt_mseq / 1000.0);
    print("gooseyaml stream seq (multi):  ", dt_mseq, " ms/iter (", mbps_mseq, " MB/s)\n");

    // 6. Multi-doc `par for` parallel struct unmarshal
    assert(yaml::unmarshal_stream_par(multi_src, docs) && docs.len == 4000);
    let t5 = clock_ns();
    for _ in iters {
        assert(yaml::unmarshal_stream_par(multi_src, docs));
    }
    let dt_mpar = (clock_ns() - t5) / 1000000.0 / iters;
    let mbps_mpar = (multi_src.len / (1024.0 * 1024.0)) / (dt_mpar / 1000.0);
    print("gooseyaml stream par (multi):  ", dt_mpar, " ms/iter (", mbps_mpar, " MB/s, speedup=", dt_mseq / dt_mpar, "x)\n");
    let _ = ev_sum;
}
