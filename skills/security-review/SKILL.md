---
name: security-review
description: >-
  Review code, pull requests, configurations or releases for security vulnerabilities. Verify scanner findings, assess risk, and recommend fixes without editing unless requested.
metadata:
  version: "4.0.1"
---

# Security review

## When to use

Use for defensive vulnerability review, audit, regression review and advisory applicability assessment. Not a general code-quality review. For a requested fix, apply the relevant implementation skill if available.

Establish whether the claimed weakness violates a real security property. Keep review-only work read-only; run tests only in isolated copies when authorized and avoid modifying the checkout. Work on authorized code and isolated synthetic fixtures; do not probe external systems, disclose secrets or run untrusted code with elevated access.

## Review workflow

1. Establish scope and revision. For a diff, inspect the base and head, changed code, deleted checks, relevant callers and unchanged enforcement points. For a repository review, identify entry points, privileges, assets, deployment assumptions and high-impact flows. Record skipped areas and unavailable runtime evidence.
2. Prioritize security-sensitive changes: identity and resource ownership, trust boundary crossings, sensitive operations, cryptography, external integrations, build/release permissions and AI tool execution. Inspect policy and framework defaults before deciding a control is absent.

   For full project security audits and dependency, platform or release security reviews, check current advisories for in-scope resolved/deployed components, including older advisories with new updates. Reuse fresh scoped scan evidence; if supply-chain security is available, use its vulnerability-intelligence workflow. Otherwise check the vendor and an applicable advisory database, verify version/configuration and record source, retrieval time, coverage and unknowns. Do not equate no alerts with security or scan unrelated dependencies for a narrow source review.

3. For each candidate, establish: input or actor → reachable code path → security decision → protected resource/effect. Trace alternate routes and compensating controls. Identify configuration, privilege and timing prerequisites; distinguish shipped from dead/test-only code. Treat scanners as leads, not verdicts.
4. Challenge the finding: look for an upstream or downstream guard, type or parameter enforcement, a different actual runtime path, or a legitimate business exception.
   Do not report a vulnerability if evidence contradicts it.
   If reachability or impact is missing, mark the candidate unverified and identify the missing check.
   Escalate credible high-impact unknowns separately rather than dropping them or presenting them as confirmed.
   Use minimal local negative tests if authorized; inspect test/build hooks first and use isolated synthetic data.
   Static evidence may suffice; do not require exploit development.
5. For confirmed findings, propose the smallest correction plus a regression test that fails before and passes after remediation; preserve legitimate behavior. If asked to fix, follow security-engineering or the relevant specialist workflow. Do not change files, post comments or create tickets merely because a review was requested.

## Escalation

If there are credible signs of compromise or exposed credentials, distinguish incident response from routine remediation. Preserve relevant evidence securely, identify the designated incident owner and recommend notification, authorized containment and recovery; send notifications only when authorized; do not erase logs, paste secret values, or assume a patch removes compromise. Follow the project incident plan and [NIST SP 800-61r3](https://csrc.nist.gov/pubs/sp/800/61/r3/final).

## Finding contract

Include material confirmed findings and separately flag material unresolved risks, prioritized by impact and realistic prerequisites. Do not equate missing evidence with absence of risk. For each: title, severity and rationale, confidence, precise path:line or sanitized runtime evidence (never paste secrets or private records), affected invariant and impact, remediation, verification test. Separate confirmed findings from unverified hypotheses. Identify coverage by components or changed paths, tests actually run and limits; no findings in the reviewed scope is not a security guarantee. Use CWE IDs only if the mapping is clear; use an applicable CVSS version and vector only when supported by evidence, not a fabricated numeric score.

References: [OWASP ASVS](https://asvs.owasp.org/), [CWE](https://cwe.mitre.org/), [NIST SSDF](https://csrc.nist.gov/projects/ssdf). Consult exact framework/provider docs for disputed semantics. If threat-modeling or a specialist skill is available, reuse its findings and boundaries; independently check the evidence supporting your verdict.

## Example

Example: a missing handler check is a candidate, not a finding, when the data layer enforces ownership. Trace that layer and its actual callers. If deployment configuration is missing, report the unresolved assumption separately.
