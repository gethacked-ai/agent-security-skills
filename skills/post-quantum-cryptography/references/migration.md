# Migration and rollout

Do not rewrite all cryptography at once. Check the final NIST IR 8547 (October 2026) and applicable sector/jurisdiction policy; transition guidance is not itself a universal legal deadline. A target must be a published standard with a supported profile and provider; FN-DSA (FIPS 206) and HQC-KEM (FIPS 207) are not published and are not valid targets. For each prioritized operation, record current profile, supported target, owners, peer/vendor dependencies, policy floor, and acceptance/rollback criteria. Prefer an existing provider/configuration boundary; introduce purpose-specific interfaces only where they solve a real migration problem. Use explicit allowlisted, authenticated format/version metadata supported by the protocol; never let untrusted metadata bypass minimum policy.

| Phase | Exit evidence |
|---|---|
| Inventory | Scoped operations, actual boundaries, unknowns, owner |
| Design | Supported target profile, compatibility matrix, security property, decision record |
| Pilot | Correctness, negative and interoperability tests; actual negotiated/verified property |
| Rollout | Authorized staged changes, representative metrics, monitored fallback/failure, recovery test |
| Enforce | Policy floor verified; exceptions scoped, owned and expiring |
| Retire | Required reads/verifiers/recovery remain functional, old keys removed only under authorized lifecycle policy |

## Migration traps

- Rewrapping an existing data key is different from generating a new data key and re-encrypting data. Neither retroactively protects historical copies containing ciphertext and an old vulnerable wrapped key if that wrapping can later be broken. Consider whether the old data key itself may be recovered; rewrapping without replacing that key may leave future ciphertext exposed under that same key. Include backups, replicas and exports. Use resumable, idempotent migrations; verify integrity and restoration before retiring keys.
- Update verifiers and trust distribution before requiring new signatures. Consider firmware size constraints, offline clients, historical signature validation, revocation, secure boot and signed recovery updates.
- For TLS/network migration test intermediaries, fragmentation/MTU, handshake latency and size, memory, CPU and constrained clients. Measure rather than invent thresholds. Verify negotiation under normal and failure paths, not just a happy-path test.
- Rollback may not silently weaken protection below the agreed floor. If no approved secure rollback exists, stop and escalate. Keep approved compatibility exceptions explicit and observable.
- Separate approval and deployment from authoring a patch. Independent cryptographic review is appropriate for new profiles or high-assurance changes. A plan or passing test does not certify production security.

References: [NIST IR 8547](https://csrc.nist.gov/pubs/ir/8547/final); NIST NCCoE https://pages.nist.gov/nccoe-migration-post-quantum-cryptography/ ; NIST crypto agility guidance https://csrc.nist.gov/pubs/cswp/39/upd1/considerations-for-achieving-crypto-agility/final . Check current status and errata.
