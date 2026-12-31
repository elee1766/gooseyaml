// SIMD-accelerated low-level byte scanners for YAML 1.2 (`simd for` 32-byte lanes).
namespace yamltext;

import std;

// Skip horizontal ASCII spaces (' ') starting at `pos` (fast path for 0-4 spaces, 32-byte `simd for` for deep indents).
inline fn skip_spaces_simd(src: const u8[:], pos: i64) -> i64 {
    let n = src.len;
    var p = pos;
    if p >= n || src[p] != ' ' { return p; }
    p += 1;
    if p >= n || src[p] != ' ' { return p; }
    p += 1;
    if p >= n || src[p] != ' ' { return p; }
    p += 1;
    if p >= n || src[p] != ' ' { return p; }
    p += 1;
    while p + 32 <= n {
        var diff: u8[32] = [0; 32];
        simd for k in 32 {
            diff[k] = src[p + k] ^ 32; // 0 iff byte == ' '
        }
        for k in 32 {
            if diff[k] != 0 { return p + k; }
        }
        p += 32;
    }
    while p < n && src[p] == ' ' { p += 1; }
    return p;
}

// Find next '\n' or '\r' starting at `pos` using 32-byte `simd for`.
fn find_newline_simd(src: const u8[:], pos: i64) -> i64 {
    let n = src.len;
    var p = pos;
    while p + 32 <= n {
        var hit: u8[32] = [0; 32];
        simd for k in 32 {
            let c = src[p + k];
            let is_lf: u8 = if c == '\n' { 1 } else { 0 };
            let is_cr: u8 = if c == '\r' { 1 } else { 0 };
            hit[k] = is_lf | is_cr;
        }
        for k in 32 {
            if hit[k] != 0 { return p + k; }
        }
        p += 32;
    }
    while p < n && src[p] != '\n' && src[p] != '\r' { p += 1; }
    return p;
}

// Fast-scan plain scalar interior bytes in block mode: stops at '\n', '\r', ':', or '#'.
// Checks first 16 bytes inline for short keys/values before engaging 32-byte `simd for`.
inline fn scan_plain_block_fast(src: const u8[:], pos: i64) -> i64 {
    let n = src.len;
    var p = pos;
    let fast_end = if p + 16 < n { p + 16 } else { n };
    while p < fast_end {
        let c = src[p];
        if c == '\n' || c == '\r' || c == ':' || c == '#' { return p; }
        p += 1;
    }
    while p + 32 <= n {
        var stop: u8[32] = [0; 32];
        simd for k in 32 {
            let c = src[p + k];
            let s0: u8 = if c == '\n' { 1 } else { 0 };
            let s1: u8 = if c == '\r' { 1 } else { 0 };
            let s2: u8 = if c == ':'  { 1 } else { 0 };
            let s3: u8 = if c == '#'  { 1 } else { 0 };
            stop[k] = s0 | s1 | s2 | s3;
        }
        for k in 32 {
            if stop[k] != 0 { return p + k; }
        }
        p += 32;
    }
    while p < n {
        let c = src[p];
        if c == '\n' || c == '\r' || c == ':' || c == '#' { return p; }
        p += 1;
    }
    return p;
}

// Fast-scan double-quoted string interior: stops at '"', '\\', '\n', or '\r'.
fn scan_dquote_fast(src: const u8[:], pos: i64) -> i64 {
    let n = src.len;
    var p = pos;
    while p + 32 <= n {
        var stop: u8[32] = [0; 32];
        simd for k in 32 {
            let c = src[p + k];
            let s0: u8 = if c == '"'  { 1 } else { 0 };
            let s1: u8 = if c == '\\' { 1 } else { 0 };
            let s2: u8 = if c == '\n' { 1 } else { 0 };
            let s3: u8 = if c == '\r' { 1 } else { 0 };
            stop[k] = s0 | s1 | s2 | s3;
        }
        for k in 32 {
            if stop[k] != 0 { return p + k; }
        }
        p += 32;
    }
    while p < n {
        let c = src[p];
        if c == '"' || c == '\\' || c == '\n' || c == '\r' { return p; }
        p += 1;
    }
    return p;
}

// Fast-scan single-quoted string interior: stops at '\'', '\n', or '\r'.
fn scan_squote_fast(src: const u8[:], pos: i64) -> i64 {
    let n = src.len;
    var p = pos;
    while p + 32 <= n {
        var stop: u8[32] = [0; 32];
        simd for k in 32 {
            let c = src[p + k];
            let s0: u8 = if c == '\'' { 1 } else { 0 };
            let s1: u8 = if c == '\n' { 1 } else { 0 };
            let s2: u8 = if c == '\r' { 1 } else { 0 };
            stop[k] = s0 | s1 | s2;
        }
        for k in 32 {
            if stop[k] != 0 { return p + k; }
        }
        p += 32;
    }
    while p < n {
        let c = src[p];
        if c == '\'' || c == '\n' || c == '\r' { return p; }
        p += 1;
    }
    return p;
}

// Find all top-level `---` document start boundaries in a multi-document YAML stream using SIMD newline scan.
// Used by `yaml::unmarshal_stream_par` / `yaml::validate_stream_par` to shard documents across CPU cores.
fn find_doc_boundaries(src: const u8[:], out_starts: i64[>..]&, out_ends: i64[>..]&) {
    out_starts.clear();
    out_ends.clear();
    let n = src.len;
    var p: i64 = 0;
    // Skip UTF-8 BOM if present
    if n >= 3 && src[0] == 0xEF && src[1] == 0xBB && src[2] == 0xBF { p = 3; }

    var cur_start: i64 = p;
    var has_content = false;
    var in_block_scalar = false;
    var block_indent: i32 = 0;

    while p < n {
        let line_start = p;
        let line_end = find_newline_simd(src, p);
        var next_p = line_end;
        if next_p < n && src[next_p] == '\r' { next_p += 1; }
        if next_p < n && src[next_p] == '\n' { next_p += 1; }

        let line = src[line_start..line_end];

        // Check if we exited a block scalar (first non-blank line with indent <= block_indent)
        if in_block_scalar {
            let sp = skip_spaces_simd(src, line_start) - line_start;
            if sp < line.len {
                if (sp as! i32) <= block_indent {
                    in_block_scalar = false;
                }
            }
        }

        if !in_block_scalar {
            // Check column-0 `---` (followed by space, tab, or EOL)
            let is_doc_start = line.len >= 3 && line[0] == '-' && line[1] == '-' && line[2] == '-'
                && (line.len == 3 || line[3] == ' ' || line[3] == '\t');
            let is_doc_end = line.len >= 3 && line[0] == '.' && line[1] == '.' && line[2] == '.'
                && (line.len == 3 || line[3] == ' ' || line[3] == '\t');

            if is_doc_start {
                if has_content {
                    out_starts.push(cur_start);
                    out_ends.push(line_start);
                }
                cur_start = line_start;
                has_content = true;
                p = next_p;
                continue;
            }
            if is_doc_end {
                if has_content {
                    out_starts.push(cur_start);
                    out_ends.push(next_p);
                }
                cur_start = next_p;
                has_content = false;
                p = next_p;
                continue;
            }

            // Detect non-comment, non-blank content and block scalar headers (`|` or `>` at end of line)
            let sp = skip_spaces_simd(src, line_start) - line_start;
            if sp < line.len && line[sp] != '#' {
                has_content = true;
                // Trim trailing spaces/comments on line to check for literal/folded block header
                var trim = line.len;
                while trim > sp && (line[trim - 1] == ' ' || line[trim - 1] == '\t') { trim -= 1; }
                // Scan backwards past optional chomping/indent chars (`+`, `-`, `1`..`9`)
                var k = trim;
                while k > sp && (line[k - 1] == '+' || line[k - 1] == '-' || (line[k - 1] >= '1' && line[k - 1] <= '9')) {
                    k -= 1;
                }
                if k > sp && (line[k - 1] == '|' || line[k - 1] == '>') {
                    if k - 1 == sp || line[k - 2] == ' ' || line[k - 2] == ':' || line[k - 2] == '-' {
                        in_block_scalar = true;
                        block_indent = sp as! i32;
                    }
                }
            }
        }
        p = next_p;
    }

    if has_content && cur_start < n {
        out_starts.push(cur_start);
        out_ends.push(n);
    }
}
