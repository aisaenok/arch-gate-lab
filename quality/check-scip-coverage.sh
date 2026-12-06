#!/usr/bin/env bash
set -euo pipefail

gate=".tools/arch-gate/dist/src/index.js"
ts_file="apps/frontend/src/scipCoverageProbe.ts"
java_file="services/backend/src/main/java/dev/archgate/lab/ScipCoverageProbe.java"
report="$(mktemp)"

test ! -e "$ts_file"
test ! -e "$java_file"
trap 'rm -f "$ts_file" "$java_file" "$report"' EXIT

assert_partial() {
  local repo="$1" source="$2" fact="$3" status=0
  node "$gate" check --config ./arch-gate.yml --format json > "$report" || status=$?
  cat "$report"
  test "$status" -eq 3
  node --input-type=module - "$report" "$repo" "$source" "$fact" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const [file, repositoryId, source, fact] = process.argv.slice(2);
const result = JSON.parse(readFileSync(file, "utf8"));
assert.equal(result.status, "partial");
assert.equal(result.violations.length, 0);
assert.ok(result.gaps.some(gap =>
  gap.repositoryId === repositoryId && gap.fact === fact &&
  gap.message.includes("SCIP index is missing") && gap.message.includes(source)
), "expected SCIP document coverage gap");
JS
}

# These files are deliberately introduced after the real indexes are built.
printf '%s\n' 'export const probe = () => fetch("/unindexed");' > "$ts_file"
assert_partial frontend src/scipCoverageProbe.ts http-reach
rm "$ts_file"

printf '%s\n' 'package dev.archgate.lab; public class ScipCoverageProbe { public String probe() { return "ok"; } }' > "$java_file"
assert_partial backend src/main/java/dev/archgate/lab/ScipCoverageProbe.java backend-endpoint
