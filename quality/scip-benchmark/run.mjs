import assert from "node:assert/strict";
import { readFile, writeFile } from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { performance } from "node:perf_hooks";
import { pathToFileURL } from "node:url";
import { create, toBinary } from "@bufbuild/protobuf";
import { IndexSchema, SymbolRole } from "@scip-code/scip";

const root = process.cwd();
const gateRoot = path.resolve(process.env.ARCH_GATE_ROOT ?? ".tools/arch-gate");

const moduleAt = relative => import(pathToFileURL(path.join(gateRoot, "dist/src", relative)).href);
const { parseScipIndex } = await moduleAt("scip/index.js");
const { ScipWorkspace } = await moduleAt("scip/workspace.js");
const { resolveTypeScriptSymbolOccurrence } = await moduleAt("scip/typescript-resolution.js");
const { loadConfig } = await moduleAt("config/load.js");
const { runCheck } = await moduleAt("engine.js");

assert.ok(global.gc, "run Node with --expose-gc for retained heap measurements");
const samples = 5;
const rows = [];
const mib = bytes => Math.round(bytes / 1048576 * 100) / 100;

async function measure(name, scale, operations, fn, metadata = {}) {
  await fn(); // Warm-up, outside measured samples.
  const timings = [];
  for (let i = 0; i < samples; i++) {
    global.gc();
    const start = performance.now();
    await fn();
    timings.push(performance.now() - start);
  }
  timings.sort((a, b) => a - b);
  const median = timings[Math.floor(timings.length / 2)];
  rows.push({
    name, scale, operations, ...metadata,
    medianMs: +median.toFixed(3),
    minMs: +timings[0].toFixed(3),
    maxMs: +timings.at(-1).toFixed(3),
    microsecondsPerOperation: +(median * 1000 / operations).toFixed(3)
  });
}

function syntheticBytes(repository, documents, occurrencesPerDocument) {
  const data = create(IndexSchema, {
    documents: Array.from({ length: documents }, (_, d) => {
      const prefix = `scip-typescript npm bench-${repository} 1.0.0 src/\`doc-${d}.ts\`/`;
      const symbols = Array.from({ length: occurrencesPerDocument }, (_, o) => ({
        symbol: prefix + "value" + o + ".",
        displayName: "value" + o
      }));
      return {
        relativePath: `src/doc-${d}.ts`,
        symbols,
        occurrences: symbols.map((info, o) => ({
          range: [o, 0, 5], symbol: info.symbol, symbolRoles: SymbolRole.Definition
        }))
      };
    })
  });
  return toBinary(IndexSchema, data);
}

function countIndex(index) {
  return {
    documents: index.raw.documents.length,
    occurrences: index.raw.documents.reduce((n, d) => n + d.occurrences.length, 0),
    symbols: index.raw.documents.reduce((n, d) => n + d.symbols.length, index.raw.externalSymbols.length)
  };
}

async function parseBenchmark(name, scale, bytes) {
  global.gc();
  const baseline = process.memoryUsage();
  const index = parseScipIndex(bytes);
  global.gc();
  const memory = process.memoryUsage();
  const meta = {
    ...countIndex(index), indexMiB: mib(bytes.byteLength),
    retainedHeapDeltaMiB: mib(memory.heapUsed - baseline.heapUsed),
    rssDeltaMiB: mib(memory.rss - baseline.rss)
  };
  await measure(name, scale, 1, () => {
    const next = parseScipIndex(bytes);
    assert.equal(next.raw.documents.length, meta.documents);
  }, meta);
  return index;
}

function sourceRange(occurrence) {
  if (occurrence.typedRange.case === "singleLineRange") {
    const { line, startCharacter, endCharacter } = occurrence.typedRange.value;
    return { line, startCharacter, endCharacter };
  }
  if (occurrence.range.length === 3) {
    const [line, startCharacter, endCharacter] = occurrence.range;
    return { line, startCharacter, endCharacter };
  }
}

async function realLookup(index, name) {
  const probes = index.raw.documents.flatMap(document => document.occurrences
    .map(occurrence => ({ file: document.relativePath, range: sourceRange(occurrence), symbol: occurrence.symbol }))
    .filter(probe => probe.range && probe.symbol)).slice(0, 1000);
  assert.ok(probes.length);
  const expected = probes.map(probe => resolveTypeScriptSymbolOccurrence(index, probe.file, probe.range));
  for (let i = 0; i < probes.length; i++) {
    const resolution = expected[i];
    assert.ok(resolution.status === "found" ? resolution.symbol === probes[i].symbol :
      resolution.status === "ambiguous" && resolution.symbols.includes(probes[i].symbol));
  }
  const operations = 10000;
  await measure("real occurrence lookup", name, operations, () => {
    let count = 0;
    for (let i = 0; i < operations; i++) {
      const probe = probes[i % probes.length];
      if (resolveTypeScriptSymbolOccurrence(index, probe.file, probe.range).status !== "missing") count++;
    }
    assert.equal(count, operations);
  }, { distinctProbes: probes.length });
}

for (const [name, file] of [
  ["frontend", "apps/frontend/index.scip"],
  ["backend", "services/backend/index.scip"]
]) {
  const bytes = await readFile(file);
  await measure("real index read (warm filesystem)", name, 1, async () => {
    assert.equal((await readFile(file)).byteLength, bytes.byteLength);
  }, { indexMiB: mib(bytes.byteLength) });
  const index = await parseBenchmark("real index decode + maps", name, bytes);
  if (name === "frontend") await realLookup(index, name);
}

for (const docs of [10, 100, 1000]) {
  await parseBenchmark("synthetic index decode + maps", `${docs} x 100 occurrences`, syntheticBytes("parse", docs, 100));
}

function queryDense(index, line) {
  const result = resolveTypeScriptSymbolOccurrence(index, "src/doc-0.ts", { line, startCharacter: 0, endCharacter: 5 });
  assert.equal(result.status, "found");
  assert.ok(result.symbol.endsWith("value" + line + "."));
}

async function measureCold(name, scale, bytes, operations, fn) {
  // Parsing and GC happen before the timer, but each sample starts without a range cache.
  fn(parseScipIndex(bytes));
  const timings = [];
  for (let i = 0; i < samples; i++) {
    const index = parseScipIndex(bytes);
    global.gc();
    const start = performance.now();
    fn(index);
    timings.push(performance.now() - start);
  }
  timings.sort((a, b) => a - b);
  const median = timings[Math.floor(timings.length / 2)];
  rows.push({
    name, scale, operations,
    medianMs: +median.toFixed(3),
    minMs: +timings[0].toFixed(3),
    maxMs: +timings.at(-1).toFixed(3),
    microsecondsPerOperation: +(median * 1000 / operations).toFixed(3)
  });
}

for (const size of [100, 1000, 10000]) {
  const bytes = syntheticBytes("dense", 1, size);
  const scale = `${size} occurrences/file`;
  await measureCold("dense cold first lookup", scale, bytes, 1, index => queryDense(index, size - 1));
  await measureCold("dense cold full-document pass", scale, bytes, size, index => {
    for (let i = 0; i < size; i++) queryDense(index, i);
  });

  const index = parseScipIndex(bytes);
  global.gc();
  const before = process.memoryUsage().heapUsed;
  queryDense(index, size - 1);
  global.gc();
  const retainedHeapDeltaMiB = mib(process.memoryUsage().heapUsed - before);
  const operations = 1000;
  await measure("dense document occurrence lookup", scale, operations, () => {
    for (let i = 0; i < operations; i++) queryDense(index, (i * 97) % size);
  }, { retainedHeapDeltaMiB });

  await measure("dense mixed lookup (50% hits)", scale, operations, () => {
    let found = 0;
    for (let i = 0; i < operations; i++) {
      const line = i % 2 ? size + i : (i * 97) % size;
      const result = resolveTypeScriptSymbolOccurrence(index, "src/doc-0.ts", { line, startCharacter: 0, endCharacter: 5 });
      if (result.status === "found") found++;
    }
    assert.equal(found, operations / 2);
  });
}

for (const size of [1, 5, 20, 50]) {
  const entries = Array.from({ length: size }, (_, i) => ({
    repositoryId: "repo-" + i,
    repositoryRoot: path.join(root, "benchmark", "repo-" + i),
    index: parseScipIndex(syntheticBytes("repo-" + i, 1, 100))
  }));
  const workspace = new ScipWorkspace(entries);
  const targets = entries.map(entry => entry.index.raw.documents[0].symbols[99].symbol);
  const operations = 10000;
  await measure("federation definition lookup (50% hits)", `${size} repositories`, operations, () => {
    let found = 0;
    for (let i = 0; i < operations; i++) {
      const resolution = workspace.resolveDefinition(i % 2 ? "not-indexed" : targets[(i / 2) % size]);
      if (resolution.status === "found") found++;
    }
    assert.equal(found, operations / 2);
  });
}

const config = await loadConfig(path.join(root, "arch-gate.yml"));
await measure("end-to-end gate check", "lab Java + TypeScript + OpenAPI", 1, async () => {
  const result = await runCheck(config);
  assert.equal(result.status, "pass", JSON.stringify(result));
});

const report = {
  environment: { node: process.version, platform: process.platform, arch: process.arch, cpu: os.cpus()[0]?.model, logicalCpus: os.cpus().length, ramMiB: mib(os.totalmem()) },
  samples, rows
};
const output = process.argv[2] ?? "scip-benchmark.json";
await writeFile(output, JSON.stringify(report, null, 2) + "\n");
console.log(JSON.stringify(report, null, 2));
if (process.env.GITHUB_STEP_SUMMARY) {
  const markdown = [
    "# SCIP benchmark (informational): " + (process.env.ARCH_GATE_LABEL ?? "current"),
    "",
    `Node ${process.version}; ${report.environment.cpu}; ${samples} measured samples after warm-up.`,
    "",
    "| Workload | Scale | Median ms | Min / max ms | µs/op | Retained heap Δ MiB |",
    "|---|---|---:|---:|---:|---:|",
    ...rows.map(r => `| ${r.name} | ${r.scale} | ${r.medianMs} | ${r.minMs} / ${r.maxMs} | ${r.microsecondsPerOperation} | ${r.retainedHeapDeltaMiB ?? "—"} |`),
    "",
    "Real fixtures are small. Synthetic cases isolate scaling; timings are not production SLOs."
  ].join("\n");
  await writeFile(process.env.GITHUB_STEP_SUMMARY, markdown + "\n", { flag: "a" });
}
