import assert from "node:assert/strict";
import { readFile, writeFile } from "node:fs/promises";

const baseline = JSON.parse(await readFile("scip-benchmark-baseline.json", "utf8"));
const candidate = JSON.parse(await readFile("scip-benchmark.json", "utf8"));
assert.deepEqual(candidate.environment, baseline.environment);
assert.equal(candidate.samples, baseline.samples);
assert.equal(candidate.rows.length, baseline.rows.length);
const rows = baseline.rows.map((before, i) => {
  const after = candidate.rows[i];
  assert.equal(after.name, before.name);
  assert.equal(after.scale, before.scale);
  assert.equal(after.operations, before.operations);
  return {
    name: before.name,
    scale: before.scale,
    operations: before.operations,
    baselineMs: before.medianMs,
    candidateMs: after.medianMs,
    speedup: after.medianMs > 0 ? +(before.medianMs / after.medianMs).toFixed(2) : null,
    baselineRetainedHeapDeltaMiB: before.retainedHeapDeltaMiB,
    candidateRetainedHeapDeltaMiB: after.retainedHeapDeltaMiB
  };
});
const comparison = { environment: baseline.environment, samples: baseline.samples, rows };
await writeFile("scip-benchmark-comparison.json", JSON.stringify(comparison, null, 2) + "\n");
console.log(JSON.stringify(comparison, null, 2));
if (process.env.GITHUB_STEP_SUMMARY) {
  const markdown = [
    "# Baseline vs candidate",
    "",
    "| Workload | Scale | Baseline ms | Candidate ms | Speedup | Baseline / candidate heap Δ MiB |",
    "|---|---|---:|---:|---:|---:|",
    ...rows.map(row => `| ${row.name} | ${row.scale} | ${row.baselineMs} | ${row.candidateMs} | ${row.speedup ?? "—"}x | ${row.baselineRetainedHeapDeltaMiB ?? "—"} / ${row.candidateRetainedHeapDeltaMiB ?? "—"} |`),
    "",
    "Cold lookup includes lazy range-index construction but excludes decoding. Positive heap deltas indicate additional retained memory."
  ].join("\n");
  await writeFile(process.env.GITHUB_STEP_SUMMARY, markdown + "\n", { flag: "a" });
}
