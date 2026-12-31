/* Apples-to-apples C libyaml 0.2.5 benchmark on the exact same payloads written by bench_goose */
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <time.h>
#include <yaml.h>

static double now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

static unsigned char *read_all(const char *path, size_t *out_len) {
    FILE *f = fopen(path, "rb");
    if (!f) { perror(path); exit(1); }
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    unsigned char *buf = (unsigned char *)malloc((size_t)sz);
    if (fread(buf, 1, (size_t)sz, f) != (size_t)sz) { exit(1); }
    fclose(f);
    *out_len = (size_t)sz;
    return buf;
}

static long parse_events(const unsigned char *buf, size_t len) {
    yaml_parser_t parser;
    yaml_event_t event;
    yaml_parser_initialize(&parser);
    yaml_parser_set_input_string(&parser, buf, len);
    long cnt = 0;
    while (1) {
        if (!yaml_parser_parse(&parser, &event)) {
            fprintf(stderr, "libyaml error: %s\n", parser.problem);
            exit(1);
        }
        cnt++;
        int done = (event.type == YAML_STREAM_END_EVENT);
        yaml_event_delete(&event);
        if (done) break;
    }
    yaml_parser_delete(&parser);
    return cnt;
}

int main(void) {
    size_t slen = 0, mlen = 0;
    unsigned char *sbuf = read_all("/tmp/gy_bench_single.yaml", &slen);
    unsigned char *mbuf = read_all("/tmp/gy_bench_multi.yaml", &mlen);

    const int iters = 15;
    long sev = parse_events(sbuf, slen);
    double t0 = now_ms();
    for (int i = 0; i < iters; i++) parse_events(sbuf, slen);
    double dt_s = (now_ms() - t0) / iters;
    printf("libyaml 0.2.5 event-scan (single): %.3f ms/iter (%.1f MB/s, events=%ld)\n",
           dt_s, (slen / (1024.0 * 1024.0)) / (dt_s / 1000.0), sev);

    long mev = parse_events(mbuf, mlen);
    double t1 = now_ms();
    for (int i = 0; i < iters; i++) parse_events(mbuf, mlen);
    double dt_m = (now_ms() - t1) / iters;
    printf("libyaml 0.2.5 event-scan (multi):  %.3f ms/iter (%.1f MB/s, events=%ld)\n",
           dt_m, (mlen / (1024.0 * 1024.0)) / (dt_m / 1000.0), mev);

    free(sbuf);
    free(mbuf);
    return 0;
}
