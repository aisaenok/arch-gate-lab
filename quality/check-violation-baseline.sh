#!/usr/bin/env bash
set -euo pipefail

gate=".tools/arch-gate/dist/src/index.js"
config="quality/false-negative-wrapper-bypass.yml"
project="quality/scenarios/false-negative-wrapper-bypass"
feature="$project/src/features/loadApplication.ts"
probe="$project/src/baselineProbe.ts"
tmp="$(mktemp -d)"
baseline="$tmp/baseline.json"
report="$tmp/report.json"
test ! -e "$probe"
cp "$feature" "$tmp/feature.ts"
cp "$project/index.scip" "$tmp/index.scip"
cleanup() {
  cp "$tmp/feature.ts" "$feature"
  cp "$tmp/index.scip" "$project/index.scip"
  rm -f "$probe"
  rm -rf "$tmp"
}
trap cleanup EXIT

run_check() {
  local expected="$1"
  shift
  local status=0
  local -a args=(check --config "$config" --format json)
  if [[ "$#" -gt 0 ]]; then
    test "$#" -eq 2
    test "$1" = --baseline
    args+=(--baseline "$2")
  fi
  printf 'CLI arguments:'
  printf ' %q' "${args[@]}"
  printf '\n'
  node "$gate" "${args[@]}" > "$report" || status=$?
  cat "$report"
  test "$status" -eq "$expected"
}

assert_report() {
  node --input-type=module - "$report" "$@" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const [file, status, accepted, unused, violations] = process.argv.slice(2);
const result = JSON.parse(readFileSync(file, "utf8"));
assert.equal(result.status, status);
assert.equal(result.baseline.accepted.length, Number(accepted));
assert.equal(result.baseline.unused.reduce((n, entry) => n + entry.count, 0), Number(unused));
assert.equal(result.violations.length, Number(violations));
if (status === "partial") assert.ok(result.gaps.length > 0);
JS
}

reindex() {
  (cd "$project" && scip-typescript index && test -s index.scip)
}

run_check 1
node "$gate" baseline create --config "$config" --output "$baseline"
cp "$baseline" "$tmp/baseline.original.json"
status=0
node "$gate" baseline create --config "$config" --output "$baseline" || status=$?
test "$status" -eq 2
cmp "$baseline" "$tmp/baseline.original.json"

run_check 0 --baseline "$baseline"
assert_report pass 1 0 0
cmp "$baseline" "$tmp/baseline.original.json"

# A missing SCIP document must not be accepted by an existing baseline.
printf '%s\n' 'export const probe = 1;' > "$probe"
run_check 3 --baseline "$baseline"
assert_report partial 1 0 0
status=0
node "$gate" baseline create --config "$config" --output "$tmp/partial.json" || status=$?
test "$status" -eq 2
test ! -e "$tmp/partial.json"
status=0
node "$gate" baseline prune --config "$config" --output "$baseline" || status=$?
test "$status" -eq 2
cmp "$baseline" "$tmp/baseline.original.json"

# A genuine new HTTP call must remain a failure after regenerating the real index.
printf '%s\n' 'export const probe = () => fetch("/baseline-probe");' > "$probe"
reindex
run_check 1 --baseline "$baseline"
assert_report fail 1 0 1
cmp "$baseline" "$tmp/baseline.original.json"

# Fix old violation; leave the new one present to prove prune never adds it.
printf '%s\n' 'export const loadApplication = (id: string) => id;' > "$feature"
reindex
run_check 1 --baseline "$baseline"
assert_report fail 0 1 1
node "$gate" baseline prune --config "$config" --output "$baseline"
run_check 1 --baseline "$baseline"
assert_report fail 0 0 1
node --input-type=module - "$baseline" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
assert.deepEqual(JSON.parse(readFileSync(process.argv[2], "utf8")), { version: 1, entries: [] });
JS

# Reintroducing the fixed violation after prune must fail again.
cp "$tmp/feature.ts" "$feature"
rm "$probe"
reindex
run_check 1 --baseline "$baseline"
assert_report fail 0 0 1
