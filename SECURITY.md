# Security Policy

## Report a vulnerability

Private vulnerability reporting is enabled for this repository. Use the **Report a vulnerability** form on the repository's Security tab, or go straight to:

**https://github.com/gethacked-ai/agent-security-skills/security/advisories/new**

That form opens a private advisory: only the maintainers can see it until it is published, and you are added to it as a collaborator so the whole exchange stays in one thread. Do not describe a security problem in a public issue, a pull request, a discussion or a commit message.

## Why this matters here

The skills in this repository are **instructions an AI coding agent reads and follows**. A defect in a skill can therefore mislead an agent into approving an unsafe action, skipping a required check, or disclosing data. Treat an unsafe or misleading instruction as a vulnerability.

## If you cannot use GitHub private advisory reporting

No monitored email address for security reports is published for this project yet. That is a known gap, not a reason to stay silent. Two routes reach the maintainers:

- **The organisation's published disclosure channel.** https://gethacked.ai publishes a **Responsible disclosure** page that states a contact email is pending and directs reporters to its **Get hacked** form; use that form and mark the message as a security disclosure. It carries the same acknowledgement commitment as the advisory channel below.
- **A public issue with no technical detail.** Open an issue that says only that you want to report a security problem privately and asks for a private contact. Keep the technical detail out of it — a public issue is not a private channel.

Do not send a report to a personal contact or to an address found in some other repository.

## Command line

The advisory form is the documented path. If you work from the CLI, sign in as yourself and submit to the repository's report endpoint:

```bash
gh api --method POST repos/gethacked-ai/agent-security-skills/security-advisories/reports \
  --input report.json
```

`report.json` holds a JSON object with at least `summary` and `description`; `cwe_ids`, `severity` and `cvss_vector_string` are optional. This authenticates as you, the reporting user, not as the maintainers.

**`repos/gethacked-ai/agent-security-skills/private-vulnerability-reporting` does not submit a report.** It only reads or toggles whether the repository has private vulnerability reporting switched on, and only a repository administrator may change that setting. An earlier version of this file named it as the way to report; it is not, and using it would have reached nobody. Use the advisory form or the report endpoint above.

## What a good report contains

1. **Which skill** — the `name:` in the frontmatter, or the directory name, for example `software-supply-chain-security`.
2. **The exact text** — the instruction quoted verbatim, with its file path and line number, for example `skills/ai-security/SKILL.md:39`. Quote it exactly; do not paraphrase.
3. **Why it is unsafe** — the concrete failure mode: what the agent would do, what it would skip, what data would be exposed, or what control would be misrepresented. State the consequence, not a category label.
4. **The source it was traced to** — the upstream document, specification, advisory or standard the instruction rests on, with the URL and the specific claim it relies on. If it cannot be traced to a source, say so; an untraceable instruction is itself a finding.
5. **Reproduction** — the request you gave the agent, the client's skill list, and the observed behaviour, with the agent and client versions.

## What counts as a report

Three classes, most serious first.

1. **Unsafe instruction** — an instruction in a skill that would cause an agent to do something harmful: approve an unsafe action, skip a check the skill requires, weaken a control, or disclose data it should not. This is the most serious class and is handled as a vulnerability.
2. **Technical defect** — a factual error in the skill's guidance: a wrong command, a wrong default, a wrong claim about a specification or a standard, a broken reference. The instruction is safe but the advice it gives is wrong, so it still misleads an agent and still needs fixing.
3. **Missing feature** — the pack does not cover something it should: a control it leaves out, a threat class it never addresses, a step it should require. This is a gap rather than a vulnerability. It is acknowledged in the same thread and tracked as an issue.

## What to expect

- **Acknowledgement:** within two business days, on the channel you used. This is the same commitment the organisation publishes on https://gethacked.ai.
- **Initial response:** within ten business days, an assessment in the same thread — accepted, declined, or more information needed.
- **Assessment:** each report is assessed against the same question the skills ask of the systems they inspect: does this break a real security property, and can it be demonstrated? A report that expresses a preference about wording or style is not a security report and is handled as an issue, not a security advisory.
- **Fix or mitigation:** where a defect is confirmed, the fix ships with the affected skill and the release notes record what changed. Where a report is declined, the reason is stated in the advisory thread.
- **Disclosure:** please allow time for a fix to be published before disclosing publicly. Reports are credited unless you ask otherwise.

## Supported versions

- **The current release line receives security fixes.** That is the highest version published on the repository's Releases page; while no release is published it is the version declared in `manifest.json` on `main`, currently **1.0.0**.
- **Older release lines receive fixes for critical issues only.** There are none today, because 1.0.0 is the first release; this applies as older versions accumulate.
- A fix ships as a new patch release of the current line. The pack installs as a copy of files, so a fix reaches you only when you re-install the affected skill directory — the update procedure is in [README.md](README.md).

## Scope

In scope: everything under `skills/`, `named-skills/`, `AGENTS.md`, the routing templates, the gates, and the instructions in this repository. Out of scope for *security* reporting, though still maintained: `maintainers/` and `evals/`, which are the project's own audit and evaluation records and are not loaded as agent instructions.

## What the maintainer will not do

Reports about the pack's own behaviour are welcome. That is what this policy exists for.

- **The pack does not make your application secure.** Following it is not a certification of anything. It is a set of instructions for an agent, not a security product, and it does not replace your own review, threat model or testing.
- **Reports about someone else's software are not handled here.** Vulnerabilities in the agents, clients or model providers these skills instruct, and in projects that use these skills, go to those projects.
- **Findings produced by a scan of the skills themselves are not reports.** Review the bundle in a trusted workspace outside your skill discovery paths, and do not activate it to inspect it.
- **Severity and priority are set by the maintainers.** A confirmed defect is fixed and recorded in the release notes; a declined report gets its reason in the thread.

---

Repository: https://github.com/gethacked-ai/agent-security-skills · Licence: MIT (see `LICENSE`).
