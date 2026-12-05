# Security Policy

## Reporting a vulnerability in these skills

The skills in this repository are **instructions that an AI coding agent reads and follows**. A defect in a skill can therefore mislead an agent into approving an unsafe action, skipping a required check, or disclosing data. Treat an unsafe or misleading instruction as a vulnerability.

**Report privately. Do not open a public issue for a security problem.**

This repository uses GitHub's private vulnerability reporting. Use it here:

- **Web:** open the repository's **Security** tab → **Report a vulnerability**, or go directly to
  `https://github.com/gethacked-ai/agent-security-skills/security/advisories/new`
- **API (preferred, no account details needed):** `gh api -X POST repos/gethacked-ai/agent-security-skills/private-vulnerability-reporting`

If private vulnerability reporting is unavailable to you, open a **private security advisory** on the same repository instead. Do not describe the issue in a public issue, a pull request, a discussion, or a commit message until a fix or a mitigation has been published.

There is no email address for this project. The GitHub Security Advisories feature above is the reporting channel.

## What to include

A report that cannot be reproduced cannot be triaged. Include:

1. **Which skill** — the `name:` in the frontmatter, or the directory name, for example `software-supply-chain-security`.
2. **The exact text** — the offending instruction quoted verbatim, with its file path and line number, for example `skills/ai-security/SKILL.md:39`. Quote it exactly; do not paraphrase.
3. **Why it is unsafe** — the concrete failure mode: what the agent would do, what it would skip, what data would be exposed, or what control would be misrepresented. State the consequence, not a category label.
4. **The source it was traced to** — the upstream document, specification, advisory or standard the instruction was derived from, with the URL and the specific claim it rests on. If it cannot be traced to a source, say so; an untraceable instruction is itself a finding.
5. **Reproduction** — the request you gave the agent, the client's skill list, and the observed behaviour. Include the agent and client versions.

## What to expect

- **Acknowledgement:** every report is acknowledged. If you do not get one within a reasonable time, re-open the same advisory thread rather than filing a new one.
- **Assessment:** each report is assessed against the same question the skills ask of the systems they inspect: does this break a real security property, and can it be demonstrated? A report that expresses a preference about wording or style, or that asks for a feature, is not a vulnerability report and is handled as an issue, not a security advisory.
- **Fix or mitigation:** where a defect is confirmed, the fix ships with the affected skill, and the release notes record what changed. Where a report is declined, the reason is stated in the advisory thread.
- **Disclosure:** please allow time for a fix to be published before disclosing publicly. Reports are credited unless you ask otherwise.

## What is out of scope

- Vulnerabilities in the tools, clients, or model providers these skills instruct.
- Vulnerabilities in a project that uses these skills. Report those to that project.
- The absence of a control you would like the skills to have. That is a feature request; open a public issue.
- Findings produced by a scan of the skills themselves. See the review guidance in the README — review the bundle in a trusted workspace outside your skill discovery paths, and do not activate it to inspect it.

## Scope

In scope: everything under `skills/`, `named-skills/`, `AGENTS.md`, and the instructions in this repository. Out of scope for *security* reporting, though still maintained: `maintainers/` and `evals/`, which are the project's own audit and evaluation records and are not loaded as agent instructions.
