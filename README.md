# Agent Security Skills

Eleven defensive skills for coding agents: seven covering authentication and authorization, security review, threat modeling, cryptography, post-quantum migration, software supply chain and adversarial risk, and AI-agent security — plus `security-fix-cycle` for turning a ranked list of confirmed findings into shipped fixes, `code-standards` for clean and verified code, `secure-deployment` for shipping and hardening, and `tdd` for test-first changes. Each skill is a self-contained directory with a `SKILL.md` entry point and, where the task needs it, conditional `references/` and `scripts/`. This repository is a bundle of instructions to an agent, not a security product and not a certification.

Canonical source of this bundle: **https://github.com/gethacked-ai/agent-security-skills**
Releases and their notes: **https://github.com/gethacked-ai/agent-security-skills/releases**

## Licence

MIT. The full text is in [LICENSE](LICENSE). Copyright (c) 2026 GetHacked.

The licence covers this repository's contents only. It grants no rights to third-party standards, documentation, advisories or tooling the skills reference by link.

## Install

### One command

POSIX (Linux, macOS, WSL, Git Bash):

```bash
./install.sh --target claude
```

Windows (PowerShell 5.1 or newer):

```powershell
.\install.ps1 -Target claude
```

Both accept `--scope personal|project` (Windows: `-Scope personal|project`), `--gates` (Windows: `-Gates`) and `--dry-run` (Windows: `-DryRun`), and `--yes` to skip the confirmation prompt. The target is one of `claude`, `agents`, `gemini` or `copilot`; leave it out and the installer detects the agent, and asks rather than guessing when it cannot.

What the installer does:

1. **Detects** the agent family and resolves the scope to concrete paths.
2. **Copies** the eleven skill directories into that client's skills directory, replacing each directory as a unit so a stale half-installed skill cannot survive.
3. **Merges** the routing block into the agent's instruction file, between the `<!-- agent-security-pack:begin -->` and `<!-- agent-security-pack:end -->` markers. Only that region is ever rewritten; your existing content stays byte for byte, and a timestamped `.bak-` copy of the file is kept and named in the receipt.
4. **Optionally registers the gates** in `~/.claude/settings.json` when you pass `--gates`. Only the pack's own hook entries are added or removed; every other entry is preserved, and a backup of the settings file is kept.
5. **Runs the pack verifier** and prints a receipt listing every skill, every file it wrote, every backup it made and the verdict.

The installer writes nothing else. It installs no package, opens no network connection, runs no build or test command of your project, and touches no git remote.

### Install by hand

Copy the whole skill folder — `SKILL.md` plus any `references/` and `scripts/` — into the client's skill directory. Keep `SKILL.md`, `references/` and `scripts/` intact: the `SKILL.md` links into `references/` by relative path, and those links break if the folder is flattened.

Choose **one** skill directory per client. Installing into several at once can produce duplicate skills with the same name.

| Client | Personal (user-level) | Project (repository) | Project routing instructions |
|---|---|---|---|
| [Claude Code](https://code.claude.com/docs/en/skills) | `~/.claude/skills/<name>/SKILL.md` | `<repo>/.claude/skills/<name>/SKILL.md` | Check [project instructions](https://code.claude.com/docs/en/memory). Where `AGENTS.md` is not loaded, add `@AGENTS.md` to the root `CLAUDE.md` after merging; do not overwrite existing content. |
| [Codex](https://learn.chatgpt.com/docs/build-skills) | `~/.agents/skills/<name>/SKILL.md` | `<repo>/.agents/skills/<name>/SKILL.md` | Merge `AGENTS.md` into the repository's existing [AGENTS.md](https://learn.chatgpt.com/docs/agent-configuration/agents-md). |
| [GitHub Copilot CLI](https://docs.github.com/en/copilot/how-tos/copilot-cli/customize-copilot/add-skills) | `~/.copilot/skills/<name>/SKILL.md` or `~/.agents/skills/<name>/SKILL.md` | `<repo>/.github/skills/<name>/SKILL.md` or `<repo>/.agents/skills/<name>/SKILL.md` | Merge into root `AGENTS.md` or `.github/copilot-instructions.md`, per [CLI instruction support](https://docs.github.com/en/copilot/how-tos/copilot-cli/customize-copilot/add-custom-instructions). For other Copilot surfaces verify support; avoid duplicate guidance. |
| [Gemini CLI](https://geminicli.com/docs/cli/skills/) | `~/.gemini/skills/<name>/SKILL.md` or `~/.agents/skills/<name>/SKILL.md` | `<repo>/.gemini/skills/<name>/SKILL.md` or `<repo>/.agents/skills/<name>/SKILL.md` | Merge the relevant routing text into [GEMINI.md](https://geminicli.com/docs/cli/gemini-md/) or use the project's supported context-import configuration. |
| Other agents | Consult the installed client's official skill documentation. | Consult the installed client's official skill documentation. | Use its supported project instruction format, or explicitly attach/read the routing guide. |

Personal (user-level) installation makes the skills available in every project on that machine; project installation scopes them to one repository and is the better default for shared or audited codebases. Paths are documented as of 2026-12-05 and are not empirically tested against every client version here — check the client's own documentation and your organisational policy before installing.

### Two rules that prevent most install mistakes

- **A skill is a directory containing a `SKILL.md`.** The portable [Agent Skills format](https://agentskills.io/specification) requires `SKILL.md` in every uniquely named skill directory. Copying only the Markdown file into a skills directory does not install a skill.
- **A loose `.md` file in a skills directory is not loaded by Claude Code.** Dropping `ai-security.md` directly into `~/.claude/skills/` creates an inert file. The directory layout is the mechanism, not a convention:

  ```text
  .claude/skills/
    ai-security/
      SKILL.md
      references/
  ```

  (The legacy loose-file form still works in `~/.claude/commands/`, but that is the older command format, not the skills format.)

### Install `named-skills/`? No

`named-skills/` holds Markdown reading copies for browsing and review. **They are not installable skills.** Copy only from `skills/`.

The reading copies exist because an agent that discovers a `SKILL.md` in a skills directory will load it, and a file carrying full skill frontmatter next to the canonical skill would create a duplicate-named skill that collides with it. The reading copies therefore carry no frontmatter, and every one says so at the top.

## Verify

The pack ships its own verifier. It runs offline: it opens no sockets, writes nothing outside a private temporary directory, and never prints the contents of an instruction file, a settings file or any secret.

```bash
./verify.sh --target claude
```

```powershell
.\verify.ps1 --target claude
```

The verifier runs seven checks — pack integrity, link resolution, routing block, installed skills, routing merged, discovery smoke test, and the optional gates check — and prints one PASS/FAIL row per check plus a detail row for every finding. It exits **0** when every required check passed, **1** when a required check failed, and **2** when the verifier could not run at all (missing manifest, unparseable JSON, bad usage).

The gates check is optional and never fails the run: gates are off by default, so a fresh installation reports that check as skipped.

### Verify the installation by hand

1. Reload or start a new session if necessary. Check the client's skill list and ensure all intended names resolve to the installed copies. Copilot CLI and Gemini CLI document `/skills list` and `/skills reload`; other clients differ.
2. Verify that the routing guide is actually available to the agent. If the client does not load it automatically, explicitly attach or request the merged instructions. Do not assume a README is read automatically.
3. Run a read-only smoke request: `Use security-review to explain how you would review this project's authentication boundary. Identify the skill file you used. Do not edit files or access external services.` Confirm the correct skill path and actual access using the client's trace or file tools when available.
4. Check a negative routing example: `Rename this local variable; no security audit is requested.` The agent should not start a global CVE scan or load all skills. Inspect the trace; the model's claim is not proof of correct routing.
5. If discovery fails, inspect the supported directory, exact case of `SKILL.md`, metadata, enabled status, precedence, client version and trust restrictions. Use an explicit trusted file path as a fallback. Report manual use separately from native discovery.

## Enforcement gates

The pack ships two optional gates. They are **off by default**: nothing is registered until you ask for it with `--gates`.

| Gate | Event | What it does |
|---|---|---|
| Stop gate | end of turn | Blocks a session that changed files without running a check or test command afterwards, and tells the agent to run the project's checks and report what they printed. |
| Secret gate | before a write | Blocks a credential being written into a file, naming the pattern class and the file path — never the value. |

Before you turn them on, know this:

- **They are opt-in.** `install.sh --gates` registers them; `uninstall.sh --gates` removes only the pack's own entries and leaves every other hook in the settings file alone.
- **They fail open.** A gate error never blocks a session. Every internal failure path allows the action; if no Python 3 interpreter is available the gate prints a note to stderr and exits 0.
- **The Stop gate allows at most two consecutive blocks** and then lets the session end, so a session cannot be trapped in a loop.
- **The Stop gate reads the session transcript locally and never transmits it.** It reads the transcript only to reach a decision, keeps its block reason free of transcript content, opens no network connection and writes no file other than its own counter.
- **They are not a complete defence.** The Stop gate only sees mutations made through the file tools, so a file changed by `sed -i` or a redirect is not counted. The Secret gate detects credential *shapes* and gates `Write`, `Edit` and `MultiEdit` only; a credential written through a shell heredoc or a redirect is not gated, and one split across lines is not detected.

`gates/README.md` documents both gates, the full pattern lists, the placeholder whitelist and every stated limitation.

## Choose a skill by task

| Skill | Typical request | Do not use for |
|---|---|---|
| [security-engineering](skills/security-engineering/SKILL.md) | Implement tenant authorization and verify denied and allowed access. | Unrelated routine refactors |
| [security-review](skills/security-review/SKILL.md) | Review this PR for security issues, without editing. | Automatic fixes on review-only requests |
| [threat-modeling](skills/threat-modeling/SKILL.md) | Map the risks and trust boundaries of the new export workflow. | Every trivial code change |
| [cryptography](skills/cryptography/SKILL.md) | Verify key rotation and encrypted-record handling. | Quantum-only migration if PQC skill suffices |
| [post-quantum-cryptography](skills/post-quantum-cryptography/SKILL.md) | Assess quantum exposure and verify the actual hybrid TLS configuration. | Ordinary non-quantum security tasks |
| [software-supply-chain-security](skills/software-supply-chain-security/SKILL.md) | Check today's advisories and match relevant vulnerabilities to resolved dependencies. | Global feed queries for unrelated edits |
| [ai-security](skills/ai-security/SKILL.md) | Verify tool authorization and cross-tenant retrieval isolation. | Non-AI tasks without agent/tool boundaries |
| [security-fix-cycle](skills/security-fix-cycle/SKILL.md) | Ship a ranked list of confirmed findings, one fix per commit with a regression test in the same commit. | Discovery, triage or audit — run `security-review` first |
| [code-standards](skills/code-standards/SKILL.md) | Write or review code, and decide whether a change is finished. | Security-specific work — use the security skills |
| [secure-deployment](skills/secure-deployment/SKILL.md) | Deploy an app, harden a host, configure ingress and TLS, or handle an incident on a running system. | Application-level logic flaws — use `security-engineering` |
| [tdd](skills/tdd/SKILL.md) | Add a feature or fix a bug, with a failing test first. | Review-only work — run `security-review` |

### Combined examples

| Request | Primary skill | Add only if needed |
|---|---|---|
| Build a new sensitive API | security-engineering | threat-modeling for new boundaries; cryptography for key/data protection |
| Security audit before release | security-review | software-supply-chain-security for dependencies; specialists for actual risks |
| Quantum migration of TLS | post-quantum-cryptography | cryptography for independent key lifecycle issues; security-review for a separate verification pass |
| Connect an AI agent to customer data | ai-security | threat-modeling for new trust boundaries; security-engineering for access controls |
| Check today's CVEs | software-supply-chain-security | security-review to investigate applicable project findings |
| Fix a confirmed, ranked list of findings | security-fix-cycle | security-review for a separate verification pass after the fixes land |
| Ship a release to a server | secure-deployment | code-standards for the change itself; security-review for an independent pass |
| Add a feature | tdd | code-standards for the code; security-engineering when it touches auth, tenancy or secrets |

For ordinary coding tasks, native discovery and the short project routing guide should suffice. Do not load all skills, references or maintainer documents on every task. For deeper work, resolve the selected skill's references relative to its directory. Combining skills is a design option, not a demonstrated efficiency improvement.

[AGENTS.md](AGENTS.md) is the canonical readable routing guide and routes the same eleven skills. The per-agent templates in [`routing/agents.md`](routing/agents.md) and its three siblings carry the same table and the same rules in the delimited block that the installer merges into an instruction file.

## Current advisories and daily monitoring

Use `software-supply-chain-security` for explicit daily CVE requests, dependency changes and security release gates. For an inventory audit, check all applicable older vulnerabilities too. See [vulnerability intelligence](skills/software-supply-chain-security/references/vulnerability-intelligence.md) for the full source-selection table. Record the requested time zone/window, retrieval time, source status and inventory scope.

**Never report a failed scan as zero vulnerabilities.** Distinguish `no matches in checked scope` from `not checked`, and report a failed or partial fetch as `stale`, `partial` or `unavailable` with the scope actually covered.

**NVD is now an index, not an enrichment source.** Effective **2026-04-15**, NIST enriches only CVEs in the CISA KEV catalog, CVEs affecting software used within the federal government, and CVEs for critical software under EO 14028 — an estimated 15-20% of projected annual volume. The remainder receive no NVD enrichment: no CPE, no CVSS, no CWE, no NIST severity score. Roughly 29,000 records published before 2026-03-01 were moved to `Not Scheduled`. Treat a missing CPE, CVSS or CWE as unenriched, not as unaffected.

The enrichment now lives elsewhere:

| Need | Primary source |
|---|---|
| Canonical CVE records | [Official CVE List](https://github.com/CVEProject/cvelistV5) and [CVE Services API](https://cveawg.mitre.org/api/cve/CVE-2024-1234) — the endpoint form is `https://cveawg.mitre.org/api/cve/CVE-ID` |
| SSVC, KEV flag, CWE, CVSS enrichment | [CISA Vulnrichment](https://github.com/cisagov/vulnrichment) |
| Ecosystem advisory coverage | [GitHub Advisory Database](https://github.com/advisories) and [OSV](https://google.github.io/osv.dev/api/) |
| Exact package, version, commit and dependency graph | [deps.dev](https://deps.dev/) and [OSV-Scanner](https://google.github.io/osv-scanner/) |
| Actual exploitation evidence | [CISA KEV](https://www.cisa.gov/known-exploited-vulnerabilities-catalog) |
| CVE ID, timestamps and record status (index only) | [NVD CVE API](https://nvd.nist.gov/developers/vulnerabilities) — supplementary since 2026-04-15 |

Sources: [NIST, NVD operations update](https://www.nist.gov/news-events/news/2026/04/nist-updates-nvd-operations-address-record-cve-growth); [CSA research note, 2026-04-29](https://labs.cloudsecurityalliance.org/research/csa-research-note-nist-nvd-enrichment-overhaul-20260429-csa/).

The optional NVD utility needs Python 3.10+ and approved HTTPS access. It retrieves limited public IDs, timestamps and record status only — not the complete official CVE list, not descriptions, and not project applicability. Review the script before any execution; there is no automatic execution at setup. **Its live interoperability has never been verified:** the bundle's own attempt failed with a network error (`URLError`), and the script correctly reported `unavailable_or_partial` and exited non-zero rather than returning zero matches. Treat its output as metadata only. Daily unattended monitoring requires a separately approved scheduler, CI or vulnerability service; this bundle creates none.

## Security review of a skill bundle

These skills are instructions an agent will follow. Review a bundle before you install it, and review it the way you would review any other third-party code.

- Start with the `ai-security` skill's **[Pre-install skill or agent-extension review](skills/ai-security/SKILL.md)** section. It specifies the method: use a trusted workspace outside the target skill discovery paths, inventory the entire bundle including hidden files, references, scripts, hooks and configuration, trace each requested capability to its authority, trigger, data destination and side effect, and report missing or opaque content as unreviewed rather than safe.
- Use the **[OWASP Agentic Skills Top 10](https://github.com/OWASP/www-project-agentic-skills-top-10)** as the vendor-neutral reference. It is the checklist this bundle's own pre-install section is written against.
- **Never activate a bundle just to inspect it.** Do not install it, execute its content, or fetch its external dependencies to see what it does. Read the files as files, in a workspace the agent does not search for skills.
- Pin the reviewed bundle to a content hash and re-verify it on update (`SHA256SUMS.txt` covers the files in this repository; it detects inconsistency, not authenticity — verify a publisher digest or signature if one is supplied out of band).
- If you find an unsafe instruction in a skill, report it. See [SECURITY.md](SECURITY.md).

## Honest limitations

These are the real state of this bundle. Read them before relying on it.

- **Self-authored audit, not an independent review — and only partial coverage.** The adversarial self-audit ([maintainers/AUDIT.md](maintainers/AUDIT.md)) is scoped to the **seven bundle skills** of the v4.0.0 tree. It predates the four skills added in this release — `code-standards`, `tdd`, `security-fix-cycle` and `secure-deployment` — and **those four have not had an adversarial audit**. Nothing in this bundle has had an independent security review, and it is **not** a certification. Do not represent it as one.
- **The evaluations are task specifications, mostly not runnable yet.** The 35 evaluation scenarios in [`evals/`](evals/README.md) are specifications for a comparative study. Most have no implemented oracle, and the fixtures are deliberately incomplete. The archive's own audit says so. **No agent benchmark and no comparative-effectiveness claim is made or supported** — there is no evidence here that installing these skills improves an agent's security work, and none is asserted.
- **The NVD helper's live interoperability was never verified.** The bundle's own live request failed with a network error; the script correctly reported unavailable/partial rather than zero matches. Treat its output as metadata only — not the canonical CVE list, not an exploitation feed, and not a project-applicability assessment.
- **Corrections applied after the original bundle's self-audit** — the Go 1.26/1.27 hybrid-TLS defaults and the `GODEBUG` scope rule, the FIPS 206/207 pending status, ChaCha20-Poly1305 nonce uniqueness, the 2026-04-15 NVD enrichment policy and the new advisory sources, the NVD status vocabulary and rejected-CVE handling, the OWASP LLM Top 10 2026 renumbering, and the added AI-agent threat classes — are documented in the release notes for this release at <https://github.com/gethacked-ai/agent-security-skills/releases>. In the tree itself they are visible in the skill text: the TLS rules in `skills/post-quantum-cryptography/references/tls.md`, the FIPS status in `profiles.md` and `discovery.md`, the nonce rule in `skills/cryptography/references/implementation.md`, the enrichment policy and status vocabulary in `skills/software-supply-chain-security/references/vulnerability-intelligence.md`, and the OWASP identifiers and threat classes in `skills/ai-security/SKILL.md`.
- **The `named-skills/` reading copies are generated, and they are in sync.** They are convenience copies for browsing, regenerated from the canonical `skills/` tree. As of this release each of the eleven copies carries the same body as its `SKILL.md` — a banner added, the frontmatter removed, nothing else changed — so they carry the corrections listed above exactly as the canonical text does. The canonical instructions are still the `skills/` tree: read that, not the copies.
- **`maintainers/validate.py` does not run against this tree.** It is the bundle's own 4.0.0-era structural checker: it asserts a seven-skill set at version `4.0.0`, and that each reading copy is a normalised export of its skill with its relative links rewritten to point back into `skills/`. The seven bundle skills here are at `4.0.1` and this release ships eleven skills, so the script fails on the first assertion and the ones after it are never reached. It is kept as the audit record it is, not as a passing test.
- **The enforcement gates are optional, off by default, and fail open.** They are a discipline aid, not a complete defence: see [Enforcement gates](#enforcement-gates) for what they do not see.
- **Client paths and behaviours vary by version.** The installation table above is documentation-derived, not empirically tested against every client here.

See [maintainers/AUDIT.md](maintainers/AUDIT.md), [maintainers/RESEARCH.md](maintainers/RESEARCH.md), [maintainers/ONBOARDING.md](maintainers/ONBOARDING.md) and [evals/README.md](evals/README.md) for the underlying records.

## Security, updates and removal

- Review the archive in a trusted staging directory. Reject unsafe paths, symlinks, unexpected executable files and unreasonable expansion sizes before extraction. `SHA256SUMS.txt` detects inconsistency or corruption, not authenticity: verify a trusted publisher digest or signature if one is supplied. On a system with GNU coreutils, from the repository root run `sha256sum -c SHA256SUMS.txt`; otherwise use equivalent local hashing tools. Do not trust a checksum from the same untrusted download as proof of origin.
- This repository is MIT-licensed and has no mandatory installation dependency, external account, scheduler, API key or tool pre-approval. The skills do not expand permissions. Use approved local or offline evidence when network access is unavailable, and report freshness gaps.
- For updates, obtain an approved versioned artifact from <https://github.com/gethacked-ai/agent-security-skills/releases>, inspect the differences and verify its integrity before replacing only the intended skill directories. Preserve local changes, project instructions and the previous known-good copy for rollback. Recheck discovery and run the smoke tests again. Do not update from arbitrary websites or unpinned branches.
- To uninstall, run `uninstall.sh --target claude` (or `uninstall.ps1 -Target claude`), which removes only the pack's own skill directories, only the routing block it added, and only its own gate entries, and never deletes your backups. To uninstall by hand, remove only the installed copies and the routing section you added, after reviewing the changes; keep pre-existing instructions and unrelated skills. Reload discovery and verify removal.

## Package contents

- `skills/` — the canonical installable folders, eleven of them: the seven from the upstream bundle, plus `security-fix-cycle`, `code-standards`, `secure-deployment` and `tdd`. Each has a `SKILL.md` entry point; four also have conditional `references/`, and one has the optional `scripts/` utility under `software-supply-chain-security`.
- `named-skills/` — Markdown reading copies, eleven of them, one for each skill, with frontmatter stripped. **Not installable.** They are generated from `skills/` and are in sync with the canonical text as of this release — see [Honest limitations](#honest-limitations). A copy's relative `references/…` links are written relative to the skill directory, so read a copy alongside `skills/<name>/` rather than as a standalone file.
- `AGENTS.md` — the canonical, readable routing guide. It routes the eleven skills with the same stage table and rules as `routing/agents.md`, and adds the execution rules that apply to any agent. Not a replacement for existing project rules.
- `routing/` — the four per-agent routing templates: `claude.md`, `agents.md`, `gemini.md` and `copilot.md`. Each is one delimited block the installer merges into that client's instruction file.
- `gates/` — the optional enforcement gates and their documentation: `stop-gate.sh`, `stop-gate.ps1`, `secret-gate.sh`, `secret-gate.ps1`, the `claude-hooks.json` hook fragment and a `README.md`. Off by default.
- `manifest.json` — the machine-readable index of the pack: its skills, routing templates, gates, installers and verifier.
- `lib/` — the shared tooling the installers, uninstallers and verifiers use. Each script locates it relative to its own location, so a fresh checkout works without installation.
- `install.sh` / `install.ps1` — the installers. `uninstall.sh` / `uninstall.ps1` — the uninstallers.
- `verify.sh` / `verify.ps1` — the self-test the installer runs and you can run yourself.
- `docs/host-contract.md` — the implementation specification for **any** agent host that wants to run this pack natively: the skill contract, the directory resolution and precedence rules, the frontmatter and naming constraints, progressive disclosure, discovery and invocation semantics, the manifest and the rules derived from it, the routing merge semantics, both gates with their escape valve and fail-open policy, and a host implementation checklist with the expected receipt shape. A host-specific addendum can be layered on top of it; the pack ships none. It is prose rather than source: the pack's 500-line rule is a rule about source files, so this one document is longer than any script in the pack.
- `maintainers/` — research, adversarial audit, validation records and onboarding notes. Substantiates the honesty claims above; not part of installed skill context.
- `evals/` — synthetic evaluation tasks and fixtures. Explicitly **not for production use** — see the warning in [evals/README.md](evals/README.md).
- `LICENSE` — MIT licence text.
- `SECURITY.md` — how to report a vulnerability in the skills themselves.
- `SHA256SUMS.txt` — file-content consistency manifest for this tree.
