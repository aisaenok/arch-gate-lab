#!/usr/bin/env bash
set -euo pipefail

root="$PWD"
gate=".tools/arch-gate/dist/src/index.js"
contract="packages/api-contracts/openapi.yaml"
probe="apps/frontend/src/impactCoverageProbe.ts"
tmp="$(mktemp -d)"
test ! -e "$probe"
cp "$contract" "$tmp/openapi.yaml"
cleanup() {
  cp "$tmp/openapi.yaml" "$contract"
  rm -f "$probe"
  rm -rf "$tmp"
}
trap cleanup EXIT

capture() {
  local name="$1" expected="$2" status=0
  node "$gate" snapshot --config arch-gate.yml --output "$tmp/$name.json" || status=$?
  test "$status" -eq "$expected"
}

impact() {
  local after="$1" expected="$2" status=0
  node "$gate" impact --before "$tmp/before.json" --after "$tmp/$after.json" --format json > "$tmp/impact.json" || status=$?
  cat "$tmp/impact.json"
  test "$status" -eq "$expected"
}

capture before 0
capture unchanged 0
impact unchanged 0
node --input-type=module - "$tmp/impact.json" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const result = JSON.parse(readFileSync(process.argv[2], "utf8"));
assert.deepEqual(result.seeds, []);
assert.deepEqual(result.affectedRepositories, []);
JS

(
  cd .tools/arch-gate
  node --input-type=module - "$root/$contract" <<'JS'
import { readFileSync, writeFileSync } from "node:fs";
import assert from "node:assert/strict";
import { parse, stringify } from "yaml";
const file = process.argv[2];
const document = parse(readFileSync(file, "utf8"));
assert.ok(document.paths["/api/applications/{id}"].get);
delete document.paths["/api/applications/{id}"];
writeFileSync(file, stringify(document));
JS
)

capture removed 0
impact removed 0
node --input-type=module - "$tmp/impact.json" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const result = JSON.parse(readFileSync(process.argv[2], "utf8"));
assert.equal(result.status, "complete");
assert.deepEqual(result.affectedRepositories, ["backend", "contracts", "frontend"]);
assert.equal(result.seeds.length, 1);
const [seed] = result.seeds;
assert.equal(seed.node.kind, "operation");
assert.equal(seed.node.repositoryId, "contracts");
assert.ok(seed.removed.some(item => item.value.kind === "contract-operation" && item.value.operationId === "getApplication"));
assert.ok(seed.removed.some(item => item.value.kind === "contract-operation-shape"));
assert.equal(seed.added.length, 0);
assert.deepEqual(result.after, []);
const runtime = result.before.find(w => w.node.kind === "file" && w.node.repositoryId === "frontend" && w.node.path === "src/shared/api/generated/runtime.ts");
assert.equal(runtime?.distance, 1);
assert.equal(runtime?.via?.reason.kind, "policy-match");
assert.equal(runtime?.via?.reason.ruleId, "API003");
const backend = result.before.find(w => w.node.kind === "file" && w.node.repositoryId === "backend" && w.node.path.endsWith("ApplicationController.java"));
assert.equal(backend?.distance, 1);
assert.equal(backend?.via?.reason.ruleId, "API005");
const feature = result.before.find(w => w.node.kind === "file" && w.node.repositoryId === "frontend" && w.node.path.endsWith("loadApplication.ts"));
assert.ok(feature?.distance >= 2, "expected a transitive frontend witness");
JS

cp "$tmp/openapi.yaml" "$contract"
printf '%s\n' 'export const probe = () => fetch("/unindexed-impact");' > "$probe"
capture partial 3
impact partial 3
node --input-type=module - "$tmp/impact.json" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const result = JSON.parse(readFileSync(process.argv[2], "utf8"));
assert.equal(result.status, "partial");
assert.ok(result.coverage.after.some(issue => issue.includes("frontend")));
JS
