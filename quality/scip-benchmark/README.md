# SCIP performance benchmark

Run on a prepared lab checkout with compiled arch-gate in `.tools/arch-gate` and the real frontend/backend `index.scip` files generated (see the workflow):

```sh
node --expose-gc quality/scip-benchmark/run.mjs scip-benchmark.json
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
