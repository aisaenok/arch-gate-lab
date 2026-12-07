#!/usr/bin/env bash
set -euo pipefail

root="$PWD"
gate=".tools/arch-gate/dist/src/index.js"
tmp="$(mktemp -d "$root/.fail-closed.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

# Keep the config adjacent to the original checkout by rebasing repository roots.
(
  cd .tools/arch-gate
  node --input-type=module - "$root" "$tmp" <<'JS'
import { readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { parse } from "yaml";
const [root, out] = process.argv.slice(2);
const config = parse(readFileSync(path.join(root, "arch-gate.yml"), "utf8"));
for (const repo of Object.values(config.repositories)) repo.root = path.resolve(root, repo.root);
writeFileSync(path.join(out, "valid.json"), JSON.stringify(config));
const check = config.rules.find(rule => rule.scope === "check");
check.scope = "chek";
writeFileSync(path.join(out, "invalid.json"), JSON.stringify(config));
JS
)

node "$gate" check --config "$tmp/valid.json"
status=0
node "$gate" check --config "$tmp/invalid.json" > "$tmp/output" 2>&1 || status=$?
cat "$tmp/output"
test "$status" -eq 2
grep -q 'scope must be check' "$tmp/output"

# Inject a missing record into a real analyzed model, rather than fake analyzer facts.
node --input-type=module - "$tmp/valid.json" <<'JS'
import assert from "node:assert/strict";
import { loadConfig } from "./.tools/arch-gate/dist/src/config/load.js";
import { buildArchitectureModel } from "./.tools/arch-gate/dist/src/engine.js";
import { evaluateRules } from "./.tools/arch-gate/dist/src/core/engine.js";
const config = await loadConfig(process.argv[2]);
const model = await buildArchitectureModel(config);
assert.equal(evaluateRules(model, config.rules, "check").status, "pass");
const repo = model.repositories.contracts;
assert.ok(repo);
model.repositories = { ...model.repositories, missing: { ...repo, id: "missing" } };
const result = evaluateRules(model, config.rules, "check");
console.log(JSON.stringify(result, null, 2));
assert.notEqual(result.status, "pass");
assert.ok(result.gaps.some(gap => gap.repositoryId === "missing" && gap.fact === "contract-operation"));
const sourceOnly = {
  id: "COVERAGE", description: "operation facts require coverage", scope: "check",
  select: { fact: "contract-operation" },
  assert: [{ field: "repositoryId", repositoryExists: true }]
};
const missing = evaluateRules(model, [sourceOnly], "check");
assert.equal(missing.status, "partial");
assert.equal(missing.violations.length, 0);
assert.ok(missing.gaps.some(gap => gap.repositoryId === "missing"));
JS
