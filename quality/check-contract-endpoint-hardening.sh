#!/usr/bin/env bash
set -euo pipefail

root="$PWD"
gate="$root/.tools/arch-gate/dist/src/index.js"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/arch-gate.json" <<'JSON'
{
  "repositories": {
    "contract": {"type":"openapi","root":".","roles":["contract"],"openapi":"openapi.json"}
  },
  "rules": [{
    "id":"AUDIT","description":"only GET","scope":"check",
    "select":{"fact":"contract-operation"},
    "assert":[{"field":"method","equals":"GET"}]
  }]
}
JSON

check() {
  local expected="$1" status=0
  node "$gate" check --config "$tmp/arch-gate.json" --format json > "$tmp/result.json" 2> "$tmp/error" || status=$?
  cat "$tmp/result.json" "$tmp/error"
  test "$status" -eq "$expected"
}

printf '%s\n' '{}' > "$tmp/openapi.json"
check 2
grep -q 'OpenAPI' "$tmp/error"

cat > "$tmp/openapi.json" <<'JSON'
{"openapi":"3.1.0","info":{"title":"Audit","version":"1"},"paths":{"/audit":{"$ref":"./external.json"}}}
JSON
printf '%s\n' '{"post":{"operationId":"audit","responses":{"200":{"description":"OK"}}}}' > "$tmp/external.json"
check 3
node --input-type=module - "$tmp/result.json" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const result = JSON.parse(readFileSync(process.argv[2], "utf8"));
assert.equal(result.status, "partial");
assert.ok(result.gaps.some(gap => gap.fact === "contract-operation" && gap.message.includes("external Path Item reference")));
JS

cat > "$tmp/openapi.json" <<'JSON'
{"openapi":"3.1.0","info":{"title":"Audit","version":"1"},"paths":{"/audit":{"$ref":"#/components/pathItems/Audit"}},"components":{"pathItems":{"Audit":{"post":{"operationId":"audit","responses":{"200":{"description":"OK"}}}}}}}
JSON
check 1
node --input-type=module - "$tmp/result.json" <<'JS'
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const result = JSON.parse(readFileSync(process.argv[2], "utf8"));
assert.equal(result.status, "fail");
assert.equal(result.violations.length, 1);
assert.equal(result.gaps.length, 0);
JS

mkdir "$tmp/backend"
cat > "$tmp/backend/Controller.java" <<'JAVA'
import jakarta.ws.rs.GET;
import jakarta.ws.rs.Path;
@Path(Controller.BASE)
public class Controller {
  static final String BASE = "/actual";
  @GET public String get() { return "ok"; }
}
JAVA
node --input-type=module - "$tmp/backend" <<'JS'
import assert from "node:assert/strict";
import { writeFile } from "node:fs/promises";
import path from "node:path";
import { analyzeJavaRepository } from "./.tools/arch-gate/dist/src/analyzers/java.js";
import { evaluateRules } from "./.tools/arch-gate/dist/src/core/engine.js";
const root = process.argv[2];
const repository = { id:"backend", type:"java", root, roles:["provider"], sourceDirs:[root], frameworks:["jax-rs"] };
const rules = [{ id:"JAVA", description:"only expected endpoint paths", select:{fact:"backend-endpoint"}, assert:[{field:"path",equals:"/actual"}] }];
async function check(status, facts) {
  const analysis = await analyzeJavaRepository(repository);
  const result = evaluateRules({repositories:{backend:repository},relations:[],...analysis},rules,"check");
  console.log(JSON.stringify({analysis,result},null,2));
  assert.equal(result.status,status);
  assert.deepEqual(analysis.facts.map(fact=>fact.operationKey),facts);
}
await check("partial", []);
await writeFile(path.join(root,"Controller.java"), 'import jakarta.ws.rs.GET;\nimport jakarta.ws.rs.Path;\n@Path("/actual")\npublic class Controller { @GET public String get() { return "ok"; } }\n');
await check("pass", ["GET /actual"]);
JS
