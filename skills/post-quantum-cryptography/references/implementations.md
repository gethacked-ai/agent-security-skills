# Implementation pins and key sizes

`profiles.md` decides the operation and the candidate algorithm. This file records the concrete primitive-and-library pin for each job, the sizes a migration plan is measured against, and the durability rules that decide how soon the change is needed. Every pin below is a starting point to verify at use time, not evidence that a deployed stack already has it. For TLS runtime capability, Go and OpenSSL, read `tls.md`; for sequencing and rollout, read `migration.md`.

## Per-job primitive and library

| Job | Primitive | Library to reach for | Why |
|---|---|---|---|
| Signatures — capability tokens, audit records, anything a third party verifies | ML-DSA (FIPS 204), hedged (randomized) signing | Rust: RustCrypto `ml-dsa`, pure Rust, no C toolchain — its `Signer` trait uses the optional deterministic variant, so request randomized signing (`sign_randomized`) explicitly; OpenSSL 3.5 `EVP_SIGNATURE-ML-DSA` is randomized by default | Shor's algorithm breaks the classical alternatives outright, not probabilistically; the risk that is left sits in the implementation, so hedge |
| During the transition | Hybrid: ML-DSA **and** the classical signature, both halves required to verify | Compose at the protocol layer; use the protocol-defined combiner, do not invent one | A verifier that knows only the classical half still checks that half, and the classical half stays cheap to verify today |
| Key exchange — anything off the box, a phone client, a bridge | X25519MLKEM768 | Rust: `rustls` 0.23 with the aws-lc-rs provider is the usual path for this group; Chrome and Cloudflare ship BoringSSL-based stacks that negotiate the same group | A classical-only handshake is harvest-now-decrypt-later |
| Hashing a chain, a digest, a content address | SHA3-256 / SHA3-512, or SHA-384 | Any SHA-3 implementation already in the target language | SHA-256 survives quantum collision search at roughly 2^85, so it is not urgent — but a chain is a long-lived artefact and SHA3 costs nothing |
| Symmetric | AES-256, unchanged | Standard provider AES | Grover only halves a key: 128 bits left |
| AEAD | AES-256-GCM or ChaCha20-Poly1305, unchanged | Standard provider AEAD with a nonce-unique construction | Same reasoning; the mode and the nonce lifecycle, not the key, are the risk |

The symmetric and AEAD rows mean *unchanged*, not *unexamined*. Confirm nonce uniqueness, key separation and wrapping lifecycle as the high-value checks in `profiles.md` require.

## ML-DSA key and signature sizes (FIPS 204)

| Parameter set | Public key | Signature |
|---|---|---|
| ML-DSA-44 | 1312 bytes | 2420 bytes |
| ML-DSA-65 | 1952 bytes | 3309 bytes |
| ML-DSA-87 | 2592 bytes | 4627 bytes |

Take these from the standard and the provider's own encoding, not from a summary. Budget token, certificate and message sizes against them before fixing a parameter set; a size that does not fit the format is a design constraint, not a rounding error. Hedged and deterministic signing produce the same sizes; the mode changes the signing procedure, not the encoding.

## Rules that are easy to get wrong

1. **A primitive we inherit is a primitive we have to migrate.** Check the dependency's own crypto before composing it: an Ed25519 capability token inside a library is a debt we own the day we depend on it — and if that library's edge fails open as well, that is a second debt.
2. **Never claim a property we do not have.** A hybrid signature is post-quantum **and** classical. A SHA-256 chain is quantum-tolerant, not post-quantum. Say the true sentence; the false one is worse than no claim, because it is believed.
3. **The long-lived artefact decides the urgency, not the algorithm's fame.** A capability token that expires in minutes is not a 2045 problem. A receipt, a chain or an archive is — and the day the first such artefact exists, the corpus starts ageing. Migrate before the first one exists, not after.

## Verification and receipt requirements

- Any third party must be able to verify **without our binary and without our secret** — so the verification path needs the same PQ primitive, in the same language the verifier is written in. A verifier that needs our toolchain is not a verifier; it is a dependency, and it inherits the trust we were trying to remove.
- Record in the receipt which primitive signed it, at which parameter set, and whether signing was hedged or deterministic, so a reader in 2045 knows what to check.
- Update verifiers and trust distribution before requiring new signatures; see `migration.md`.

## Sources to verify at use time

- FIPS 204 https://csrc.nist.gov/pubs/fips/204/final (parameter sets, key and signature sizes, hedged signing, errata spreadsheet)
- RustCrypto `ml-dsa` https://docs.rs/ml-dsa — check the advisories for the version you pin: CVE-2026-22705 (timing side channel in decomposition) and CVE-2026-24850 (verification accepted signatures with repeated hint indices). The crate's README states it has never been independently audited.
- OpenSSL 3.5 `EVP_SIGNATURE-ML-DSA` https://docs.openssl.org/3.5/man7/EVP_SIGNATURE-ML-DSA/ (randomized by default; deterministic is opt-in)
- `rustls` 0.23 https://docs.rs/rustls/0.23 (provider backends and supported groups)
- Hybrid framework: https://www.rfc-editor.org/info/rfc9954

Check the exact release notes of the library you pin. Do not record a vendor's version as the source of a property; record the group or parameter set and the standard it implements.
