#!/usr/bin/env bash
set -euo pipefail

root="$PWD"
gate=".tools/arch-gate/dist/src/index.js"
contract="packages/api-contracts/openapi.yaml"
tmp="$(mktemp -d)"
cp "$contract" "$tmp/original.yaml"
cleanup() {
  cp "$tmp/original.yaml" "$contract"
  rm -rf "$tmp"
}
trap cleanup EXIT

node "$gate" snapshot --config arch-gate.yml --output "$tmp/before.json"
(
  cd .tools/arch-gate
  node --input-type=module - "$root/$contract" <<'JS'
import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { parse, stringify } from "yaml";
const file = process.argv[2];
const doc = parse(readFileSync(file, "utf8"));
const field = doc.components.schemas.ApplicationResponse.properties.id;
assert.equal(field.type, "string");
field.type = "integer";
writeFileSync(file, stringify(doc));
JS
)
node "$gate" snapshot --config arch-gate.yml --output "$tmp/after.json"
node "$gate" diff --before "$tmp/before.json" --after "$tmp/after.json" --format json > "$tmp/diff.json"
node "$gate" impact --before "$tmp/before.json" --after "$tmp/after.json" --format json > "$tmp/impact.json"
node --input-type=module - "$tmp/diff.json" "$tmp/impact.json" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const [diff, impact] = process.argv.slice(2).map(file => JSON.parse(readFileSync(file, "utf8")));
console.log(JSON.stringify({diff, impact}, null, 2));
assert.equal(diff.status, "complete");
assert.deepEqual(diff.violations, {added:[],removed:[]});
for (const side of ["added","removed"]) {
  assert.equal(diff.facts[side].length, 1);
  const fact = diff.facts[side][0].value;
  assert.equal(fact.kind, "contract-schema-shape");
  assert.equal(fact.name, "ApplicationResponse");
}
assert.notEqual(diff.facts.added[0].value.shapeHash, diff.facts.removed[0].value.shapeHash);
assert.equal(impact.status, "complete");
assert.deepEqual(impact.affectedRepositories, ["backend","contracts","frontend"]);
assert.equal(impact.seeds.length, 1);
assert.deepEqual(impact.seeds[0].node, {kind:"schema",repositoryId:"contracts",name:"ApplicationResponse"});
for (const side of ["before","after"]) {
  const witnesses = impact[side];
  for (const key of ["GET /api/applications/{}", "POST /api/applications"]) {
    const operation = witnesses.find(w => w.node.kind === "operation" && w.node.operationKey === key);
    assert.equal(operation?.distance, 1);
    assert.equal(operation?.via?.reason.kind, "contract-schema-reference");
  }
  assert.ok(witnesses.some(w => w.node.kind === "file" && w.node.repositoryId === "frontend" && w.node.path === "src/shared/api/generated/runtime.ts" && w.distance === 2));
  assert.ok(witnesses.some(w => w.node.kind === "file" && w.node.repositoryId === "backend" && w.node.path.endsWith("ApplicationController.java") && w.distance === 2));
  assert.ok(!witnesses.some(w => w.node.kind === "schema" && w.node.name === "CreateApplicationRequest"));
}
JS
(
  cd .tools/arch-gate
  node --input-type=module - "$root/$contract" <<'JS'
import { readFileSync, writeFileSync } from "node:fs";
import { parse, stringify } from "yaml";
const file = process.argv[2];
const doc = parse(readFileSync(file, "utf8"));
doc.components.schemas.ApplicationResponse.properties.id = { $ref: "./external.json" };
writeFileSync(file, stringify(doc));
JS
)
status=0
node "$gate" snapshot --config arch-gate.yml --output "$tmp/partial.json" || status=$?
test "$status" -eq 3
status=0
node "$gate" impact --before "$tmp/before.json" --after "$tmp/partial.json" --format json > "$tmp/partial-impact.json" || status=$?
test "$status" -eq 3
node --input-type=module - "$tmp/partial-impact.json" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const result = JSON.parse(readFileSync(process.argv[2], "utf8"));
assert.equal(result.status,"partial");
assert.ok(result.coverage.after.some(issue=>issue.includes("contract-schema-shape")));
JS
