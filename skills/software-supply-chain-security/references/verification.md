# Supply chain verification decisions

## CI authority review

For each in-scope job, record trigger, checkout revision, untrusted inputs, code execution, token/secrets, cache/artifact read/write and deployment authority. Do not infer permissions from the event name alone. On GitHub Actions, `pull_request_target` and `workflow_run` may have privileged contexts; keep untrusted code and artifacts from becoming executable inputs to privileged jobs. Follow the platform's exact current policies and runner configuration. Prefer separate low-privilege testing and trusted publishing workflows. A workflow triggered after an untrusted build must not blindly trust its outputs. Treat CI cache poisoning as in scope: check cache scope (what an untrusted job can write, what a privileged job restores), cache keys and restore order, and whether secrets persist in cached files or are restored into a job that exposes them.

Lock third-party actions with a committed lockfile where the repository adopts one. GitHub's current guidance is that a lockfile "is the strongest protection available, and supersedes SHA pinning for repositories that adopt it" ([secure use reference](https://docs.github.com/en/actions/reference/security/secure-use)). Where no lockfile is used, pin third-party action references to a full verified commit identifier, and verify that the SHA belongs to the action's own repository and not a repository fork; assess that revision and its dependencies. Pinning does not make malicious code trustworthy. Use minimal job-level permissions and constrained identity federation (repository, workflow/ref/environment and audience as appropriate). For shell steps, keep untrusted event values in data variables rather than interpolating into the script; still quote and validate them and avoid unsafe shell evaluation. Test in an isolated dry-run context.

## Artifact/provenance verification

Obtain expected digest/source/identity/build policy independently of the untrusted artifact. With a trusted verifier and applicable signed provenance format, check:

1. Envelope signature and trust root; expected identity and issuer for identity-based signing.
2. Subject digest equals the artifact consumed; expected predicate/profile and trusted builder identity.
3. Source revision/repository, build type and relevant external parameters match policy. Reject unknown parameters unless policy explicitly allows them.
4. Required transparency, timestamp, revocation and dependency checks according to the profile. Do not disable them to obtain a pass.

Use exact-version Sigstore or ecosystem documentation; avoid wildcard identities or skip-verification flags. A valid signature from an unexpected identity must not pass. Build trust level is limited by verified platform guarantees, not a field in a JSON file. A legitimate builder can still produce vulnerable code. Verify source control protections and review policy separately from build provenance when required. SBOMs describe components, not absence of malicious packages; record schema, generation boundary and coverage. Verify attestations at an actual consumption gate if enforcement is claimed.

Sources: [GitHub Actions secure use](https://docs.github.com/en/actions/reference/security/secure-use), [SLSA v1.2 artifact verification](https://slsa.dev/spec/v1.2/verifying-artifacts), [Cosign verification](https://docs.sigstore.dev/cosign/verifying/verify/), [CycloneDX](https://cyclonedx.org/), [SPDX](https://spdx.dev/).
