# Discovery and prioritization

Start with filenames, not secret-bearing line dumps. If Git is available, `git ls-files` identifies tracked files; `git grep -ilE 'ML.?KEM|ML.?DSA|SLH.?DSA|FN.?DSA|Falcon|HQC|Kyber|Dilithium|RSA|ECDH|ECDSA|Ed25519|X25519|TLS|KMS|HSM'` gives candidate paths only. Scope to relevant source and config paths where practical. These commands miss untracked/generated files, vendor systems, dynamic config and transitive dependencies; inspect those separately when authorized. Never paste secrets into reports. Open relevant files locally and cite sanitized locations.

Inspect actual call sites and providers behind libraries; identify every TLS termination and re-encryption hop, signing verifier and trust anchor, envelope key wrapping, backups/archives, build signing and long-lived devices as applicable. Record runtime versions and peer compatibility. Do not mistake algorithm names in tests, documentation or dependencies for production use. Search by API and protocol usage too (e.g. signing/verification, TLS config, KMS key types, certificate chains, SSH, JWT/JWS, backup formats); aliases and externally managed boundaries often contain no recognizable algorithm names. Do not call the inventory complete without a declared scope and evidence for each boundary.

Record a draft or unpublished algorithm as unavailable, not as ready. FN-DSA (FIPS 206) and HQC-KEM (FIPS 207) are not published standards and must not be deployed. Confirm current standard status, published errata and transition guidance (NIST IR 8547) before naming a target profile.

## Inventory template (one row per operation/boundary)

| Asset / owner | Boundary / environment | Operation | Algorithm / provider / version | Evidence | Confidentiality or trust lifetime | Quantum exposure | Runtime status | Next action |
|---|---|---|---|---|---|---|---|---|

Evidence level: observed, configured-only, capability-only, or unknown. Separately record policy outcome: meets, does-not-meet, unknown, or not-applicable. Record scope/coverage gaps. For a machine-readable CBOM use the project's supported CycloneDX schema/version and validate it; this table is not a formal CBOM.

## Prioritize

- Current exploitable weakness and future quantum exposure are separate dimensions. Prioritize urgent current risks where warranted.
- Recorded classical public-key exchanges may be decrypted later by a sufficiently capable quantum computer, including recorded classical ephemeral DH exchanges. Compare confidentiality lifetime plus migration lead time to plausible threat horizons without pretending to predict a quantum date.
- Signing risk concerns future forgery and trust longevity: firmware/boot roots, package signing, CAs, archives, offline devices. Map who verifies, how they update, and trusted timestamps where relevant.
- Symmetric encryption can still be exposed through vulnerable key wrapping or key management. Inventory both data and wrapping keys; do not conflate encrypted storage and transport.
- Include migration dependencies, vendor lead time, data retention and recovery obligations. Assign priorities with rationale rather than false numerical precision.

Sources: NIST migration resources https://pages.nist.gov/nccoe-migration-post-quantum-cryptography/ ; transition guidance https://csrc.nist.gov/pubs/ir/8547/final . Recheck status and applicable jurisdiction; these are not universal legal deadlines.
