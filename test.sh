#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
export PATH="/home/a/repo/github.com/aardappel/goose/build:$PATH"

echo "==> Type-checking gooseyaml library & tests"
goose check "$ROOT/gooseyaml.goose"
goose check "$ROOT/tests/test_yaml.goose"

echo "==> Building & running test suite"
goose build "$ROOT/tests/test_yaml.goose"
"$ROOT/tests/test_yaml"
