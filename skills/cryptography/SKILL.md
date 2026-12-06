---
name: cryptography
description: >-
  Implement or review encryption, AEAD, password hashing, signatures, key derivation, TLS trust, certificates, randomness, KMS/HSM and key management. For PQC migration use the PQC skill.
metadata:
  version: "4.0.1"
---

# Cryptography

## When to use

Use when the cryptographic property or key lifecycle itself is in question. For quantum-specific migration prefer post-quantum-cryptography if available; avoid loading both for a narrow issue.

Select the required security property and a maintained protocol/provider, not a fashionable primitive. Do not invent cryptographic protocols or replace sound cryptography without evidence. Use synthetic keys in local tests; never disclose real keys, secrets or plaintext. Live key changes require authorization.

For explanation, design or review-only requests, do not edit project files. Use authorized isolated tests only when appropriate; report what was actually observed.

## Workflow

1. Identify the operation, data/identity being protected, adversary, trust boundary, key owner, protocol/format, provider and exact runtime version. Inspect call sites and effective configuration; a dependency or algorithm name is not proof of use.
2. Determine which properties are needed independently: confidentiality, integrity, identity authentication, replay resistance, password verification, key establishment or signature trust.
   Inspect the existing supported protocol and policy before adding dependencies.
   Verify current standards, errata, exact-version API docs and relevant provider security advisories, including runtime/OS backports and end-of-support where applicable.
   Record the source URL and the retrieval date for each claim you rely on; record each gap as `unverified: <what is missing>`; treat a recommendation with no dated source as unverified.
   If no suitable supported construction exists, report the blocker.
3. Choose the smallest supported change; implement only if requested.
   Before selecting or changing an encryption, password storage, signing, KDF, envelope or TLS trust construction, read the matching row in [implementation.md](references/implementation.md) for property-specific checks.
   Preserve required interoperability and security floors; version formats only when justified, with policy independent of untrusted metadata.
4. Design key lifecycle together with the operation: generation, storage and access, purpose separation, nonce/usage constraints, rotation, revocation, recovery, retirement and historical data.
   Do not confuse changing a key identifier, rewrapping a data key and re-encrypting ciphertext.
   For a migration, test existing records and backups before retiring keys.
   Distinguish routine rotation from compromise; revoke and investigate suspected exposure using the incident process.
5. Verify the actual property: relevant known-answer/conformance vectors where available, round trip, wrong key or identity, malformed or tampered inputs, policy rejection, and interoperability.
   Use authenticated decryption APIs correctly; do not consume unverified plaintext.
   For streaming formats verify chunk ordering, completeness and authentication as defined by the protocol.
   Check tests across restart/concurrency if nonce or state management is involved.
   Review failure behavior, logs and changes to trust or fallback.
   Do not disable checks to fix compatibility.

## Baseline floors

- **Randomness (unpredictability):** keys, salts and challenges require a CSPRNG: `crypto/rand` (Go), `SecureRandom` (.NET), `BCryptGenRandom` (Windows CNG), `getrandom(2)` (Linux). `CryptGenRandom` is deprecated — Microsoft: "This API is deprecated. New and existing software should start using Cryptography Next Generation APIs" — so do not use it in new code. Never use a `rand()`-class source, `Math.random()`, a timestamp, a process ID or an unseeded PRNG for these values: the value becomes guessable, and with it the key, the salt's protection or the challenge. Never accept a user-supplied seed without an approved KDF deriving key material from it.
- **Nonce/IV uniqueness:** a nonce need not be unpredictable; it must not repeat under the same key. The requirement is per construction, and its failure mode is keystream reuse:
  - GCM: 96-bit IV; never repeat under a given key (SP 800-38D §8, §8.2); at most 2^32 encryption invocations per key (§8.3, unless only 96-bit deterministic IVs are used, where the invocation-field length bounds invocations instead); never use a fixed all-zero IV, since every message then reuses it. Failure mode: a repeated IV reuses the keystream, enables forgery and can expose the authentication key.
  - ChaCha20-Poly1305: 96-bit nonce, different for each invocation with the same key (RFC 8439 §2.8); the nonce MUST be unique per invocation with the same key and MUST NOT be randomly generated, and a counter is the intended construction (RFC 8439 §2.6). Failure mode: a repeated nonce reuses the keystream and exposes the XOR of the plaintexts.
  - AES-CTR: the counter value must not repeat for a given key (SP 800-38A §6.5 and Appendix B). Failure mode: a repeated counter reuses the keystream and exposes plaintext XOR.
  A random nonce is acceptable only when it comes from a CSPRNG and you can show that no collision occurs under the same key. Uniqueness, not randomness, is the property; random generation alone proves nothing.
- **Protocol state:** some constructions carry explicit state — a sequence number, a counter, an invocation field. The requirement is on that state: persisted across restart, shared correctly across workers, never rewound or repeated after failure. Failure mode: state reset or duplicated across workers silently repeats nonces.
- **TLS:** default to TLS 1.3; support TLS 1.2 only where compatibility requires it, with AEAD cipher suites. Disable TLS 1.0 and TLS 1.1 and every SSL version. Set the minimum version explicitly and verify the effective policy on each termination boundary.
- **Signatures:** prefer Ed25519, ECDSA P-256 and RSA-PSS. Treat RSASSA-PKCS1-v1_5 as legacy for new signing: NIST IR 8547 approves it for signature verification, not for signature generation. Keep it only where an existing trust path requires it, and confirm current algorithm status, exact provider support and peer requirements before selecting.

## Finish

Report operation, chosen profile/provider/version, key lifecycle impact, evidence, actual test results, unresolved assumptions and every `unverified:` item. Distinguish capability, configuration and observed behavior. When policy requires FIPS validation, verify the exact module, operational environment and approved service; standard algorithm support is insufficient. Use post-quantum-cryptography if available for quantum exposure and migration; do not automatically change all symmetric encryption or password hashing.

Sources: [NIST SP 800-38D](https://csrc.nist.gov/pubs/sp/800/38/d/final), [NIST SP 800-38A](https://csrc.nist.gov/pubs/sp/800/38/a/final), [RFC 8439](https://www.rfc-editor.org/info/rfc8439), [NIST key management](https://csrc.nist.gov/projects/key-management), [OWASP Cryptographic Storage](https://cheatsheetseries.owasp.org/cheatsheets/Cryptographic_Storage_Cheat_Sheet.html), [OWASP Transport Layer Security](https://cheatsheetseries.owasp.org/cheatsheets/Transport_Layer_Security_Cheat_Sheet.html), [NIST IR 8547](https://csrc.nist.gov/pubs/ir/8547/final), [BCryptGenRandom](https://learn.microsoft.com/en-us/windows/win32/api/bcrypt/nf-bcrypt-bcryptgenrandom), [CryptGenRandom (deprecated)](https://learn.microsoft.com/en-us/windows/win32/api/wincrypt/nf-wincrypt-cryptgenrandom), and the normative protocol and provider documentation.

## Example

Example: a valid AEAD round trip with a reused nonce is not enough. Establish the mode-specific nonce requirements, state persistence and key limits; verify tampered records are rejected before use. A fresh random nonce per message is not evidence of the uniqueness requirement: show that no nonce repeats under the key, across restarts and workers.
