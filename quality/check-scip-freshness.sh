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
import { existsSync, readFileSync, readdirSync, realpathSync, writeFileSync } from "node:fs";
import path from "node:path";
import os from "node:os";
import { parse, stringify } from "yaml";
const [root, target] = process.argv.slice(2);
const config = parse(readFileSync(path.join(root, "arch-gate.yml"), "utf8"));
// npm workspaces hoist dependencies to the workspace root.
const frontend = path.join(root, "apps/frontend");
const modules = path.join(root, "node_modules");
const packages = readdirSync(modules, { withFileTypes: true })
  .filter(entry => !entry.name.startsWith("."))
  .flatMap(entry => entry.name.startsWith("@") && entry.isDirectory()
    ? readdirSync(path.join(modules, entry.name), { withFileTypes: true })
        .map(child => path.join(modules, entry.name, child.name))
    : [path.join(modules, entry.name)])
  .map(file => realpathSync(file))
  .filter(file => file.startsWith(modules + path.sep))
  .map(file => path.relative(frontend, file));
const workspaceInputs = ["package.json", "package-lock.json"]
  .map(name => path.join(root, name))
  .filter(file => existsSync(file))
  .map(file => path.relative(frontend, file));
config.repositories.frontend.scipFreshness = {
  manifest: "index.scip.manifest.json",
  inputs: ["src", "scenarios", "tsconfig.json", "package.json", ...workspaceInputs, ...packages]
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

# Test a strict CI manifest with the real indexed lab checkout and approved policy bytes.
node --input-type=module - "$config" "$tmp/ci-manifest.json" <<'JS'
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
const [config, manifest] = process.argv.slice(2);
const head = execFileSync("git", ["rev-parse", "HEAD"], { encoding: "utf8" }).trim();
writeFileSync(manifest, JSON.stringify({
  version: 1,
  configSha256: createHash("sha256").update(readFileSync(config)).digest("hex"),
  baselineSha256: null,
  repositories: { frontend: head, backend: head, contracts: head },
  requiredCheckRules: ["API001","API002","API003","API004","API005","API006","API007"]
}));
JS
node "$gate" ci-check --config "$config" --manifest "$tmp/ci-manifest.json" > "$tmp/ci-result.json"
node --input-type=module - "$tmp/ci-result.json" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const value = JSON.parse(readFileSync(process.argv[2],"utf8"));
assert.equal(value.result.status,"pass");
assert.deepEqual(value.coverage,[]);
JS
printf '\\0' >> "$frontend/index.scip"
status=0
node "$gate" ci-check --config "$config" --manifest "$tmp/ci-manifest.json" > "$tmp/ci-result.json" || status=$?
test "$status" -eq 3
node --input-type=module - "$tmp/ci-result.json" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const value = JSON.parse(readFileSync(process.argv[2],"utf8"));
assert.equal(value.result.status,"partial");
assert.ok(value.coverage.some(issue=>issue.includes("index digest changed")));
JS
# Recreate trusted freshness evidence before continuing existing regressions.
node "$gate" scip-index --config "$config" --repository frontend -- scip-typescript index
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
