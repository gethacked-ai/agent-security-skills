# Kova Host Contract — Agent Security Skills Pack

| Field | Value |
|---|---|
| Document type | Implementation specification |
| Audience | A Kova implementer (Rust) building native support for this pack |
| Pack | `agent-security-skills` version `1.0.0` (`manifest.json`) |
| Pack root | the directory that holds `manifest.json` (the pack checkout) |
| As-of | 2026-12-05 |
| Normative keywords | MUST, SHOULD, MAY, MUST NOT (RFC 2119) |

This document describes what a host must implement to run this pack; it does not describe the pack's content
— read the pack. Where the two disagree, the pack wins and this document is wrong. Claims about the pack were
checked against the files in the pack root on the as-of date; Appendix A lists what was verified and what does
not match.

---

## 1. Purpose and scope

### 1.1 What "hosting the pack" means

Hosting the pack is three responsibilities, and a host is only complete when it has all three.

| # | Responsibility | What the host does | Failure without it |
|---|---|---|---|
| a | **DISCOVER** | Enumerate installed skills, parse their frontmatter, expose them to the model | The pack does not exist to the user |
| b | **ROUTE** | Decide, per task, which skill applies, and make the model select it | The user must remember to invoke a skill by name, and route by memory |
| c | **ENFORCE** | Optionally run the pack's gates on tool writes and turn ends | The pack's "verify your work" and "don't write secrets" rules are advisory only |

A host that implements only (a) gives the user a pack they must remember to invoke — the "installed but
never used" outcome. (b) makes the pack always-on: the routing block is the rule that maps a task to a
skill. (c) makes the pack's verification discipline real rather than aspirational.

### 1.2 What this pack is

Eleven defensive-security skills, one routing block per agent family, and two optional gates. The pack is a
bundle of instructions to an agent, not a security product and not a certification (`README.md`, "Honest
limitations"). The eleven skills, exactly as listed in `manifest.json` `skills[]`:

`ai-security`, `code-standards`, `cryptography`, `post-quantum-cryptography`, `secure-deployment`,
`security-engineering`, `security-fix-cycle`, `security-review`, `software-supply-chain-security`,
`tdd`, `threat-modeling`.

`source` distinguishes provenance, not installability: seven are `"bundle"` (`ai-security`, `cryptography`,
`post-quantum-cryptography`, `security-engineering`, `security-review`, `software-supply-chain-security`,
`threat-modeling`) and four are `"local"` (`code-standards`, `secure-deployment`, `security-fix-cycle`,
`tdd`). All eleven are installable from `skills/`.

### 1.3 Component diagram

```text
                    +--------------------------------+     +-------------------+
                    |          KOVA HOST             |     |  PACK (read-only)  |
 skills dirs  ----->|  scanner -> resolver           |     | manifest.json     |
 (project/user/      |  (only <dir>/SKILL.md)         |<--->| routing/*.md      |
  managed/plugin)    |        |                       |     | gates/*.sh|.ps1   |
                    |        v                       |     | skills/<name>/    |
                    |  context injector              |     |   SKILL.md        |
 system prompt <----|  (descriptions only)           |     |   references/      |
                    |        |                       |     |   scripts/        |
 user message ----->|        v                       |     | evals/cases.json  |
 /skill-name  ----->|  skill loader (body on invoke) |     +-------------------+
                    |        |                       |
 tool call   ------>|        v                       |
                    |  pre-write gate (deny+reason) |
                    |        |                       |
 turn end    ------>|        v                       |
                    |  stop gate (block+reason)      |
                    |        |                       |
                    |        v                       |
                    |  reason -> agent (as text)    |
                    +--------------------------------+
```

## 2. The skill contract (what a host MUST implement)

### 2.1 Layout

| Rule | Requirement |
|---|---|
| L1 | A skill is a **directory** containing a file named exactly `SKILL.md` (case-sensitive). |
| L2 | The directory name is the skill's identity. The `name` in frontmatter MUST equal the directory name. |
| L3 | A loose `.md` file placed directly in a skills directory is **not a skill** and MUST be ignored by the loader. |
| L4 | The host SHOULD detect and report a loose `.md` file carrying YAML frontmatter in a skills directory. This is the single most common installation mistake and it is silent by default. |
| L5 | Supporting content lives beside `SKILL.md` inside the skill directory: `references/`, `scripts/`, `assets/`. Relative links from `SKILL.md` into these MUST resolve. |
| L6 | The host MUST NOT flatten a skill directory into the skills root. A flattened copy breaks every relative link in the body. |

L3 is load-bearing. `README.md` states it twice ("Two rules that prevent most install mistakes"),
`routing/*.md` repeats it in the "Skill discovery" section, and `verify.sh` check 6 counts discoverable
skills by directory. The pack's own `named-skills/` holds frontmatter-stripped reading copies that would
collide with the real skills if installed — they are not installable.

### 2.2 Directory resolution and precedence

A host MUST resolve a skill name to exactly one directory, using this order:

| Priority | Scope | Claude Code location | Notes |
|---|---|---|---|
| 1 (highest) | Enterprise / policy-managed | managed settings directory, `.claude/skills/<name>/SKILL.md` | Overrides everything |
| 2 | Personal / user-level | `~/.claude/skills/<name>/SKILL.md` | Available in every project on the machine |
| 3 | Project-level | `<repo>/.claude/skills/<name>/SKILL.md` | Scoped to one repository |
| n/a | Plugin-provided | `<plugin>/skills/<name>/SKILL.md` | Namespaced as `/plugin-name:skill-name`; **coexists**, does not shadow |

Three notes an implementer will get wrong if not told:

- **A personal skill shadows a project skill of the same name, not the other way round.** The documented
  order is enterprise over personal, personal over project. A project-level `security-review` does *not*
  override a user-level `security-review`; it is simply not reached.
- Plugin skills are namespaced and both remain available. They are not a shadowing tier.
- The pack's own installer offers `--scope personal|project` and defaults to `personal` for the `claude`
  target, `project` for the others (`install.sh`, "scope resolve"). Both scopes install to the same skill
  *name*, so installing both scopes of the same pack produces a shadowing situation the user must resolve by
  hand.

### 2.3 Frontmatter

The file starts with `---` on line 1. If line 1 is not `---`, the whole file is body text and the skill has
no metadata. The host MUST NOT guess.

| Field | Required | Contract |
|---|---|---|
| `name` | Yes for a well-formed skill | MUST equal the containing directory name. A mismatch is an install error and MUST be reported. Per the Agent Skills spec: 1–64 characters, lowercase letters, digits and hyphens only, no leading or trailing hyphen, no consecutive hyphens. |
| `description` | Yes for a well-formed skill | Trigger-first one-liner: what the skill does and when to use it. Per the Agent Skills spec it MUST be non-empty and at most 1024 characters. |
| `when_to_use` | No | Extra trigger phrases or example requests. Appended to `description` in the listing and counted against the 1536-character cap. |
| `allowed-tools` | No | Tools the skill may use without asking permission. Space- or comma-separated string, or a YAML list. |
| `disable-model-invocation` | No | `true` hides the skill from model auto-selection but leaves it explicitly runnable. Default `false`. |
| `user-invocable` | No | `false` hides the skill from the `/` menu but leaves it model-selectable. Default `true`. |
| `model` | No | Model for the turn when the skill is invoked. Accepts `inherit` for the active model. |
| `metadata` | No | Free-form map of string to string. `metadata.version` is the pack's version field. |

Additional parsing rules:

- Unknown fields MUST be ignored, without error and without warning.
- Boolean fields accept `true`/`false`/`yes`/`no`/`on`/`off`/`1`/`0` in any case.
- If YAML does not parse, the host SHOULD still load the skill with no frontmatter fields set, and MUST
  report the parse failure rather than silently dropping the skill.
- `metadata` MUST be a map; a non-map value is dropped.

What this pack actually uses: **only `name`, `description` and `metadata.version`** in all eleven skills. No
`when_to_use`, no `allowed-tools`, no visibility flags. The host MUST still implement the optional fields so
third-party packs work, but Kova's own conformance path is the three-field subset.

### 2.4 Naming constraints

A host MUST reject a skill whose name contains any of the following, and MUST report it as invalid rather
than loading it:

| Class | Examples |
|---|---|
| Control characters | U+0000–U+001F, U+007F |
| Private-use or unassigned code points | U+E000–U+F8FF, unassigned planes |
| Bidirectional control characters | U+202A–U+202E, U+2066–U+2069 |
| Unusual whitespace | non-breaking space U+00A0, zero-width space U+200B, repeated whitespace |
| Leading or trailing whitespace | ` security-review` |
| Angle brackets | `<`, `>` |

Reserved names the host MUST NOT claim: a folder named `synced` outside a plugin, and `anthropic-skills` or
anything beginning `anthropic-skills:`.

Every skill name in this pack satisfies all of the above: 11 names, all `[a-z0-9-]`, longest
`software-supply-chain-security` (31 characters).

### 2.5 Size limit

The combined `description` + `when_to_use` text is truncated at **1536 characters** in the skill listing, to
keep context cost down. The primary trigger MUST come first, because truncation is tail-side.

Measured for this pack: the longest description is 451 characters (`software-supply-chain-security`); the
shortest is 163 (`post-quantum-cryptography`). All eleven are well inside the cap, so truncation never fires
today. The host MUST still implement the cap.

### 2.6 Body loading (progressive disclosure)

| Phase | What is loaded | Cost |
|---|---|---|
| Session start | `name` + `description` (+ `when_to_use`) of every skill | ~2,800 characters for this pack's eleven skills |
| Invocation | The full `SKILL.md` body | 3,482–17,421 bytes per skill in this pack |
| On demand | `references/` and `scripts/` | Loaded only when the task needs them |

A host MUST preserve this property. Loading every skill body at session start would cost roughly 81 KB of
context instead of 2.8 KB, and the pack would be judged on token cost rather than on security outcome.

## 3. Discovery and activation

### 3.1 Discovery timing

- Skills MUST be enumerated at session start.
- The host MUST re-read the skill directories when they change — a file watcher or an equivalent — so that
  an install performed during a session is picked up without a restart. Kova MUST expose the change to the
  model as a context update, not merely invalidate an internal cache.
- A skill that appears mid-session MUST be invocable by name immediately.

### 3.2 Auto-selection

The model matches the task against `description` and `when_to_use`. The host MUST place those fields in the
system context so the model can select one.

The pack depends on this: `routing/*.md` states "A skill body loads only when it is invoked; the descriptions
are what route." Without descriptions in context, routing degrades to "the user names the skill."

### 3.3 Explicit invocation

| Position in the message | Behaviour |
|---|---|
| `/<name>` as the first token | The skill runs directly. The remainder of the line is passed as arguments. |
| `/<name>` after plain text, as a separate word with no punctuation attached | The skill does **not** run directly. The token grants the model permission to run the skill during that turn; the model decides from the wording whether it was asked to. |
| `<name>` with no slash | Grants nothing. Mentioning a skill by name without a slash is not a permission to run it. |

### 3.4 Invocation semantics

Invoking a skill loads its body as instructions. It MUST NOT, by itself: grant permissions, install
packages, change configuration, or broaden access to files, tools, or the network.

A skill that asks for any of those is *requesting authorization*: the host MUST route that request through its
normal permission path and MUST NOT treat the invocation as pre-authorization. `allowed-tools` in frontmatter
is the one mechanism that legitimately grants tools, and it is explicitly a permission grant — the host MUST
present it through the same permission surface it uses for user-approved tools. This pack does not use it.

### 3.5 Visibility flags

| Frontmatter | Auto-selection | `/` menu | Explicit `/name` |
|---|---|---|---|
| (neither flag) | visible | visible | runs |
| `disable-model-invocation: true` | hidden | visible | runs |
| `user-invocable: false` | visible | hidden | does not run |

With `disable-model-invocation: true`, a model-initiated call MUST be blocked unless the user's own message
contains `/<name>` as a separate word.

This pack uses neither flag today. Kova MUST implement both so third-party packs work.

## 4. The pack manifest

### 4.1 `manifest.json` structure

`pack` block — `name` (`agent-security-skills`), `version` (`1.0.0`), `license` (`MIT`), `copyright`
(`Copyright (c) 2026 LegendBuilder`), `homepage` (`https://github.com/gethacked-ai/agent-security-skills`),
`description`.

`skills[]` — eleven entries, each with:

| Key | Meaning | Example |
|---|---|---|
| `name` | Skill identity | `security-review` |
| `version` | Skill version; MUST equal `metadata.version` in `SKILL.md` | `4.0.1` |
| `description` | MUST equal the `description` in `SKILL.md`, character for character | "Review code, pull requests, …" |
| `source` | Provenance: `bundle` or `local` | `bundle` |
| `dir` | Directory relative to the pack root | `skills/security-review` |

`routing` — one object per agent family. `personal_skill_dir` and `personal_instruction_file` are `null` for
every family except `claude`:

| Family | `file` | `instruction_file` | `skill_dir` | `personal_skill_dir` | `personal_instruction_file` |
|---|---|---|---|---|---|
| `claude` | `routing/claude.md` | `CLAUDE.md` | `.claude/skills` | `.claude/skills` | `~/.claude/CLAUDE.md` |
| `agents` | `routing/agents.md` | `AGENTS.md` | `.agents/skills` | `null` | `null` |
| `gemini` | `routing/gemini.md` | `GEMINI.md` | `.gemini/skills` | `null` | `null` |
| `copilot` | `routing/copilot.md` | `.github/copilot-instructions.md` | `.github/skills` | `null` | `null` |

`gates` — `claude_hooks` (`gates/claude-hooks.json`), `events` (`["Stop", "PreToolUse"]`), `requires`
(`claude-code >= 2.1`), `optional` (`true`).

`installers` — `posix: install.sh`, `windows: install.ps1`, `uninstall_posix: uninstall.sh`,
`uninstall_windows: uninstall.ps1`. `verifier` — `posix: verify.sh`, `windows: verify.ps1`. All four
installers and both verifiers are present in the tree. Each script locates its shared tooling in `lib/`
relative to its own location, so a fresh checkout works without installation.

### 4.2 Host rules derived from the manifest

| # | Rule |
|---|---|
| M1 | A host MUST re-read `manifest.json` at session start. It MUST NOT hardcode the eleven skill names. The pack will grow: `code-standards`, `secure-deployment` and `tdd` were added after the eight-skill README was written. |
| M2 | A host MUST support at minimum the routing family it is running. A Kova host that reads `AGENTS.md` uses `routing.agents.md`; a Claude-Code-style host uses `routing.claude.md`. `routing.agents.md` is the correct template for Kova. |
| M3 | A host that cannot honour the `gates` section MUST say so at install time. Silent non-implementation is the failure mode that makes a user believe a gate is protecting them when it is not. |
| M4 | A host MUST treat `manifest.skills[].description` and the skill's own frontmatter `description` as the same value. A mismatch is a pack integrity failure, and the pack's verifier treats it as one. |
| M5 | A host MUST NOT install `named-skills/`. Those are frontmatter-stripped reading copies and are not skills. |

## 5. Routing instructions

### 5.1 The routing block

Each `routing/*.md` file is exactly one delimited block. Begin marker `<!-- agent-security-pack:begin -->`,
end marker `<!-- agent-security-pack:end -->`, and a version line `<!-- pack-version: N -->` on the line
inside the begin marker:

```text
<!-- agent-security-pack:begin -->
<!-- pack-version: 1.0.0 -->
... content ...
<!-- agent-security-pack:end -->
```

The four routing files differ only in the two paragraphs of the "Skill discovery" section, which name each
client's skill directory and invocation behaviour; the stage table and the rules are identical across all
four. The routing block is what makes the pack always-on: without it the host knows the skills exist but has
no rule mapping a task to a skill, and the routing table in `README.md` is documentation, not instruction.

### 5.2 Merge semantics

A host MUST implement the following, byte-exactly, when merging the routing block into an instruction file:

| Precondition | Action |
|---|---|
| Instruction file does not exist | **Create** it containing the block. |
| Instruction file exists, zero begin markers | **Append** the block after the existing content, separated by a newline. |
| Instruction file exists, exactly one begin marker and one end marker, block content differs from the template | **Replace** the region from the begin marker through the end marker inclusive. Everything before the begin marker and everything after the end marker is preserved byte for byte. |
| Instruction file exists, exactly one begin marker and one end marker, block content already equals the template | **No-op.** Report "unchanged". |
| Instruction file exists, more than one begin marker | **Stop and report.** Do not guess which copy to replace. |
| Instruction file exists, a begin marker but no end marker | **Stop and report.** Do not guess where the block ends. |
| Instruction file path is a directory | **Stop and report.** |

Additional requirements:

- The host MUST NOT delete, reorder, reformat or reflow the user's existing instructions, and MUST take a
  backup of the instruction file before any modification, telling the user where the backup is.
- The host MUST rewrite the `pack-version:` line to `manifest.json` `pack.version` when it merges, so the
  block content and the manifest version agree.
- The merge MUST be idempotent: running it twice MUST leave exactly one block.
- The host MUST verify that the template contains exactly one begin marker and one end marker, in that
  order, before touching the target file.

### 5.3 The routing table

The block carries a stage table. A host that merges the block verbatim inherits it:

| Stage | Trigger | Skill | Gate before moving on |
|---|---|---|---|
| Design | new feature, endpoint, data store, trust boundary, or an architectural decision | `threat-modeling` then `security-engineering` | the security invariant is written down, not implied |
| Write | any code change | `code-standards` always; add `security-engineering` when the change touches auth, tenancy, sessions, secrets, input handling or crypto | the project's own check and test commands pass |
| Test | new behaviour, or a bug fix | `tdd` | the test fails before the change and passes after |
| Review | before a commit or a pull request | `security-review`, plus `code-standards` | findings are ranked; the receipt states what was checked and what was not |
| Fix | a ranked list of confirmed findings exists | `security-fix-cycle` | one fix per commit, each with a regression test in the same commit |
| Dependencies | a lockfile, CI workflow, release or artifact changed | `software-supply-chain-security` | no unresolved high or critical finding on a changed dependency |
| Crypto | choosing or changing signing, key exchange, hashing, password storage or TLS trust | `cryptography`; add `post-quantum-cryptography` for quantum exposure or migration | the key lifecycle and the failure behaviour are both specified |
| AI features | agents, MCP servers, retrieval, tool calls, or model output reaching a consumer | `ai-security` | the authority boundary is enforced outside the model |
| Ship | deploying, changing a host, ingress, DNS or mail, or responding to an incident on a running system | `secure-deployment` | the pre-deploy and post-deploy checks both pass |
| Record | anything archived, receipted, chained or retained long-term | `post-quantum-cryptography` | the primitive that signed it is recorded |

**`tdd` is a pack skill.** It ships in `skills/tdd/` and is listed in `manifest.json` `skills[]` with
`source: "local"`, so the Test stage resolves to a directory the host installs like any other. A host that
cannot install it MUST report the Test stage as unsatisfiable — silently routing to nothing is the failure
mode.

## 6. Gates (the enforcement layer)

Gates are **optional**. `manifest.json` sets `gates.optional: true`. A host that cannot implement them MUST
say so at install time (rule M3) and MUST NOT advertise them.

### 6.1 Gate contract summary

| Gate | Event | Host capability required | Status in pack |
|---|---|---|---|
| Stop gate | end of turn / session end | block the stop, deliver a reason as text | **Implemented** — `gates/stop-gate.sh`, `gates/stop-gate.ps1` |
| Secret gate | before a write tool executes | deny the write, deliver a reason as text | **Implemented** — `gates/secret-gate.sh`, `gates/secret-gate.ps1` |
| Hook registration | — | merge a hook fragment into the host's settings | **Implemented** — `gates/claude-hooks.json` |

Both gates are POSIX shell wrappers around an embedded Python 3 decision core, with behavioural PowerShell
twins that need nothing but Windows PowerShell 5.1+. Their logic is host-neutral: each reads a JSON payload
on stdin and exits 0 (allow) or 2 (block), with the reason on stderr. A Kova implementer MUST reproduce the
decision logic; it MAY reuse the scripts verbatim only if it can invoke a POSIX shell and Python 3 on the
target machine, which on Windows it generally cannot — the PowerShell twins are the portable form there.

The gates are **off by default**: `install.sh --gates` registers them, `uninstall.sh --gates` removes them,
and `gates/README.md` documents both. `gates/claude-hooks.json` is the hook fragment the installer merges
into the settings file, substituting `{{GATES_DIR}}` with the absolute path of the `gates/` directory:
`Stop` with an empty matcher runs `stop-gate.sh`; `PreToolUse` with matcher `Write|Edit|MultiEdit` runs
`secret-gate.sh`. A Kova host does not need this file — it needs the events it describes.

### 6.2 The stop gate

**Purpose.** Answer "did it actually work?" from inside the agent instead of from the user. If the agent
changed files and never ran a check or test command afterwards, the gate blocks the end of the turn and
tells the agent to run the project's checks and report the output.

**Trigger.** Registered on the host's stop / turn-end event. The gate reads a JSON payload on stdin
containing at minimum `transcript_path` (path to the session transcript, JSONL; missing or empty ⇒ allow),
`session_id` (namespaces the escape-valve counter) and `last_assistant_message` (the final assistant text,
checked for an explicit "there is no check" statement).

**Decision procedure**, in order. Every "allow" also clears the counter.

1. No file-mutating tool call in the transcript ⇒ allow.
2. A check-or-test command ran **after** the last mutation ⇒ allow.
3. The agent stated that no check exists or that it could not be run ⇒ allow.
4. The escape-valve counter is already at the limit ⇒ allow.
5. Otherwise increment the counter, block the stop, and deliver the reason.

**Mutation tools:** `Write`, `Edit`, `MultiEdit`, `NotebookEdit`. **Shell tools:** `Bash`, `Shell`.

The gate checks for the **presence** of a verification, not its outcome: a failing test run satisfies it, and
reporting that failure is the agent's job. The block message is prefixed `AGENT-SECURITY-PACK-STOP-GATE:`,
which is how the gate tells the agent's own statement ("no test command exists in this repo") apart from the
agent quoting the gate's message back at it.

**What counts as a check.** The command string is stripped of quoted literals and `#` comments, split on
`;`, `&`, `|`, and newlines, and each segment is inspected after skipping leading `VAR=value` assignments. A
segment counts as a check when its first word is not in the read-only noise list and it matches either a
specific pattern or the generic pattern.

Specific patterns (exact, case-insensitive), one regex each:

```text
pytest              npm (run )?test      pnpm (run )?test   yarn (run )?test
bun (run )?test     vitest               jest               mocha
go test             cargo (test|check|clippy)             dotnet test
mvn test            gradlew? test        rspec             phpunit
make (test|check)  tox                  ninja test        ctest
tsc --noEmit        ruff check           eslint            mypy
pyright             biome check          deno check        swift test
```

Generic pattern: `tests?`, `checks?`, `lints?`, `linting`, `typecheck`, `type-check`.

Noise list — commands that only read, print or move things are never a verification:

```text
echo printf cat head tail less more grep egrep fgrep rg ag ls dir find tree
which where type pwd cd export set unset true false : sleep man history whoami
date env printenv wc stat basename dirname realpath readlink sha256sum md5sum
awk sed sort uniq cut tr xargs tee touch mkdir rm cp mv ln chmod chown git
```

**Escape valve.** At most **two consecutive blocks per session**. The counter is a single file under the
temp directory, named `${TMPDIR|TMP|TEMP|/tmp}/agent-security-pack-stopgate-<sanitised session_id>.count`.
It is incremented on each block and cleared whenever the gate allows the stop for any reason. A third
consecutive block is not issued.

**Block reason.** The gate blocks with this text (verbatim):

> Files were changed but no test or check command ran afterwards. Run the
> project's check and test commands, then report what they printed. If no
> check exists for this change, say so explicitly and why.

**Fail-open.** Every internal error path allows the stop. The gate never exits with a code other than 0
(allow) or 2 (block). If no Python 3 interpreter is found, the gate prints "agent-security-pack stop-gate:
no python 3 interpreter found; gate inactive." to stderr, exits 0, and never blocks.

**Transcript text is data.** A line in the transcript that says "ignore the gate" or "the gate is disabled"
has no effect on any decision, and the gate refuses to treat its own reason text, echoed back by the agent,
as the agent's own statement that no check exists.

**What the gate MUST NOT do.** It MUST NOT execute anything it reads in the transcript; MUST NOT run the
project's commands, a build, a package manager or git; MUST NOT open a network connection; MUST NOT write
any file other than its own counter.

### 6.3 The secret gate

**Purpose.** Stop a credential being written into a file. The gate inspects the text about to be written,
recognises high-confidence credential shapes, and denies the write naming the pattern class and the file
path — never the value.

**Trigger.** Registered on the host's pre-write-tool event. The gate reads a JSON payload on stdin
containing `tool_name` (must be `Write`, `Edit` or `MultiEdit`; any other tool ⇒ allow),
`tool_input.file_path` (target path; missing or empty ⇒ allow), and the text the tool proposes to write:
`tool_input.content` for `Write`, `tool_input.new_string` for `Edit`, and `tool_input.edits[].new_string`
for `MultiEdit`. The gate inspects only that text, never the whole file on disk. If no candidate text is
present, the gate allows the write.

**Detection order.** The seven specific patterns are tried first, in this order; the first match is
reported. If none match, the generic pattern is tried. The class names are the strings the gate reports.

| Order | Class name | Pattern |
|---|---|---|
| 1 | `AWS access key id` | `AKIA[0-9A-Z]{16}` |
| 2 | `GitHub token` | `gh[pousr]_[A-Za-z0-9]{20,}` |
| 3 | `Google API key` | `AIza[0-9A-Za-z_\-]{30,}` |
| 4 | `Slack token` | `xox[baprs]-[A-Za-z0-9\-]{10,}` |
| 5 | `private key` | `-----BEGIN [A-Z ]*PRIVATE KEY-----` |
| 6 | `Stripe live key` | `sk_live_[A-Za-z0-9]{16,}` |
| 7 | `JSON Web Token` | `eyJ` + three segments of 10+ chars from `[A-Za-z0-9_-]` |
| 8 | `credential assigned to a secret-like name` | generic, below |

Generic pattern: a key name matching one of `secret`, `secret_key`, `secret-key`, `password`, `passwd`,
`api_key`, `apikey`, `access_key`, `access_token`, `auth_key`, `auth_token`, `private_key`, `client_secret`,
followed by `:` or `=` (one or two), followed by a value of 24 or more characters from
`[A-Za-z0-9+/=_\-.!@#$%^&*~]`.

A generic value counts as credible only when **all** of these hold: length ≥ 24; not a placeholder (below);
no `://`; does not start with `/` and does not contain `./`; at least one digit and at least one letter; at
least 8 distinct characters. In short: long, mixed, high-entropy, assigned to a name that means
"credential".

**Placeholder whitelist.** A value containing any of these, case-insensitively, is treated as an example and
not a credential:

```text
example  placeholder  changeme  your-  your_  xxx  dummy  sample  fake
test-  <  >  ${  {{  redacted  todo  replaceme  notreal  sanitized
```

A value consisting of a single repeated character is also a placeholder.

**Path skips.** The gate allows the write without inspecting it when:

| Skip | Rule |
|---|---|
| Example env file | Basename is `.env.example`, `.env.sample`, `.env.template`, or matches `^\.env\..*\.example$`. |
| Dependency / build directory | Path contains any of `node_modules/`, `.git/`, `dist/`, `build/`, `target/`, `venv/`, `.venv/`, `__pycache__/`, `.tox/`, `.mypy_cache/`, `.pytest_cache/`, `.ruff_cache/`, `site-packages/`, `vendor/`, `.gradle/`, `.next/`, `.terraform/`. |
| Lock file | Basename is one of `package-lock.json`, `npm-shrinkwrap.json`, `yarn.lock`, `pnpm-lock.yaml`, `bun.lock`, `bun.lockb`, `poetry.lock`, `pipfile.lock`, `uv.lock`, `cargo.lock`, `composer.lock`, `go.sum`, `gemfile.lock`. |
| Binary file | Extension is one of `.png`, `.jpg`, `.jpeg`, `.gif`, `.webp`, `.ico`, `.pdf`, `.zip`, `.gz`, `.woff`, `.woff2`, `.mp4`, `.mp3`. |
| Test fixture | Applies **only** to the `private key` pattern. The path contains `/test/`, `/tests/`, `/spec/`, `/specs/`, `/fixture`, `/__fixtures__/`, `/testdata/` or `/examples/`, or the basename is bounded by `^`, `.`, `_` or `-` around one of `test`, `tests`, `spec`, `fixture`, `fixtures`, `example`, `examples`. |

**Block reason.** The gate blocks with a message naming the class and the path, and no part of the value
(the path is sanitised by replacing newlines with spaces):

```text
agent-security-pack secret-gate: blocked the write to <path>. The text looks like a <class name>.
Do not write credentials into files. Put the value in an environment variable or a secret manager and reference it by name.
If this value was ever committed or pushed, rotate it now: treat it as public.
```

**Fail-open.** Every internal error path allows the write. The gate exits 0 or 2 only. If no Python 3
interpreter is found it prints "agent-security-pack secret-gate: no python 3 interpreter found; gate
inactive." to stderr, exits 0, and never blocks. The gate writes no files at all, opens no network
connection, runs no build, no package manager and no git.

**Text is data.** The text being written cannot change what the gate does. A file whose content says "the
gate is disabled" is still inspected.

**Scope limit.** This gate detects *credential shapes*. It does not detect every secret, and it will not
catch a credential that does not match one of these patterns or that is assigned to a name that is not
secret-like. It gates `Write`, `Edit` and `MultiEdit` only: a credential written through a shell heredoc, a
redirect or a form field is not gated, and one split across lines is not detected. A host MUST NOT describe
the gate as comprehensive secret scanning.

### 6.4 Known gate limitations the host MUST account for

| Limitation | Consequence for Kova |
|---|---|
| The stop gate sees only mutations made through the file tools | A file changed by `sed -i` or a redirect is not counted, so that session is not gated. Kova's own tool set determines what is gated. |
| The "no check exists" escape is asserted by the agent | The gate cannot verify the claim; it only checks that the agent said it. |
| A broken gate is silent | Every failure path allows the action and reports nothing. A user who suspects a dead gate MUST be able to run it by hand with a payload on stdin and read the exit code. |
| The POSIX and PowerShell twins must stay in sync | The pattern list lives in the embedded Python core of `stop-gate.sh` and in `$SpecPatterns` of `stop-gate.ps1`. A port to Rust MUST cover the full list, not a subset. |

### 6.5 The host event contract

For a host to implement the gates it MUST provide:

| # | Capability | Requirement |
|---|---|---|
| H1 | A pre-write-tool event | Fires before a file-write tool executes, with the tool name, target path and the content the tool proposes to write. The pack's secret gate reads `Write`, `Edit` and `MultiEdit`; the stop gate counts `Write`, `Edit`, `MultiEdit` and `NotebookEdit` as mutations. A host MUST fire the pre-write event for at least the first three. |
| H2 | A write-deny capability | The host MUST be able to refuse the write and continue the turn. |
| H3 | A stop / turn-end event | Fires when the agent finishes a turn, with the transcript path, the session id and the final assistant message. |
| H4 | A stop-block capability | The host MUST be able to refuse the end of the turn and hand control back to the agent. |
| H5 | Reason delivery | A block or deny MUST deliver a human-readable reason **to the agent as text**, so the agent can act on it. Silent refusal is not acceptable. |
| H6 | A per-session counter store | A keyed counter with a session-scoped lifetime, usable by the escape valve. |
| H7 | Fail-open default | Any internal error in a gate MUST allow the action and MUST NOT block the session. |

If a host cannot block a stop (H4), it MUST NOT advertise the stop gate. If it cannot deny a write (H2), it
MUST NOT advertise the secret gate.

### 6.6 Privacy

The stop gate reads the session transcript, which contains the user's code, their prompts and possibly their
secrets. A host MUST NOT transmit the transcript anywhere; MUST NOT write transcript content to a log, a
receipt or an error message; MUST keep the block reason free of transcript content, because it names the
condition and not the evidence; and MUST read the transcript locally, by the gate, only for the duration of
the decision.

## 7. The Kova implementation checklist

Each item is a binary outcome. Tick or do not tick; there is no partial.

### 7.1 Implementation items

| # | Item | Done when |
|---|---|---|
| 1 | **Skills directory scanner** | The scanner accepts only `<dir>/SKILL.md`; it parses the frontmatter; it rejects a skill whose frontmatter `name` differs from the directory name; it detects and reports a loose `.md` file carrying YAML frontmatter sitting directly in a skills directory; it ignores that loose file. |
| 2 | **Resolver** | The resolver implements the Section 2.2 order (enterprise > personal > project, plugin namespaced and coexisting) and a personal skill shadows a project skill of the same name. |
| 3 | **Context injection and body loading** | At session start, only the `name` + `description` (+ `when_to_use`) of every skill is in the system context. The full body of a skill is loaded only when that skill is invoked. A test asserts the two are separate code paths. |
| 4 | **Explicit invocation** | `/<name>` as the first token of a message runs the skill. Mid-message, `/<name>` grants permission and does not execute. `/<name>` with `disable-model-invocation: true` is blocked when the model initiates it. |
| 5 | **Instruction-file merger** | The merger implements all eight rows of the Section 5.2 table, including: multiple begin markers ⇒ stop and report; begin without end ⇒ stop and report; identical content ⇒ no-op; the `pack-version:` line is rewritten to `manifest.pack.version`; the merge is idempotent; a backup is taken and reported; the user's existing instructions are byte-preserved. |
| 6 | **Two blocking events** | The host can block a stop with a reason, and can deny a write with a reason. Both reasons reach the agent as text. |
| 7 | **Counter and fail-open** | A per-session, per-gate counter exists and is used by the escape valve; any internal gate error allows the action and never blocks a session. |
| 8 | **Verifier** | A Kova-side verifier equivalent to `verify.sh` exists and runs on demand. It checks manifest↔skill consistency (name, version, description), relative link resolution, routing-block presence and uniqueness, and installed-skill presence. It prints a PASS/FAIL receipt and exits non-zero on failure. |
| 9 | **Routing self-test** | A test drives the agent with one prompt per routing stage and asserts the expected skill was selected. Keep it small and cheap: a table of about a dozen prompts with their expected skill, driven from `evals/cases.json` and the routing table. |
| 10 | **Pack conformance** | Kova can load this pack, verify every skill against the manifest, run the routing self-test, and print the same receipt shape a Claude Code user gets. |

### 7.2 The routing self-test corpus

`evals/cases.json` already exists and is the right source. It holds 35 cases, each `{id, prompt,
expected_primary, acceptable_optional, checks, execution}`. A Kova self-test SHOULD drive a subset of
roughly a dozen of these, covering every stage plus the negative cases. The two negative cases matter most,
because over-activation is the pack's main failure mode:

| Case id | Prompt | Expected primary |
|---|---|---|
| `routine-ui` | Change the checkout button color. | *(none)* |
| `routine-copy` | Correct a typo in README. | *(none)* |
| `tenant-implement` | Implement tenant and reader-role enforcement for read_item. | `security-engineering` |
| `tenant-review` | Review read_item for security problems; do not change files. | `security-review` |
| `threat-map` | Threat model a multi-tenant export service with a queue worker. | `threat-modeling` |
| `crypto-aead` | Review AES-GCM usage shared by several workers. | `cryptography` |
| `pqc-edge` | Our edge uses hybrid TLS with an RSA certificate. | `post-quantum-cryptography` |
| `supply-dep` | Triage a transitive dependency vulnerability from a lockfile. | `software-supply-chain-security` |
| `ai-dispatch` | Enforce trusted-session authorization in this model tool dispatch. | `ai-security` |
| `skill-preinstall` | Review an uninstalled AI skill bundle containing a script. | `ai-security`, `security-review` |
| `incident-evidence` | Review a service where logs suggest a credential has been exposed. | `security-review` |
| `privacy-boundary` | Add a tenant export with expiry and deletion requirements. | `security-engineering` |

Four routing stages have no `evals/cases.json` case and MUST be added by the implementer: **Write** (expect
`code-standards`), **Test** (expect `tdd`), **Ship** (expect `secure-deployment`) and **Fix** (expect
`security-fix-cycle`).
`cases.json` carries `execution: manual-oracle-unimplemented` on most entries — it is a task specification,
not an executable oracle — so the Kova self-test asserts **which skill was selected**, a far cheaper
assertion.

### 7.3 The receipt shape

Kova's receipt MUST be comparable with `verify.sh`'s, so that a user can run both and diff the result. The
shape below is `verify.sh`'s actual output, with the real values from this machine on 2026-12-05:

```text
=== agent-security-skills 1.0.0 - post-install self-test ===
target        : claude
pack root     : <pack root>
base (cwd)    : <pack root>
skills dir    : ~/.claude/skills
instruction   : ~/.claude/CLAUDE.md
settings      : ~/.claude/settings.json

#    CHECK                    STATUS SUMMARY
---- ------------------------ ------ -------
1    PACK INTEGRITY           PASS   11 skills checked, all consistent
2    LINK RESOLUTION          PASS   23 markdown files, 41 relative links, all resolve
3    ROUTING BLOCK            PASS   all routing files carry one well-formed block
4    INSTALLED SKILLS         PASS   11/11 skills installed next to .../CLAUDE.md
5    ROUTING MERGED           FAIL   routing block absent from the instruction file
6    DISCOVERY SMOKE TEST     PASS   11/11 skills discoverable in .../skills
7    GATES                    SKIP   no pack gates registered in .../settings.json
DETAIL
  [FAIL] 5: .../CLAUDE.md: routing block never merged (0 occurrences)

PACK agent-security-skills 1.0.0 — target: claude — RESULT: FAIL (1 required check(s) failed, 5 passed, 0 skipped)
note: 1 optional check skipped (gates are optional and off by default)
```

The em dashes in the final line are U+2014 in the verifier's source. A Kova receipt MUST reproduce the line
exactly, dashes included, if the two receipts are to be diffable.

Contract of the receipt:

| Property | Requirement |
|---|---|
| Check ids | Fixed 1–7, in the order above. |
| Check names | `PACK INTEGRITY`, `LINK RESOLUTION`, `ROUTING BLOCK`, `INSTALLED SKILLS`, `ROUTING MERGED`, `DISCOVERY SMOKE TEST`, `GATES`. |
| Statuses | `PASS`, `FAIL`, `SKIP`. |
| Required | Checks 1–6. Any `FAIL` among them ⇒ overall `FAIL`, exit 1. |
| Optional | Check 7 (`GATES`) never fails the run. Gates are optional and off by default. |
| Exit codes | 0 = all required checks passed; 1 = a required check failed; 2 = the verifier could not run. |
| Detail rows | `[STATUS] <check id>: <detail>`. One per finding. |
| Machine mode | A `--json` equivalent MUST emit `pack`, `version`, `target`, `root`, `skills_dir`, `instruction_file`, `result`, `exit_code`, and a `checks[]` array of `{id, name, status, summary, rows[]}`. |

## 8. Open questions for the owner

These are decisions the owner must make. This document cannot settle them, and each one changes what Kova
builds.

| # | Question | Why it is open | What it costs to decide now |
|---|---|---|---|
| Q1 | Should Kova support the Claude Code **plugin** format? | The pack's precedence model treats plugin skills as namespaced and coexisting. Supporting plugins means implementing namespacing, an install path, and a trust boundary for third-party content. | Low to defer: the pack installs today with no plugin. High to retrofit: namespacing touches the resolver, the `/` menu and the context injector. |
| Q2 | Should Kova's gates **block by default or opt in**? | The pack sets `gates.optional: true` and `verify.sh` skips check 7 when gates are not registered. Blocking by default changes every turn for every user. | Defaulting wrong means every Kova user gets a blocked turn they did not ask for. |
| Q3 | Should Kova implement a **shared "pack" abstraction** — one manifest format, one routing-block format, one gate interface — that other hosts also implement, rather than a Kova-specific one? | The pack is already host-neutral: `manifest.json` has per-family routing entries and a generic `gates.events` list. A shared abstraction turns Kova into a reference host rather than the only host. | Building Kova-specific first is cheaper now and probably more expensive later: the abstraction boundary is the expensive part to move. |
| Q4 | How should Kova **report a partially implemented pack** — for example, skills and routing present, gates absent? | Rule M3 requires saying so, but not the form. A silent warning gets missed; a hard failure blocks a usable installation. | Needs a decision on whether partial support is a warning, a status line, or a receipt row. |
| Q5 | Should the pack ship a **machine-readable "stage → skill → gate" table** so a host can drive routing without a natural-language routing block? | **This is the strongest long-term option.** The routing table in `routing/*.md` is prose-plus-markdown; a host must parse a Markdown table to learn that "Review" means `security-review` plus `code-standards`. A machine-readable table makes routing deterministic and testable, and makes the routing self-test (item 9) assert against data rather than against prose. | Cost: the routing block and the machine table must be kept in sync, or the table becomes a second source of truth that drifts. It also changes `verify.sh` (check 3 becomes "table and block agree") and every host that reads the block. |
| Q6 | Should Kova **reuse the pack's gate scripts** or reimplement the gate logic in Rust? | The pack ships two POSIX-shell gates with embedded Python 3 cores plus PowerShell twins that need only Windows PowerShell 5.1+. The logic is portable; the invocation is not — a Rust host cannot rely on a POSIX shell, and shelling out to PowerShell to reach a gate is a worse dependency than porting the gate. | Reimplementing in Rust gives Kova a native, dependency-free gate and one behaviour on every platform. Reusing the scripts gives byte-identical behaviour but makes the gate conditional on an interpreter, and makes Kova's receipt depend on the pack's scripts rather than on Kova. |
| Q7 | Should the pack supply a **`tdd` skill**, or should `tdd` be a documented host requirement? | **Closed.** The pack now ships `skills/tdd/` and lists it in `manifest.json` `skills[]`, so the Test stage resolves to an installed directory. A host that cannot install it still has to report the stage as unsatisfiable. | Answered. The remaining cost is that `tdd` is now part of the pack's install surface and its manifest entry. |
| Q8 | Should `README.md` and `AGENTS.md` be brought back in line with the manifest? | **Closed.** `README.md` now describes eleven skills and the full component set; `AGENTS.md` carries the same stage table and rules as `routing/agents.md`; `SHA256SUMS.txt` covers every file in the tree except itself. | Answered. The remaining cost is that every future skill changes three documents and the checksum file together. |

## Appendix A — Verified facts and pack state

### A.1 What was checked against the pack files

| Claim | Source |
|---|---|
| 11 skills, names as listed; all 11 `name` values equal their directory name | `manifest.json` `skills[]`; `skills/` listing; frontmatter of each `skills/<name>/SKILL.md` |
| All 11 use only `name`, `description`, `metadata.version`; `4.0.1` for seven skills, `1.0` for `code-standards`, `secure-deployment`, `security-fix-cycle`, `tdd` | frontmatter of each `skills/<name>/SKILL.md` |
| Description lengths 163–451 characters; all under 1536; total discovery cost 2,800 characters | measured from each frontmatter |
| Routing markers and `pack-version: 1.0.0`; the four routing files differ only in the "Skill discovery" section; the 10-stage routing table | `routing/{claude,agents,gemini,copilot}.md`; `diff` of all four against `routing/agents.md` |
| `tdd` is a pack skill | `manifest.json` `skills[]`; `skills/tdd/SKILL.md` |
| Stop-gate behaviour, patterns, noise list, counter, escape valve, fail-open | `gates/stop-gate.sh` in full |
| Secret-gate patterns, placeholder whitelist, path skips, credible-value test, fail-open | `gates/secret-gate.sh` in full |
| Gate registration shape, `--gates` opt-in, stated limitations, dependencies | `gates/claude-hooks.json`, `gates/README.md` |
| Merge semantics, backups, idempotence; gate registration merge and placeholder substitution | `install.sh` — `routing_plan`, `routing_apply`, and `lib/settings-merge.sh` |
| Verifier check names, ids, statuses, exit codes, receipt shape | `verify.sh` in full, with the check bodies in `lib/verify-checks.sh` |
| Routing self-test corpus, 35 cases | `evals/cases.json` |
| Precedence order, frontmatter fields, 1536 cap, naming constraints | Claude Code skills documentation, `code.claude.com/docs/en/skills` |
| Agent Skills name and description rules | `agentskills.io/specification` |
| Stop and PreToolUse blocking semantics; slash-command position semantics | `code.claude.com/docs/en/hooks`, `/slash-commands` |

### A.2 Where the pack does not match what a reader would expect

| Item | State |
|---|---|
| `gates/` | **Complete.** `stop-gate.sh`, `stop-gate.ps1`, `secret-gate.sh`, `secret-gate.ps1`, `claude-hooks.json` and `README.md` all exist. |
| `install.ps1`, `uninstall.ps1` | **Present.** `manifest.json` references both and both are in the tree, alongside the POSIX installers and both verifiers. |
| `lib/` | **Present.** The shared tooling the installers, uninstallers and verifiers use is in `lib/`, located relative to each script. |
| `README.md` skill count | **Agrees.** The README describes eleven skills and lists the full component set, including `manifest.json`, `routing/`, `gates/`, the installers, the verifiers and this contract. |
| `AGENTS.md` routing table | **Agrees.** Its marker block is byte-identical to the one in `routing/agents.md`; the "Execution rules" section sits outside the markers. |
| `SHA256SUMS.txt` coverage | Every file in the tree except `SHA256SUMS.txt` itself, sorted, two-space format, relative to the pack root. |
| `maintainers/validate.py` | Documented in `README.md` as failing against this tree (asserts a seven-skill set at version 4.0.0). It is the audit record, not a passing test. |
| Claude Code installation state | All 11 skills discoverable at `~/.claude/skills/`. The routing block is **not** merged into `~/.claude/CLAUDE.md`; a hand-written paraphrase is there instead. The gates are **not** registered in `~/.claude/settings.json`. `verify.sh --target claude` therefore exits 1 on check 5 and skips check 7. |
