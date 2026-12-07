#!/usr/bin/env bash
set -euo pipefail

project="apps/frontend"
probe="$project/src/transportHardeningProbe.ts"
tmp="$(mktemp -d)"
test ! -e "$probe"
cp "$project/index.scip" "$tmp/index.scip"
cleanup() {
  cp "$tmp/index.scip" "$project/index.scip"
  rm -f "$probe"
  rm -rf "$tmp"
}
trap cleanup EXIT

cat > "$probe" <<'TS'
const transport = "fetch" as const;
export const send = () => globalThis[transport]("/audit");
TS
(cd "$project" && scip-typescript index && test -s index.scip)
status=0
node .tools/arch-gate/dist/src/index.js check --config arch-gate.yml --format json > "$tmp/check.json" || status=$?
test "$status" -eq 3
node --input-type=module - "$tmp/check.json" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const result = JSON.parse(readFileSync(process.argv[2], "utf8"));
assert.equal(result.status, "partial");
assert.equal(result.violations.length, 0);
assert.ok(result.gaps.some(gap => gap.fact === "http-reach" && gap.message.includes("unresolved computed callable access")));
JS

cat > "$probe" <<'TS'
import axios from "axios";
export function send(method: "GET" | "POST", options: RequestInit) {
  fetch("/audit/default");
  fetch("/audit/dynamic", { method });
  fetch("/audit/options", options);
  fetch("/audit/spread", { method: "POST", ...options });
  fetch("/audit/override", { ...options, method: "PATCH" });
  axios({ url: "/audit/axios", method });
  axios["get"]("/audit/bracket");
}
TS
(cd "$project" && scip-typescript index && test -s index.scip)
node --input-type=module <<'JS'
import assert from "node:assert/strict";
import { loadConfig } from "./.tools/arch-gate/dist/src/config/load.js";
import { analyzeTypeScriptRepository } from "./.tools/arch-gate/dist/src/analyzers/typescript.js";
import { loadScipIndex } from "./.tools/arch-gate/dist/src/scip/index.js";
import { evaluateRules } from "./.tools/arch-gate/dist/src/core/engine.js";
const config = await loadConfig("arch-gate.yml");
const repository = config.repositories.frontend;
const scipIndex = await loadScipIndex(repository.scipIndexFile);
const analysis = await analyzeTypeScriptRepository(repository, { scipIndex });
const facts = analysis.facts.filter(fact => fact.kind === "http-call" && fact.sourceFile === "src/transportHardeningProbe.ts");
console.log(JSON.stringify({ facts, evidence: analysis.evidence }, null, 2));
assert.equal(facts.length, 7);
assert.equal(analysis.evidence.find(item => item.factKind === "http-call")?.status, "complete");
for (const [url, method] of [["/audit/default", "GET"], ["/audit/override", "PATCH"], ["/audit/bracket", "GET"]]) {
  const fact = facts.find(item => item.path === url);
  assert.equal(fact?.operationKey, method + " " + url);
  assert.equal(fact?.operationKeyKnown, true);
}
for (const url of ["/audit/dynamic", "/audit/options", "/audit/spread", "/audit/axios"]) {
  const fact = facts.find(item => item.path === url);
  assert.equal(fact?.operationKeyKnown, false);
  assert.equal(fact?.method, "");
  assert.equal(fact?.operationKey, "");
}
const identification = {
  id: "HTTP-IDENTITY", description: "operation must be identified", scope: "check",
  select: { fact: "http-call" }, assert: [{ field: "operationKeyKnown", equals: true }]
};
const gate = evaluateRules({ repositories: { frontend: repository }, relations: [], facts, evidence: analysis.evidence }, [identification], "check");
assert.equal(gate.status, "fail");
assert.equal(gate.violations.length, 4);
JS
