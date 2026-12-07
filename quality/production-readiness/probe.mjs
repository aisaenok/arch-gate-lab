import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtemp, mkdir, writeFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";

const gateRoot = path.resolve(".tools/arch-gate");
const load = name => import(pathToFileURL(path.join(gateRoot, "dist/src", name)).href);
const { loadConfig } = await load("config/load.js");
const { runCheck, runSnapshot } = await load("engine.js");
const { evaluateRules } = await load("core/engine.js");
const { diffSnapshots } = await load("core/snapshot.js");
const { analyzeTypeScriptRepository } = await load("analyzers/typescript.js");
const { analyzeJavaRepository } = await load("analyzers/java.js");
const { loadScipIndex } = await load("scip/index.js");
const root = await mkdtemp(path.join(tmpdir(), "arch-gate-readiness-"));
const observations = [];
const validContract = { openapi: "3.0.3", info: { title: "audit", version: "1" }, paths: { "/audit": { post: { operationId: "audit", responses: { "200": { description: "ok" } } } } } };
const contractRepo = { type: "openapi", root: ".", roles: ["contract"], openapi: "openapi.json" };
const methodRule = { id: "AUDIT", description: "only GET", scope: "check", select: { fact: "contract-operation" }, assert: [{ field: "method", equals: "GET" }] };
const gateStatus = result => result.status;
async function config(name, repositories, rules) {
  const file = path.join(root, name + ".json");
  await writeFile(file, JSON.stringify({ repositories, rules }));
  return loadConfig(file);
}
function report(id, expected, actual, evidence) {
  const observation = { id, expected, actual, matchesExpectation: expected === actual, evidence };
  observations.push(observation);
  console.log("AUDIT " + JSON.stringify(observation));
}
try {
  const api = path.join(root, "openapi.json");
  await writeFile(api, JSON.stringify(validContract));
  const strict = await config("strict", { contract: contractRepo }, [methodRule]);
  assert.equal(gateStatus(await runCheck(strict)), "fail");
  try {
    const bad = await config("scope", { contract: contractRepo }, [{ ...methodRule, scope: "chek" }]);
    const result = await runCheck(bad);
    report("config-invalid-scope", "error", result.status, result);
  } catch (error) {
    report("config-invalid-scope", "error", "error", String(error));
  }

  await writeFile(api, "{}");
  try {
    const result = await runCheck(strict);
    report("openapi-invalid-document", "error-or-partial", result.status === "partial" ? "error-or-partial" : result.status, result);
  } catch (error) {
    report("openapi-invalid-document", "error-or-partial", "error-or-partial", String(error));
  }

  await writeFile(path.join(root, "path-item.json"), JSON.stringify(validContract.paths["/audit"]));
  await writeFile(api, JSON.stringify({ ...validContract, paths: { "/audit": { $ref: "./path-item.json" } } }));
  try {
    const result = await runCheck(strict);
    report("openapi-external-path-ref", "fail-or-partial", ["fail", "partial"].includes(result.status) ? "fail-or-partial" : result.status, result);
  } catch (error) {
    report("openapi-external-path-ref", "fail-or-partial", "fail-or-partial", String(error));
  }

  const model = {
    repositories: {
      contract: { id: "contract", type: "openapi", root, roles: ["contract"], openapiFile: api },
      missing: { id: "missing", type: "openapi", root, roles: ["contract"], openapiFile: api }
    },
    relations: [], facts: [],
    evidence: [{ repositoryId: "contract", producer: "openapi", factKind: "contract-operation", status: "complete" }]
  };
  const missingEvidence = evaluateRules(model, [{ ...methodRule, select: { fact: "contract-operation", repositoryRoles: [{ field: "repositoryId", role: "contract" }] } }], "check");
  report("selector-missing-repository-evidence", "partial", missingEvidence.status, missingEvidence);

  const schema = type => ({ ...validContract, paths: {}, components: { schemas: { Request: { type: "object", properties: { value: { type } } } } } });
  await writeFile(api, JSON.stringify(schema("string")));
  const before = await runSnapshot(strict);
  await writeFile(api, JSON.stringify(schema("number")));
  const after = await runSnapshot(strict);
  const delta = diffSnapshots(before, after);
  const changed = delta.facts.added.length + delta.facts.removed.length > 0;
  report("openapi-schema-shape-diff", "changed", changed ? "changed" : "unchanged", delta.facts);

  const tsRoot = path.join(root, "frontend");
  await mkdir(path.join(tsRoot, "src"), { recursive: true });
  await writeFile(path.join(tsRoot, "package.json"), JSON.stringify({ name: "readiness-frontend", version: "1.0.0", type: "module" }));
  await writeFile(path.join(tsRoot, "tsconfig.json"), JSON.stringify({ compilerOptions: { target: "ES2022", module: "NodeNext", moduleResolution: "NodeNext", strict: true, lib: ["ES2022", "DOM"] }, include: ["src"] }));
  execFileSync("npm", ["install", "--no-save", "--ignore-scripts", "typescript@5.9.3"], { cwd: tsRoot, stdio: "inherit" });
  const tsConfig = await config("ts", { frontend: { type: "typescript", root: "frontend", roles: ["consumer"], sourceDir: "src", scipIndex: "index.scip" } }, [{
    id: "AUDIT", description: "no HTTP outside generated runtime", select: { fact: "http-call" }, assert: [{ field: "sourceGenerated", equals: true }]
  }]);
  const source = path.join(tsRoot, "src/audit.ts");
  async function index(code) {
    await writeFile(source, code);
    execFileSync("scip-typescript", ["index"], { cwd: tsRoot, stdio: "inherit" });
    return loadScipIndex(path.join(tsRoot, "index.scip"));
  }

  await index('export const send = () => fetch("/audit");\n');
  assert.equal((await runCheck(tsConfig)).status, "fail");
  const dynamicIndex = await index('const transport = "fetch" as const;\nexport const send = () => globalThis[transport]("/audit");\n');
  const dynamic = await analyzeTypeScriptRepository(tsConfig.repositories.frontend, { scipIndex: dynamicIndex });
  const dynamicResult = await runCheck(tsConfig);
  report("typescript-computed-fetch", "fail-or-partial", ["fail", "partial"].includes(dynamicResult.status) ? "fail-or-partial" : dynamicResult.status,
    { result: dynamicResult, calls: dynamic.facts.filter(fact => fact.kind === "http-call"), evidence: dynamic.evidence });

  const methodIndex = await index('export const send = (method: "GET" | "POST") => fetch("/audit", { method });\n');
  const method = await analyzeTypeScriptRepository(tsConfig.repositories.frontend, { scipIndex: methodIndex });
  const calls = method.facts.filter(fact => fact.kind === "http-call");
  report("typescript-dynamic-method", "unknown-or-partial", calls.some(fact => fact.operationKeyKnown === true) ? "known" : "unknown-or-partial", { calls, evidence: method.evidence });

  const javaRoot = path.join(root, "backend");
  await mkdir(javaRoot);
  await writeFile(path.join(javaRoot, "Controller.java"), 'import jakarta.ws.rs.GET;\nimport jakarta.ws.rs.Path;\n@Path(Controller.BASE)\npublic class Controller { public static final String BASE = "/actual"; @GET public String get() { return "ok"; } }\n');
  const javaConfig = await config("java", { backend: { type: "java", root: "backend", roles: ["provider"], sourceDirs: ["."], frameworks: ["jax-rs"] } }, []);
  const java = await analyzeJavaRepository(javaConfig.repositories.backend);
  const endpoints = java.facts.filter(fact => fact.kind === "backend-endpoint");
  report("java-constant-path", "correct-or-partial",
    java.evidence.some(item => item.status !== "complete") || endpoints.some(fact => fact.path === "/actual") ? "correct-or-partial" : "incorrect-complete", java);

  await writeFile(path.resolve("readiness-observations.json"), JSON.stringify(observations, null, 2) + "\n");
  console.log(`Observed ${observations.filter(item => !item.matchesExpectation).length} deviations across ${observations.length} probes. This diagnostic is not an enforcement test.`);
} finally {
  await rm(root, { recursive: true, force: true });
}
