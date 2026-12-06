# Cross-repository JAX-RS metadata

The direct fixture verifies two Maven artifacts and two real SCIP indexes.
The chain fixture adds an intermediate Maven artifact that redeclares the
method without JAX-RS annotations and a concrete controller that implements it.

`ApplicationApi <- IntermediateApi <- ChainController`

The base artifact owns the endpoint annotations; only the backend is an API
provider. The gate must return PASS for the complete chain and PARTIAL (3)
when the base index is absent. Synthetic unit tests in arch-gate additionally
cover cycles, duplicate ancestor edges and conflicting metadata.

The fixture tests method implementation relationships, not general JAX-RS
annotation inheritance or runtime deployment.
