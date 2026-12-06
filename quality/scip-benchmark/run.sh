#!/usr/bin/env bash
set -euo pipefail

gate_root="${ARCH_GATE_ROOT:-.tools/arch-gate}"
scratch="$(mktemp -d "$gate_root/.scip-benchmark.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
cp quality/scip-benchmark/run.mjs "$scratch/run.mjs"
node --expose-gc "$scratch/run.mjs" "${1:-scip-benchmark.json}"
