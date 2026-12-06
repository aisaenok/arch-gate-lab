#!/usr/bin/env bash
set -euo pipefail

root="$PWD"
gate="$root/.tools/arch-gate/dist/src/index.js"
tmp="$(mktemp -d)"
config="$(mktemp "$root/.scip-freshness.XXXXXX.yml")"
report="$tmp/report.json"
frontend="apps/frontend"
backend="services/backend"
ts_source="$frontend/src/shared/api/generated/runtime.ts"
pom="$backend/pom.xml"
ts_manifest="$frontend/index.scip.manifest.json"
java_manifest="$backend/index.scip.manifest.json"
test ! -e "$ts_manifest"
test ! -e "$java_manifest"
cp "$frontend/index.scip" "$tmp/frontend.original.scip"
cp "$backend/index.scip" "$tmp/backend.original.scip"
cp "$ts_source" "$tmp/runtime.ts"
cp "$pom" "$tmp/pom.xml"

cleanup() {
  cp "$tmp/frontend.original.scip" "$frontend/index.scip"
  cp "$tmp/backend.original.scip" "$backend/index.scip"
  cp "$tmp/runtime.ts" "$ts_source"
  cp "$tmp/pom.xml" "$pom"
  rm -f "$ts_manifest" "$java_manifest" "$config"
  rm -rf "$tmp"
}
trap cleanup EXIT

(
  cd .tools/arch-gate
  node --input-type=module - "$root" "$config" <<'JS'
import { readFileSync, readdirSync, writeFileSync } from "node:fs";
import path from "node:path";
import os from "node:os";
import { parse, stringify } from "yaml";
const [root, target] = process.argv.slice(2);
const config = parse(readFileSync(path.join(root, "arch-gate.yml"), "utf8"));
const packages = readdirSync(path.join(root, "apps/frontend/node_modules"))
  .filter(name => name !== ".bin")
  .map(name => "node_modules/" + name);
config.repositories.frontend.scipFreshness = {
  manifest: "index.scip.manifest.json",
  inputs: ["src", "scenarios", "tsconfig.json", "package.json", ...packages]
};
config.repositories.backend.scipFreshness = {
  manifest: "index.scip.manifest.json",
  inputs: [
    "src", "pom.xml",
    path.join(os.homedir(), ".m2/repository/jakarta/ws/rs/jakarta.ws.rs-api/3.1.0/jakarta.ws.rs-api-3.1.0.jar")
  ]
};
writeFileSync(target, stringify(config));
JS
)

node "$gate" scip-index --config "$config" --repository frontend -- scip-typescript index
node "$gate" scip-index --config "$config" --repository backend -- coursier launch org.scip-code:scip-java:0.14.2 -M org.scip_code.scip_java.ScipJava -- index
node "$gate" check --config "$config"
cp "$frontend/index.scip" "$tmp/frontend.fresh.scip"
cp "$ts_manifest" "$tmp/frontend.fresh.manifest"

assert_partial() {
  local repo="$1" expected="$2" status=0
  node "$gate" check --config "$config" --format json > "$report" || status=$?
  cat "$report"
  test "$status" -eq 3
  node --input-type=module - "$report" "$repo" "$expected" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const [file, repositoryId, expected] = process.argv.slice(2);
const result = JSON.parse(readFileSync(file, "utf8"));
assert.equal(result.status, "partial");
assert.equal(result.violations.length, 0);
assert.ok(result.gaps.some(gap =>
  gap.rule === "SCIP_FRESHNESS" && gap.fact === "scip-index" &&
  gap.repositoryId === repositoryId && gap.message.includes(expected)
), "expected SCIP freshness coverage gap: " + expected);
JS
}

printf '\n// edit after indexing\n' >> "$ts_source"
assert_partial frontend "changed src/shared/api/generated/runtime.ts"
cp "$tmp/runtime.ts" "$ts_source"

printf '\n<!-- edit after indexing -->\n' >> "$pom"
assert_partial backend "changed pom.xml"
cp "$tmp/pom.xml" "$pom"

printf '\0' >> "$frontend/index.scip"
assert_partial frontend "index digest changed"
cp "$tmp/frontend.fresh.scip" "$frontend/index.scip"

rm "$ts_manifest"
assert_partial frontend "index.scip.manifest.json"
cp "$tmp/frontend.fresh.manifest" "$ts_manifest"

node "$gate" check --config "$config"
