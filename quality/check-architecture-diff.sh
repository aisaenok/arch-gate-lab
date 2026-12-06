#!/usr/bin/env bash
set -euo pipefail

gate=".tools/arch-gate/dist/src/index.js"
config="quality/false-negative-wrapper-bypass.yml"
project="quality/scenarios/false-negative-wrapper-bypass"
feature="$project/src/features/loadApplication.ts"
probe="$project/src/diffProbe.ts"
tmp="$(mktemp -d)"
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

capture() {
  local name="$1" expected="$2" status=0
  node "$gate" snapshot --config "$config" --output "$tmp/$name.json" || status=$?
  test "$status" -eq "$expected"
}

compare() {
  local left="$1" right="$2" expected="$3" status=0
  node "$gate" diff --before "$tmp/$left.json" --after "$tmp/$right.json" --format json > "$tmp/diff.json" || status=$?
  cat "$tmp/diff.json"
  test "$status" -eq "$expected"
}

capture before 0
capture unchanged 0
cmp "$tmp/before.json" "$tmp/unchanged.json"
compare before unchanged 0
node --input-type=module - "$tmp/diff.json" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const diff = JSON.parse(readFileSync(process.argv[2], "utf8"));
assert.equal(diff.status, "complete");
assert.equal(diff.violationComparison, "comparable");
for (const key of ["facts", "violations", "repositories", "relations", "rules", "gaps"]) {
  assert.deepEqual(diff[key], { added: [], removed: [] });
}
JS

# File absent from the real index: an observation, not a proven architectural change.
printf '%s\n' 'export const probe = () => fetch("/diff-probe");' > "$probe"
capture partial 3
compare before partial 3
node --input-type=module - "$tmp/diff.json" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const diff = JSON.parse(readFileSync(process.argv[2], "utf8"));
assert.equal(diff.status, "partial");
assert.equal(diff.violationComparison, "incomparable");
assert.ok(diff.evidence.changed.some(item => item.before.factKind === "http-reach" && item.before.status === "complete" && item.after.status === "partial"));
assert.ok(diff.coverage.after.length > 0);
JS

# Fix the old bypass and introduce a different one, with a current real index.
printf '%s\n' 'export const loadApplication = (id: string) => id;' > "$feature"
(cd "$project" && scip-typescript index && test -s index.scip)
capture after 0
compare before after 0
node --input-type=module - "$tmp/diff.json" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const diff = JSON.parse(readFileSync(process.argv[2], "utf8"));
assert.equal(diff.status, "complete");
assert.equal(diff.violationComparison, "comparable");
assert.ok(diff.facts.removed.some(item => item.value.kind === "http-reach" && item.value.sourceFile === "src/features/loadApplication.ts"));
assert.ok(diff.facts.added.some(item => item.value.kind === "http-reach" && item.value.sourceFile === "src/diffProbe.ts"));
assert.equal(diff.violations.removed.reduce((n, item) => n + item.count, 0), 1);
assert.equal(diff.violations.added.reduce((n, item) => n + item.count, 0), 1);
assert.notEqual(diff.violations.added[0].value.fingerprint, diff.violations.removed[0].value.fingerprint);
JS
