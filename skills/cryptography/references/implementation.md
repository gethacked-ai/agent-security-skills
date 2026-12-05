# Property-specific implementation checks

Use only relevant sections. The exact protocol and deployed provider determine supported APIs and parameters.

| Operation | Check before implementation | Verification |
|---|---|---|
| AEAD data encryption | Use supported authenticated encryption; enforce the selected mode’s nonce requirements (GCM: 96-bit IV, never repeated under a given key, at most 2^32 encryption invocations and at most 2^32 distinct plaintext-AAD pairs per key; ChaCha20-Poly1305: a 96-bit nonce that is different for each invocation with the same key and is never randomly generated) and per-key usage limits as specified by mode/provider; bind relevant immutable context as AAD | Tamper ciphertext/tag/AAD; wrong key; concurrency/restart behavior; no unverified plaintext exposure; check replay/order/completeness if required by the enclosing protocol |
| Password verification | Use maintained password hashing API and policy-approved algorithm (e.g. Argon2id when suitable); benchmark memory/time against service limits; unique salts; upgrade only after successful verification or through an authorized reset; bound accepted stored hash parameters and never downgrade | Valid/invalid password, legacy upgrade, bounded resource use; no plaintext or fast general hash storage |
| Signatures | Verify using independently trusted key and expected algorithm, context and encoding; define canonical representation through protocol | Wrong signer, altered message, rejected algorithms, relevant replay/context tests |
| Key derivation | Use standardized KDF for the source secret and purpose; separate key purposes through protocol-defined context; a password and a uniformly random secret are not interchangeable | Provider vectors and context separation; no raw shared secret as encryption key |
| Envelope encryption | Restrict KMS unwrap/decrypt authorization to correct context and purpose; retain key/version metadata; plan rotation and recovery | Wrong context/key denied, restore old records, interrupted migration resumes safely |
| TLS and certificate trust | Identify actual terminator, trusted roots, expected identity, protocol policy and mutual authentication if applicable | Normal verified connection; wrong identity/untrusted issuer denied; effective protocol policy observed |

## Decision traps

- Encryption alone does not ensure integrity or sender identity; a MAC shared among multiple parties cannot distinguish which holder produced it. Signature verification alone does not establish a key's identity or freshness.
- GCM nonce reuse can compromise security; ChaCha20-Poly1305 nonce reuse leaks the XOR of the plaintexts. Random nonce generation alone is not a proof of compliance with a per-key usage bound, and ChaCha20-Poly1305 requires a nonce that must not be randomly generated. Follow the selected mode and provider; do not invent a nonce scheme. Check key-sharing across workers and restarts.
- Do not use fast general-purpose hashes for passwords, unauthenticated encryption for new sensitive data, fixed nonce/IV reuse, or application-defined cryptographic padding and parsing when a protocol library is available.
- Key loss, compromised keys and ordinary rotation have different recovery requirements. A KMS does not protect data against an application principal that can decrypt everything.
- A test vector checks a particular implementation property, not side-channel resistance or compliance. Do not claim constant-time behavior from timing a few calls.

Sources: [NIST SP 800-38D](https://csrc.nist.gov/pubs/sp/800/38/d/final), [RFC 8439](https://www.rfc-editor.org/info/rfc8439), [OWASP Password Storage](https://cheatsheetseries.owasp.org/cheatsheets/Password_Storage_Cheat_Sheet.html), [OWASP Key Management](https://cheatsheetseries.owasp.org/cheatsheets/Key_Management_Cheat_Sheet.html), [RFC 9106](https://www.rfc-editor.org/info/rfc9106), [NIST CMVP](https://csrc.nist.gov/projects/cryptographic-module-validation-program). Verify current revisions, errata and policy before selection.
