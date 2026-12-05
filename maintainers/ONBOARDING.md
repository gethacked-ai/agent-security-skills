# Bundle 4.0.1 onboarding review — 2026-12-04

Documentation-only release. Canonical skills, reading exports and evaluation fixtures are byte-identical to bundle 4.0.0. Skill version remains 4.0.0. No new behavioral or security claims.

## Design and challenge

- A README is not necessarily loaded automatically. A concise AGENTS.md is provided for merging into the client's project instructions, with explicit manual reading as fallback. It must not replace existing project rules.
- Routing guidance is persistent, so it avoids duplicating specialist procedures; no blanket scan or mandatory activation. More reliable routing is a hypothesis, not a measured improvement.
- Installation is project-local by default, preserves whole directories and checks conflicts, precedence and discovery. No installer, remote execution, automatic update, permission expansion or mandatory new dependency.
- A public release URL does not exist. Use the supplied trusted archive/path or an exact owner-approved URL, never invent a registry identifier. A bundled manifest verifies content consistency, not publisher authenticity.
- Client paths and project context behaviors vary by version. Primary docs consulted: [Codex skills](https://learn.chatgpt.com/docs/build-skills), [Codex project instructions](https://learn.chatgpt.com/docs/agent-configuration/agents-md), [Claude skills](https://code.claude.com/docs/en/skills), [Claude memory](https://code.claude.com/docs/en/memory), [Copilot CLI skills](https://docs.github.com/en/copilot/how-tos/copilot-cli/customize-copilot/add-skills), [Copilot CLI instructions](https://docs.github.com/en/copilot/how-tos/copilot-cli/customize-copilot/add-custom-instructions), [Gemini CLI skills](https://geminicli.com/docs/cli/skills/), [Gemini project context](https://geminicli.com/docs/cli/gemini-md/), [Agent Skills specification](https://agentskills.io/specification). Other clients require their own documented setup.

## Checks executed

- Local structural validator passed all seven skill entries and their references/exports; see structure-results.json.
- Byte comparison against original archive passed for canonical skills, named exports and evaluation fixtures.
- Seven routing entries and seven README skill links verified.
- Temporary directory copy simulation passed for .agents/skills, .claude/skills, .github/skills and .gemini/skills, preserving each resource's bytes. This tests packaging, not native discovery.
- README local link checks, regenerated file manifest and ZIP integrity checks passed during packaging.

Prior technical test records are retained, not newly executed in this documentation release. Native client discovery, comparative performance, independent security review and live NVD interoperability remain unverified. No distribution license or canonical public download URL has been selected. The smoke requests in the README are for the recipient to execute with their actual coding agent.
