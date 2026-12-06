#!/usr/bin/env bash
set -euo pipefail

root="$PWD"
gate=".tools/arch-gate/dist/src/index.js"
contract="packages/api-contracts/openapi.yaml"
probe="apps/frontend/src/explainCoverageProbe.ts"
tmp="$(mktemp -d)"
test ! -e "$probe"
cp "$contract" "$tmp/openapi.yaml"
cleanup() {
  cp "$tmp/openapi.yaml" "$contract"
  rm -f "$probe"
  rm -rf "$tmp"
}
trap cleanup EXIT

explain() {
  local expected="$1" status=0
  node "$gate" explain --config arch-gate.yml --rule API003 --format json > "$tmp/explain.json" || status=$?
  test "$status" -eq "$expected"
  status=0
  node "$gate" check --config arch-gate.yml --format json > "$tmp/check.json" || status=$?
  test "$status" -eq "$expected"
  cat "$tmp/explain.json"
  node --input-type=module - "$tmp/explain.json" "$tmp/check.json" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const explain = JSON.parse(readFileSync(process.argv[2], "utf8"));
const check = JSON.parse(readFileSync(process.argv[3], "utf8"));
for (const key of ["status", "violations", "gaps", "diagnostics"]) assert.deepEqual(explain.result[key], check[key]);
assert.equal(explain.trace.rule.id, "API003");
assert.equal(explain.trace.selectedFactCount, explain.trace.decisions.length);
JS
}

explain 0
node --input-type=module - "$tmp/explain.json" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const {trace} = JSON.parse(readFileSync(process.argv[2], "utf8"));
assert.ok(trace.decisions.length > 0);
assert.ok(trace.decisions.every(d => d.status === "pass" && d.proof.matchingFacts.length > 0));
JS

(
  cd .tools/arch-gate
  node --input-type=module - "$root/$contract" <<'JS'
import { readFileSync, writeFileSync } from "node:fs";
import { parse, stringify } from "yaml";
const file = process.argv[2];
const document = parse(readFileSync(file, "utf8"));
delete document.paths["/api/applications/{id}"];
writeFileSync(file, stringify(document));
JS
)
explain 1
node --input-type=module - "$tmp/explain.json" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const {result, trace} = JSON.parse(readFileSync(process.argv[2], "utf8"));
const decision = trace.decisions.find(d => d.status === "fail");
assert.ok(decision);
assert.equal(decision.actualValue, decision.fact.operationKey);
assert.equal(decision.fact.sourceFile, "src/shared/api/generated/runtime.ts");
assert.deepEqual(decision.proof.matchingFacts, []);
assert.ok(decision.proof.evidence.some(e => e.repositoryId === "contracts" && e.status === "complete"));
assert.ok(result.violations.some(v => v.fingerprint === decision.violation.fingerprint));
JS

cp "$tmp/openapi.yaml" "$contract"
printf '%s\n' 'export const probe = () => fetch("/unindexed-explain");' > "$probe"
explain 3
node --input-type=module - "$tmp/explain.json" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const {result, trace} = JSON.parse(readFileSync(process.argv[2], "utf8"));
assert.equal(result.status, "partial");
assert.ok(trace.selectorGaps.some(g => g.repositoryId === "frontend"));
assert.ok(trace.selectorEvidence.some(e => e.repositoryId === "frontend" && e.status === "partial"));
JS
