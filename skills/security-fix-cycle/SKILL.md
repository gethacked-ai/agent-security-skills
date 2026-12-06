---
name: security-fix-cycle
description: >-
  Use when a ranked list of confirmed security findings exists and must be fixed and shipped. Applies one coherent, independently verifiable remediation per commit following the project's own git workflow, verifies the project's check command and full test suite after every commit, publishes only with explicit authorisation, and proposes class-level prevention separately.
metadata:
  version: "1.0"
---

# Security Fix Cycle

The disciplined loop that turns confirmed findings into shipped fixes. The audit phase belongs to `security-review` — this skill starts where the audit ends.

## Entry condition

You have a **ranked list of confirmed findings**: each with `file:line`, a severity derived from evidence, and a description of the failure. That list comes from `security-review`. If you hold only candidates, run `security-review` first (and `threat-modeling` or `software-supply-chain-security` for design and dependency risk), consolidate the output into a ranked list, and come back here.

You also have an **authorised remediation scope**: the allowed files, the allowed actions, the constraints. Confirm it before the first edit. A finding outside it is reported, not fixed.

## Rules that do not bend

1. **Audit agents are read-only.** They report; they never modify code. A finding without `file:line` and evidence is not a finding.
2. **Follow the project's approved git workflow.** Its branch model, its review rules, its protected branches. Use a fix branch or pull request where the project uses them; commit directly where it allows it. Never invent a workflow the project does not use.
3. **One coherent, independently verifiable remediation per commit.** One finding that spans a database constraint, an access policy, a worker and an endpoint is one remediation. Two findings that are only correct together are one commit. Each commit builds and passes the suite on its own and reverts with a single `git revert`.
4. **Every fix ships with a regression test in the same commit.** The test fails before the fix and passes after.
5. **Verify after every commit.** Run the project's check command and its full test suite; commit only if both pass.
6. **Never resolve a conflict on a security-critical file by taking one side wholesale.** Not `--ours`, not `--theirs`, not `-X ours` or `-X theirs`, not the `ours` strategy, not a `git rerere` replay. Read both sides, resolve by hand, and re-verify the finding after any conflict.
7. **Parallel work only where the project's workflow allows it.** Each agent's changed files must be disjoint; every conflict is resolved by reading both sides; the finding is re-verified after the conflict.
8. **Publish only with explicit authorisation.** Invoking this skill is not authorisation — see "Git operations".
9. **Full suite before any authorised push.**
10. **Stop and investigate** if a later audit finds a regression from an earlier fix.

## Git operations

Six capabilities, six separate authorisations. Grant the narrowest one that completes the task; none of them implies the next.

| Capability | What it does | Authorisation |
|---|---|---|
| Edit files | changes the working tree | the request to fix the finding |
| Commit | creates a local object and moves the branch to it; nothing leaves the machine | the request to fix, and check + full suite passing |
| Push | sends objects, updates remote refs, triggers CI, deployments and hooks | **explicit authorisation to publish** |
| Open a pull request | proposes the change for review | **explicit authorisation to publish** |
| Merge | writes the change into the target branch | **explicit authorisation to publish** |
| Release / deploy | publishes an artifact or ships it to an environment | **explicit authorisation to publish** |

- A commit is local; a push is publication — git's own words: "update remote refs along with associated objects". The `push` event runs the project's workflows, and a triggered workflow can hold secrets and write tokens even when the triggering workflow had neither.
- Protected branches settle the question: where required pull-request reviews are enforced, a push cannot land — open the pull request instead.
- Authority: OWASP LLM06:2025 Excessive Agency — require human approval for high-impact actions and enforce authorisation outside the model; Anthropic's agentic-AI guidance — human review for any destructive or one-way decision, narrowest capability that completes the task; NIST AI 600-1 GV-1.3-002 (review inside go/no-go approval) and MS-2.6-004 (review generated code); the pack's own rules in [`AGENTS.md`](../../AGENTS.md) and [`docs/host-contract.md`](../../docs/host-contract.md) §3.4 — a skill MUST NOT, by itself, grant permissions.
- Ask once, per publication step. An authorisation to push is not an authorisation to merge, release or deploy. Never publish on a failing suite, and never publish because the commit passed locally.

## Phase 1: Preparation (before the first fix)

```
[ ] 1. Confirm the remediation scope: the allowed files, the allowed actions, the constraints
[ ] 2. Read the project's approved git workflow: branch model, review rules, protected branches, required checks
[ ] 3. Create a baseline: run the project's test command, record the pass/fail state
[ ] 4. Run the project's dependency-audit command, record known vulnerabilities
[ ] 5. Record the verified root causes behind the findings and the scope the review covered
[ ] 6. Identify high-risk areas: recent changes, external interfaces, auth paths
```

Commands are the project's own — never hard-coded. Examples:

| Purpose | Rust | Node | Python | Go |
|---|---|---|---|---|
| check / build | `cargo check --all-features --all-targets` | `npm run build` | `ruff check .` | `go vet ./...` |
| test (full suite) | `cargo test --all-features --quiet` | `npm test` | `pytest -q` | `go test ./...` |
| dependency audit | `cargo audit` | `npm audit` | `pip-audit` | `govulncheck ./...` |
| lint | `cargo clippy -- -D warnings` | `npm run lint` | `ruff check .` | `golangci-lint run` |

## Phase 2: Audit (owned by `security-review`)

Do not re-audit here. `security-review` runs the read-only pass and produces the ranked list. The only rule carried forward is that those agents never modify code:

```
┌────────────────────────────────────────────────────────┐
│  AUDIT AGENTS — read-only, one focus area each         │
├────────────────────────────────────────────────────────┤
│  input validation · auth & authorization · crypto and  │
│  secrets · concurrency · error handling · dependencies  │
└────────────────────────────────────────────────────────┘
```

Each agent audits only its area, reports `file:line` + severity + description, and attempts no fix.

## Phase 3: Consolidate (single agent)

One agent combines all findings into a single prioritized list. This is the entry condition for the fix cycle.

Rank by evidence, not by category. Before assigning a severity, state for each finding:

- **Impact** — what the attacker gains.
- **Exposure** — reachable how, from where, with what privilege.
- **Prerequisites** — what the attacker must already hold.
- **Affected data** — what becomes readable, writable or callable.

A category does not determine severity. "API key logged in error messages" is MEDIUM only when the key is low-authority and the log is tightly held; the same category is CRITICAL when the key grants production access and the log is retained and broadly readable. "Weak TLS configuration" is LOW only when the transport carries no secret and no untrusted path reaches it; the same setting on an internet-facing transport carrying session tokens is HIGH.

```markdown
## CRITICAL (fix first — unauthenticated reach, production data)
1. [file:line] SQL injection in /api/users — query built by concatenation
   impact: read and modify every tenant row
   exposure: unauthenticated POST, internet-facing
   prerequisites: none; affected data: all tenant records

## HIGH (authenticated reach, credential disclosure)
2. [file:line] Command injection in the script runner — shell metacharacters unescaped
   impact: execute as the service account
   exposure: authenticated job submit, service-account privileges
   prerequisites: any account; affected data: process memory, service secrets

## MEDIUM (low-authority credential, held log)
3. [file:line] API key logged in error messages
   impact: credential disclosure
   exposure: error path writes to a retained log, readable by log holders
   prerequisites: log read access; affected data: one low-authority API key

## LOW (no secret on the path)
4. [file:line] Weak TLS configuration on an internal-only transport
   impact: traffic interception of non-secret internal traffic
   exposure: internal network only
   prerequisites: internal network position; affected data: non-secret internal traffic
```

## Phase 4: Fix (sequential, one remediation at a time)

```
Loop:
  1. Pick the highest-severity unfixed finding inside the authorised scope
  2. Write the failing regression test for that finding
  3. Implement ONLY that remediation (no refactoring, no "while I'm here" changes)
  4. Run the project's check command
  5. Run the project's full test command
  6. Commit only if both pass: "Fix [severity] in [file]: [short description]" + the regression test
  7. Ask for publication authorisation — push, pull request, merge, release and deploy are separate steps, each authorised separately
  8. After an authorised push, verify CI on the branch
  9. Go to step 1
```

**Why sequential?** One remediation at a time keeps the tree green, keeps every commit independently verifiable, and keeps every revert a single `git revert`. Where the project's workflow allows parallel work, each agent's changed files must be disjoint and every conflict is resolved by reading both sides — an automated or careless resolution can drop a hunk, and a dropped security hunk silently reopens the finding.

## Phase 5: Verification (after all fixes)

```
[ ] 1. Run the project's full test command
[ ] 2. Run the project's lint command (zero warnings)
[ ] 3. Run the project's dependency-audit command
[ ] 4. After an authorised push, verify CI passes on the branch
[ ] 5. Record the verified root causes fixed, the recurrence of earlier root causes, the review coverage, the residual risk accepted
[ ] 6. Write the prevention proposal (Phase 6) and submit it for its own authorisation
```

## Phase 6: Prevention proposals (proposed, not applied)

Class-level hardening changes the build, the CI, the review checklist or the architecture for everyone who touches the repository. It is a control change, not part of a remediation. Ship it as a proposal with its own authorisation, in its own change, after the fix has landed.

One proposal per class:

1. **Pre-commit hook** — catch the *pattern*, not just the instance.
2. **CI gate** — a check for that vulnerability type.
3. **Code review checklist** — the finding category.
4. **Architecture note** — the safe default, so the bug cannot recur by omission.

State the cost with each proposal: a new hook or gate slows every commit and every run for everyone and can fail unrelated work. Keep it out of the remediation commit — Google engineering practice: "It's usually best to do refactorings in a separate CL from feature changes or bug fixes". NIST SP 800-40r4 treats hardening as preventive guidance separate from patching; CISA Secure by Design places class elimination on the producer, so a downstream fix does not discharge it.

```bash
# Example proposal — the guard to submit for authorisation, not to install.
# Scans the tracked Rust, Python, JS and TS sources for a query/execute/exec call whose
# argument is interpolated. A heuristic: it catches the obvious shapes, not a proof of safety.
if git grep -nE '(query|execute|exec)[A-Za-z_]*[[:space:]]*\([^)]*(\+|format!|\.format\(|f"|`|\$\{|%[sd])' -- '*.rs' '*.py' '*.js' '*.ts'; then
    echo "WARNING: interpolated query call - possible SQL injection"
    exit 1
fi
```

## Anti-patterns to avoid

| Anti-pattern | Why it fails |
|---|---|
| **Committing with the check or the suite failing** | The commit claims a verification nobody ran |
| **Pushing, opening a pull request, merging, releasing or deploying without authorisation** | Publishes code nobody approved; a push alone can trigger CI, deployments and hooks |
| **Inventing a branch model the project does not use** | Fights protected branches and the project's review rules |
| **Resolving a conflict with `--ours`, `--theirs` or `-X ours`** | Drops hunks wholesale; a dropped security hunk silently reopens the finding |
| **Batch commits** ("Fix 15 security issues") | Unreviewable, unrevertable, no per-remediation regression test |
| **Audit + fix in the same agent** | Conflict of interest, partial fixes |
| **Skipping verification** | Introduces regressions nobody catches until the next audit |
| **Changing the hooks, the CI or the build inside a fix** | A control change bundled into a remediation; unreviewable and unauthorised |
| **No prevention proposal** | The same bugs return next cycle |

## Key principles

| Principle | Why |
|---|---|
| Audit agents read-only | Prevents conflicting changes |
| The project's git workflow decides the branch model | Protected branches and review rules are already settled |
| One coherent remediation per commit | Builds, passes and reverts on its own |
| Verify after each commit | Catch regressions immediately |
| Publish only when authorised | Publication is a separate capability with its own approval |
| Propose the class-level hardening separately | The fix and the control change get reviewed by different people |

## Metrics to track

A falling count of reported findings does not establish improving security — it follows just as well from shallower review, missing coverage or more false negatives. Track instead:

- **Verified root causes** — confirmed and fixed, counted from the fix cycle, not from a scanner.
- **Recurrence** — root causes that were fixed and came back.
- **Coverage** — what the review examined and what it did not.
- **Escaped defects** — findings that reached production.
- **Residual risk accepted** — findings left open, each with a reason and an owner.

## The goal

Each cycle removes a root cause, proves it with a regression test that fails before and passes after, and leaves a proposal that stops the class from recurring — with every published step explicitly authorised.

**Timeline:** the cycle runs audit → confirm scope → fix CRITICAL → fix HIGH → verify → propose prevention. It is not paced by calendar weeks; it ends when every ranked finding is fixed and verified, and the prevention proposals are submitted for authorisation.
