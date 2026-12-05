# Cryptographic profiles and implementation decisions

Select by operation, not by algorithm fashion. Check the current protocol profile, parameter set, provider/version, compliance policy, peers and errata before editing.

| Operation | Candidate | Reject this inference |
|---|---|---|
| Key establishment | ML-KEM (FIPS 203); approved hybrid profile where appropriate | Raw KEM = authenticated encryption |
| Digital signature | ML-DSA (FIPS 204): ML-DSA-44 (128-bit, category 2 with a strong RBG), ML-DSA-65 (192-bit, category 3), ML-DSA-87 (256-bit, category 5); or SLH-DSA (FIPS 205) when appropriate. Sign hedged, not deterministic — pins in [implementations.md](implementations.md) | KEM = signature; signature = trusted identity without trust binding |
| Network TLS | Standardized hybrid TLS group supported by actual peers | Hybrid group = PQ certificate chain |
| Data encryption | Approved AEAD, e.g. AES-256-GCM where suitable; established envelope scheme | Replace sound symmetric encryption just because PQC is requested |
| Password storage | Established password hashing with benchmarked parameters | Encrypt passwords with a KEM |

The candidate set is not exhaustive. For the concrete primitive-and-library pin per job, the ML-DSA key and signature sizes, and the durability and receipt rules, read [implementations.md](implementations.md). FN-DSA (Falcon) is assigned FIPS 206 and HQC-KEM to FIPS 207, and neither has been published as a final standard, so neither may be deployed. Treat both as unavailable until NIST publishes the standard and a supported provider, profile and validation exist.

For ML-KEM-512/768/1024, ML-DSA-44/65/87 and SLH-DSA parameter sets, follow the applicable protocol/policy; do not silently substitute one for another. Do not deploy pre-standard formats as though they are final standardized encodings. For KEM-based application encryption, use a supported standardized envelope construction specifying KDF, AEAD, context, recipient key binding and encodings. AEAD integrity and recipient confidentiality do not by themselves establish sender identity: if sender authentication is required, use the profile-defined authenticated mode or signature with independently trusted identity binding. Check replay and context separation where the application requires them. If no applicable mature implementation exists, state the gap; do not design a new protocol.

ML-DSA parameter sets differ in security category: ML-DSA-44 is 128-bit/category 2, ML-DSA-65 192-bit/category 3 and ML-DSA-87 256-bit/category 5, and ML-DSA-44's category is reduced to category 1 when the approved RBG provides less than 192 bits of security. NIST names a default parameter set for ML-KEM but no preferred ML-DSA set, so take the highest set the application can support. FIPS 204 makes hedged signing the default and says the deterministic variant should not be used on platforms where side-channel attacks are a concern: a library whose default signer is deterministic is a configuration decision, not an inherited default.

## High-value checks

- Verify random generation, key separation, purpose restrictions, allowed versions, nonce uniqueness and usage bounds for AEAD, and authentication before using plaintext. Use provider APIs rather than custom parsers and cryptography.
- For hybrid constructions, use the protocol-defined combiner and transcript/identity binding. If policy requires multiple signatures, do not accept partial success. Verify trusted keys, not just mathematical validity.
- ML-KEM uses implicit rejection for correctly sized ciphertext that fails its internal re-encryption check; malformed encodings/lengths may fail input validation. Do not require a raw validity bit; verify the enclosing authenticated protocol rejects invalid exchanges rather than requiring a visible decapsulation error. Avoid distinguishable failure signals and secret-dependent logs.
- Check known-answer/conformance vectors through provider-supported tooling when applicable. Add wrong-key, tampering, malformed-input and interoperability tests; a round trip alone proves neither security nor conformance.
- Provider provenance, updates, side-channel hardening, algorithm support, and validation are independent. If FIPS 140-3 is required, verify CMVP certificate, exact module and operational environment, approved mode and service against the module security policy.
- Verify the current errata (potential updates) spreadsheet and planning notes for the exact FIPS revision before relying on a parameter set; FIPS 203 and FIPS 204 both have published errata and planning notes. Checking published errata is part of selection, not an optional extra.

## Sources to verify at use time

- FIPS 203 https://csrc.nist.gov/pubs/fips/203/final (errata spreadsheet; Planning Note 2025-11-17)
- FIPS 204 https://csrc.nist.gov/pubs/fips/204/final (errata spreadsheet; Planning Note 2026-07-31 — editorial and conformance corrections, no new technical requirements)
- FIPS 205 https://csrc.nist.gov/pubs/fips/205/final
- FIPS 206 (FN-DSA) and FIPS 207 (HQC-KEM): not published; check status at https://csrc.nist.gov/Projects/post-quantum-cryptography/pqc-standards
- SP 800-227 https://csrc.nist.gov/pubs/sp/800/227/final
- CMVP https://csrc.nist.gov/projects/cryptographic-module-validation-program
- NIST IR 8547 (final 2026-10-27) https://csrc.nist.gov/pubs/ir/8547/final — transition timeline: quantum-vulnerable signatures deprecated after 2030, disallowed after 2035
- NIST statement on implications of recent research on cryptographic security (2026-12-03) https://www.nist.gov/pqc/nist-statement-implications-recent-research-cryptographic-security
- Cryptography Incident Review Group, Initial Assessment of Anthropic's Findings on Lattice Cryptography (2026-11-30) — an incident-review-group assessment, not a standard https://cirg.org/statements/1/
- Protocol registry, normative specifications and exact provider release docs for the target stack. Do not assume a final primitive standard implies a final integration profile.
