# SCIP performance benchmark

Run on a prepared lab checkout with compiled arch-gate in `.tools/arch-gate` and the real frontend/backend `index.scip` files generated (see the workflow):

```sh
bash quality/scip-benchmark/run.sh scip-benchmark.json
```

The workflow creates fresh real indexes and reports environment metadata, median/min/max of five measured runs after warm-up, operations per sample, and retained heap/RSS deltas for index decoding. GC runs outside the timed interval. The heap deltas describe retained index memory, not peak memory or total process memory.

Cases:

- real TypeScript and Java binary reads and decode/map construction;
- real TypeScript exact-range symbol lookups;
- synthetic indexes with 1k, 10k and 100k occurrences;
- dense single-file lookup with 100, 1k and 10k occurrences;
- workspace definition lookup with 1, 5, 20 and 50 logical repositories (half hits, half misses);
- end-to-end gate check on the small lab fixture.

Synthetic input is deterministic and measures scaling in isolation; it does not represent a production codebase or real indexer timing. Freshness manifests are not enabled for these baseline cases. The benchmark checks result correctness, but has no hard timing thresholds on shared CI runners. Keep the JSON artifact for comparisons on equivalent hardware and Node versions.

## Range lookup comparison

The workflow checks out a fixed pre-optimization baseline and the candidate on the same runner. Both use the same generated real index files and deterministic synthetic workloads. The dense cases now include the first lookup (fresh index, parse excluded), the full first pass across distinct ranges, warm lookups with distributed ranges, and warm 50% misses. Retained heap delta for the first lookup is reported separately from decode memory; small or negative deltas can be GC noise. No timing threshold is enforced. The baseline and candidate run sequentially, not in alternating order; this is a controlled comparison, not a statistically rigorous cross-machine performance claim.

`scip-benchmark-comparison.json` contains paired medians and speedup ratios. The benchmark remains intentionally independent of index freshness hashing.
