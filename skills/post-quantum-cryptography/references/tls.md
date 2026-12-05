# TLS: verify the actual connection

## Determine ownership

Map client → edge/load balancer/CDN → proxy/mesh → application → downstream. Identify which process owns each TLS handshake. An app's crypto dependency cannot change a managed CDN's TLS policy. Capture actual runtime version/configuration for each relevant terminator.

## OpenSSL capability probes

For a trusted installed OpenSSL 3.5 CLI, run these local non-network commands (check `openssl list -help` on other versions):

```sh
openssl version
openssl list -providers
openssl list -kem-algorithms
openssl list -signature-algorithms
openssl list -tls-groups -tls1_3
```

These demonstrate only that this CLI/provider exposes capabilities, not that the service uses this library, configuration, approved mode or group. Do not install an alternative provider merely to get a positive result.

For an authorized local test service only, check its documented TLS handshake tooling. With OpenSSL 3.5, replace the placeholders below with the actual local port, expected hostname and trusted test CA:

```sh
openssl s_client -connect 127.0.0.1:8443 -servername test.example \
  -verify_hostname test.example -verify_return_error -CAfile test-ca.pem \
  -tls1_3 -groups X25519MLKEM768 -brief </dev/null
```

Use a bounded test timeout appropriate to the environment. Confirm successful peer verification and the negotiated group from the version-specific output; OpenSSL 3.5.5 in our loopback fixture printed `Negotiated TLS1.3 group` for the hybrid and `Peer Temp Key` for X25519. Unknown or absent output is inconclusive, not success; do not equate the offered group with the negotiated group. Do not use an untrusted CA or disable verification. Do not retain session secrets or key logs. If a mutual TLS fixture is required, use synthetic credentials only. The command above does not cover mTLS by itself.

Run a normal-policy client as well as a forced-hybrid client: the latter alone does not establish default behavior. In an isolated test environment, test legacy-only peers against each policy; where hybrid is required, legacy-only negotiation must not succeed. Test resumption separately if claiming coverage of resumed sessions. Identify PSK provenance and whether fresh hybrid asymmetric key establishment occurs, rather than assuming resumed sessions inherit every property of the original connection. TLS 1.3 0-RTT does not provide forward secrecy for early data and has replay limitations; evaluate early-data policy and application replay safety separately. Test the effective server policy with an ordinary client, a hybrid-only client, a classical-only client and an incorrect identity. A failed connection caused by DNS, timeout or wrong trust is not proof of hybrid enforcement. Verify all relevant termination boundaries and distinguish observed key establishment from peer authentication.

## Go checks

Go 1.24 introduced X25519MLKEM768 in the default TLS curve preferences and documents the `tlsmlkem=0` opt-out. Go 1.26 added SecP256r1MLKEM768 and SecP384r1MLKEM1024 to that default set, with a separate `tlssecpmlkem=0` opt-out. Go 1.27 added MLKEM1024, which is opt-in through `CurvePreferences` only, and changed the opt-out semantics; it also added ML-DSA signature schemes for TLS 1.3 (MLDSA44, MLDSA65, MLDSA87), where certificate and verifier support is a separate check.

Check the opt-out semantics explicitly. In Go 1.27 and later, `tlsmlkem=0` and `tlssecpmlkem=0` apply only to the default set used when `Config.CurvePreferences` is nil; explicitly listing a hybrid group in `CurvePreferences` enables it even when the GODEBUG setting is present. From Go 1.24 the contents of a populated `CurvePreferences` determine which key exchanges are enabled and their order is ignored. A service that sets `CurvePreferences` explicitly can therefore negotiate a post-quantum group while its configuration still appears to disable post-quantum. Never report "post-quantum disabled" from the presence of a GODEBUG setting; confirm the effective group from an observed handshake.

Inspect the project's deployed Go version, `tls.Config.CurvePreferences`, `MinVersion`, `InsecureSkipVerify`, any custom peer verification, and runtime `GODEBUG` settings. Go compatibility defaults can also be determined at build time: inspect main-module `go.mod`, active `go.work`, `godebug` and `//go:debug` directives, build toolchain and environment. `GOPROXY=off GOFLAGS=-mod=readonly go list -f '{{.DefaultGODEBUG}}' <main-package>` reports compiled differences from toolchain defaults, not the runtime environment; run it with no network access so it cannot trigger module downloads, and use it only in a trusted, authorized local build context. A newer compiler with an older module version may retain older behavior. Use the exact release docs for available constants and connection state fields; avoid adding an unnecessary TLS dependency or overriding a secure default. Verify a real local handshake with an appropriate trusted peer; configuration alone is not evidence.

## Sources

- RFC 10024: https://www.rfc-editor.org/info/rfc10024
- TLS 1.3 current specification: https://www.rfc-editor.org/info/rfc9846 (obsoletes RFC 8446). Identify the revision actually implemented by the provider.
- Hybrid framework: https://www.rfc-editor.org/info/rfc9954
- OpenSSL 3.5 CLI: https://docs.openssl.org/3.5/man1/openssl-list/ and https://docs.openssl.org/3.5/man1/openssl-s_client/
- Go TLS API: https://pkg.go.dev/crypto/tls ; Go release notes https://go.dev/doc/devel/release ; Go 1.24 https://go.dev/doc/go1.24 ; Go 1.26 https://go.dev/doc/go1.26 ; Go 1.27 https://go.dev/doc/go1.27 ; compatibility rules https://go.dev/doc/godebug
