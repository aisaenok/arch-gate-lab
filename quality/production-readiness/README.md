# Production readiness review — 2026-12-07

Audited gate revision: [a615eab65c5bb6119ec07bb0069daf14884b83b5](https://github.com/aisaenok/arch-gate/tree/a615eab65c5bb6119ec07bb0069daf14884b83b5).

Verdict: **advisory pilot only; not ready for mandatory blocking rollout**. The previously merged functional tests pass, but the adversarial audit found gaps in fail-closed behavior. This is a targeted review, not a comprehensive security audit or production workload benchmark.

## Reproduce

Run the [audit workflow](../../.github/workflows/production-readiness-audit.yml). It builds the pinned gate revision, installs the real TypeScript SCIP indexer, and executes `probe.mjs`. The [initial run](https://github.com/aisaenok/arch-gate-lab/actions/runs/47759556583) records evidence in the JSON artifact. Its success means probes executed, not that the gate passed a readiness criterion.

## Observations

| Probe | Desired | Observed | Priority |
| --- | --- | --- | --- |
| config-invalid-scope | Error | PASS | P0 |
| openapi-invalid-document | Error or PARTIAL | PASS | P0 |
| openapi-external-path-ref | FAIL or PARTIAL | PASS | P0 |
| selector-missing-repository-evidence | PARTIAL | PASS | P0 |
| typescript-computed-fetch | FAIL or PARTIAL | PASS, no HTTP facts, complete evidence | P0 |
| typescript-dynamic-method | Unknown operation or PARTIAL | GET /audit, known, complete evidence | P0 |
| java-constant-path | Actual path or PARTIAL | GET /, complete evidence | P0 |
| openapi-schema-shape-diff | Change detectable | Empty fact delta | P1 / scope limitation |

The missing repository evidence probe constructs an incomplete model directly; the other gate PASS probes use actual config/analyzer paths. The dynamic method and Java probes establish incorrect facts, not an end-to-end passing policy result. Shape diff is a known limitation of the current fact schema; it matters if contract changes are used for impact decisions.

## Remediation order

1. **Fail-closed configuration and evaluation.** Reject malformed/unknown DSL fields and operators, invalid scopes, duplicate rule IDs, and invalid types. Validate intended check policy presence in enforcing CI. Account for all expected repository/fact producer pairs (including absent evidence), without requiring impossible producers. Preserve partial gaps through baseline and explain. Turn corresponding probes into blocking regressions.
2. **TypeScript semantic honesty.** Distinguish proven non-transport from unknown transport-capable expressions; support statically provable aliases/accesses and report unresolved cases as partial. Never default an explicit dynamic HTTP method/config to GET. Review malformed/unsupported tsconfig and ignored source coverage. Preserve real SCIP identity and use the checker only for execution/type semantics.
3. **Contract and Java input semantics.** Validate the supported OpenAPI document profile; resolve supported local references or report unresolved/unsupported cases as partial. No uncontrolled network fetch. Validate JAX-RS annotation identity and literal/constant path resolution; never invent a path. Explicitly require Java SCIP when claiming inherited/cross-repository endpoint coverage. Cover recursive source discovery errors.
4. **Contract shape/change semantics.** Add normalized operation/schema fingerprints only after defining which wire-level changes are relevant, including reference relationships. Until then Diff/Impact must not claim complete contract-change coverage.
5. **Reproducible, trusted integration.** Gate has no checked-in npm lockfile or direct CI workflow at the audited revision. Use lockfiles, npm ci, exact tool/indexer versions and protected versioned distribution. A trusted gate version, policy and baseline must be used on untrusted changes. Require current SCIP inputs and explicit repository revision manifests; reject paths escaping trusted roots or symlink aliases. Distinguish check exit 0/1/2/3 and block nonzero in enforcing jobs. Protect baseline changes and prune unused allowances. Restrict CI artifact access as facts can contain internal API paths and names.

## Pilot acceptance

- P0 probes become ordinary green regression tests, with positive controls and false-positive checks.
- Exercise the actual frontend-generated-runtime / OpenAPI / Java integration at a fixed tuple of repository revisions. Scope membership via explicit repository relations; don't infer cross-provider relationships from operation keys alone.
- Confirm source roots, toolchain inputs, generated directories and dependency closure; collect freshness and coverage diagnostics.
- Run in advisory mode first, inspect false positives and false negatives manually, measure full wall time and peak memory including SCIP generation and freshness hashing on representative repositories.
- Enable blocking only for a documented supported policy profile, after owners have reviewed coverage limitations, policy changes and baseline.
- Treat unmodeled contract shape/body changes as outside the supported guarantees unless explicitly addressed.

No production implementation was changed by this review. The audit is an evidence-producing diagnostic, not a CI quality gate. Do not retain known deviations as accepted behavior when implementing remediation.
