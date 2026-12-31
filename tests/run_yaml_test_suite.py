#!/usr/bin/env python3
"""Run gooseyaml against the official yaml-test-suite (https://github.com/yaml/yaml-test-suite, data branch)."""
import json
import os
import re
import subprocess
import sys

SUITE_DIR = sys.argv[1] if len(sys.argv) > 1 else "/tmp/yaml-test-suite"
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, "tests", "suite_cli")

def normalize_events(text: str) -> list[str]:
    """Normalize optional style hints (+DOC ---, -DOC ..., +SEQ [], +MAP {}) and tag URIs for structural comparison."""
    lines = []
    for raw in text.splitlines():
        s = raw.strip()
        if not s:
            continue
        if s.startswith("+DOC"):
            s = "+DOC"
        elif s.startswith("-DOC"):
            s = "-DOC"
        elif s.startswith("+SEQ []"):
            s = "+SEQ" + s[7:]
        elif s.startswith("+MAP {}"):
            s = "+MAP" + s[7:]
        # Normalize tag URI shorthand `!!foo` vs `<tag:yaml.org,2002:foo>`
        s = re.sub(r"<tag:yaml\.org,2002:([^>]+)>", r"<!!\1>", s)
        lines.append(s)
    return lines

def find_cases(root: str) -> list[tuple[str, str]]:
    cases = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames.sort()
        if "in.yaml" in filenames:
            rel = os.path.relpath(dirpath, root)
            if rel.startswith(".") or rel.startswith("tags") or rel.startswith("name"):
                continue
            cases.append((rel, dirpath))
    cases.sort()
    return cases

def main() -> None:
    cases = find_cases(SUITE_DIR)
    valid_total = valid_parse_ok = valid_event_exact = 0
    json_total = json_exact = 0
    err_total = err_rejected = 0

    valid_parse_fails = []
    valid_event_diffs = []
    err_false_accepts = []

    for cid, cdir in cases:
        in_yaml = os.path.join(cdir, "in.yaml")
        is_error = os.path.exists(os.path.join(cdir, "error"))
        r = subprocess.run([BIN, "--events", in_yaml], capture_output=True)

        if is_error:
            err_total += 1
            if r.returncode != 0:
                err_rejected += 1
            else:
                err_false_accepts.append(cid)
        else:
            valid_total += 1
            if r.returncode == 0:
                valid_parse_ok += 1
                exp_path = os.path.join(cdir, "test.event")
                if os.path.exists(exp_path):
                    got = normalize_events(r.stdout.decode("utf-8", errors="replace"))
                    exp = normalize_events(open(exp_path, encoding="utf-8", errors="replace").read())
                    if got == exp:
                        valid_event_exact += 1
                    else:
                        valid_event_diffs.append((cid, exp[:4], got[:4]))
            else:
                valid_parse_fails.append((cid, r.stderr.decode("utf-8", errors="replace").strip()))

            # Check in.json if present (single-doc JSON equality)
            in_json = os.path.join(cdir, "in.json")
            if os.path.exists(in_json):
                raw_exp_json = open(in_json, encoding="utf-8", errors="replace").read().strip()
                if raw_exp_json:
                    try:
                        exp_obj = json.loads(raw_exp_json)
                        json_total += 1
                        rj = subprocess.run([BIN, "--json", in_yaml], capture_output=True)
                        if rj.returncode == 0:
                            try:
                                got_obj = json.loads(rj.stdout.decode("utf-8", errors="replace"))
                                if got_obj == exp_obj:
                                    json_exact += 1
                            except Exception:
                                pass
                    except Exception:
                        pass  # multi-doc concatenated JSON in yaml-test-suite

    print(f"yaml-test-suite total cases: {len(cases)} ({valid_total} valid, {err_total} error)")
    print(f"  Valid parsed OK:     {valid_parse_ok}/{valid_total} ({100.0*valid_parse_ok/max(valid_total,1):.1f}%)")
    print(f"  Valid events exact:  {valid_event_exact}/{valid_total} ({100.0*valid_event_exact/max(valid_total,1):.1f}%)")
    print(f"  Single-doc in.json:  {json_exact}/{json_total} ({100.0*json_exact/max(json_total,1):.1f}%)")
    print(f"  Error cases rejected:{err_rejected}/{err_total} ({100.0*err_rejected/max(err_total,1):.1f}%)")
    print(f"  Overall pass/reject: {valid_parse_ok + err_rejected}/{len(cases)} ({100.0*(valid_parse_ok+err_rejected)/len(cases):.1f}%)")
    print()
    print(f"Top valid parse failures ({len(valid_parse_fails)}): {[c for c,_ in valid_parse_fails[:25]]}")
    print(f"Top valid event diffs ({len(valid_event_diffs)}): {[c for c,_,_ in valid_event_diffs[:25]]}")
    print(f"Top error false-accepts ({len(err_false_accepts)}): {err_false_accepts[:25]}")

if __name__ == "__main__":
    main()
