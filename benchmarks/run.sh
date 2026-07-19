#!/usr/bin/env bash
#
#   benchmarks/run.sh [file.kdl]
#
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
file="${1:-$repo/tests/benchmark/html-standard.kdl}"
duration="${DURATION:-2000}"

echo "==> build kdl-zig (ReleaseFast)"
(cd "$repo" && zig build -Doptimize=ReleaseFast)
zig_bin="$repo/zig-out/bin/kdl"

echo "==> build kdl-rs harness (release)"
(cd "$repo/benchmarks/kdl-rs" && cargo build --release)
rs_bin="$repo/benchmarks/kdl-rs/target/release/kdl-rs-bench"

echo
echo "==> check: $file"
poop -d "$duration" \
    "$zig_bin check $file" \
    "$rs_bin check $file"

echo
echo "==> format: $file"
poop -d "$duration" \
    "$zig_bin fmt $file" \
    "$rs_bin fmt $file"
