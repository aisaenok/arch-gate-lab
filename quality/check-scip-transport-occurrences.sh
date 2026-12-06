#!/usr/bin/env bash
set -euo pipefail

root="$PWD"
index="$root/apps/frontend/index.scip"
backup="$(mktemp)"
report="$(mktemp)"
cp "$index" "$backup"
trap 'cp "$backup" "$index"; rm -f "$backup" "$report"' EXIT

for mode in missing ambiguous duplicate; do
  (
    cd .tools/arch-gate
    node --input-type=module - "$backup" "$index" "$mode" <<'JS'
import assert from "node:assert/strict";
import { readFileSync, writeFileSync } from "node:fs";
import { fromBinary, toBinary, create } from "@bufbuild/protobuf";
import { IndexSchema, OccurrenceSchema } from "@scip-code/scip";
const [original, target, mode] = process.argv.slice(2);
const index = fromBinary(IndexSchema, readFileSync(original));
const document = index.documents.find(item => item.relativePath === "src/shared/api/generated/runtime.ts");
assert.ok(document, "real indexed runtime document");
const fetch = document.occurrences.find(item =>
  item.symbol.includes("typescript") && /\/fetch\(\)\.$/.test(item.symbol)
);
assert.ok(fetch, "real fetch occurrence");
const key = occurrence => occurrence.typedRange.case === "singleLineRange"
  ? [occurrence.typedRange.value.line, occurrence.typedRange.value.startCharacter, occurrence.typedRange.value.endCharacter].join(":")
  : occurrence.range.join(":");
if (mode === "missing") {
  document.occurrences = document.occurrences.filter(item => key(item) !== key(fetch));
} else {
  document.occurrences.push(create(OccurrenceSchema, {
    ...fetch,
    symbol: mode === "duplicate" ? fetch.symbol : "scip-typescript npm lab 1.0.0 src/`probe.ts`/fetch()."
  }));
}
writeFileSync(target, toBinary(IndexSchema, index));
JS
  )
  status=0
  node .tools/arch-gate/dist/src/index.js check --config ./arch-gate.yml --format json > "$report" || status=$?
  cat "$report"
  if [[ "$mode" == duplicate ]]; then
    test "$status" -eq 0
  else
    test "$status" -eq 3
    node --input-type=module - "$report" "$mode" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const [file, mode] = process.argv.slice(2);
const result = JSON.parse(readFileSync(file, "utf8"));
assert.equal(result.status, "partial");
assert.equal(result.violations.length, 0);
for (const fact of ["http-call", "http-reach"]) {
  assert.ok(result.gaps.some(gap =>
    gap.repositoryId === "frontend" && gap.fact === fact &&
    gap.message.includes(mode + " SCIP transport identity") &&
    gap.message.includes("src/shared/api/generated/runtime.ts")
  ), "expected " + fact + " occurrence coverage gap");
}
JS
  fi
done
