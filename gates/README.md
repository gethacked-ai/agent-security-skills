# Enforcement gates

Two Claude Code hooks that turn the skills from advice the user has to police into
something the session applies to itself. Both are **optional and off by default**.
Both are implemented for Claude Code only; other clients ignore this directory.

| Gate | Hook | Blocks | Exit code |
|---|---|---|---|
| `stop-gate` | `Stop` | ending a session that changed files without running a check | 2 |
| `secret-gate` | `PreToolUse` on `Write`, `Edit`, `MultiEdit` | writing a credential into a file | 2 |

Exit code 0 allows the action, exit code 2 blocks it and feeds stderr back to the
agent as the reason to continue. Any other exit code would be a non-blocking error
surfaced to the user, so these scripts never use one: they exit 0 or 2, and 0 covers
every failure.

## stop-gate — "did it work?"

Reads the session transcript and works out two things: whether the session mutated any
file (a `Write`, `Edit`, `MultiEdit` or `NotebookEdit` tool call) and whether, *after*
the last such mutation, the session ran a command that looks like a check or a test
(`pytest`, `npm test`, `cargo clippy`, `tsc --noEmit`, `ruff check`, `eslint`, `mypy`,
`make test`, `ctest`, `tox`, this pack's own `verify.sh` / `verify.ps1`, or any command
containing `test`, `check` or `lint` as a word). No mutation means nothing to verify,
so the stop is allowed. A mutation with no later check means the agent has not
demonstrated that its change works, so the stop is blocked and the agent is told to
run the project's check and test commands and report what they printed — or to say
explicitly that no check exists for the change and why.
The check is for the *presence* of a verification, not its outcome: a failing test run
still satisfies the gate, and reporting the failure is the agent's job.

## secret-gate — "is that a credential?"

Runs before a file is written or edited, and inspects only the text about to be
written. It blocks on high-confidence credential shapes — an AWS access key id, a
GitHub token, a Google API key, a Slack token, a private key header, a Stripe live
key, a JWT, or a long high-entropy value assigned to a name like `secret`,
`password`, `api_key`, `access_token` or `client_secret`. It allows the write when
the value is obviously a placeholder (`example`, `placeholder`, `changeme`, `your-…`,
`xxx`, `dummy`, `sample`, `fake`, `test-`, `<…>`, `${…}`, `{{…}}`, `REDACTED`,
`TODO`), when the value is a URL or a plain word, when the target is an example env
file (`.env.example`, `.env.sample`, `.env.template`, `.env.*.example`), or when the
target is not a tracked source file (`node_modules/`, `.git/`, `dist/`, `build/`,
`target/`, `venv/`, `.venv/`, `__pycache__/`, a lockfile, or an image/archive/font
extension that cannot hold a secret). On a block it names the class that matched and
the file, tells the agent to use an environment variable or a secret manager, and tells
it to rotate the value if it was ever committed. It never prints the value.

## Enable

With the pack installer (POSIX):

```sh
./install.sh --gates          # install the skills and register the gates
./uninstall.sh --gates        # remove the gate entries again
```

The installer merges `gates/claude-hooks.json` into the settings file it already
targets for Claude Code, backing up the original first. It substitutes the
`{{GATES_DIR}}` token with the absolute path of this `gates/` directory, and it
recognises its own entries on re-install and on uninstall.

By hand, merge the contents of `claude-hooks.json` into `~/.claude/settings.json`
(or `.claude/settings.json` in a project), replacing `{{GATES_DIR}}` with the
absolute path of this directory:

```json
{
  "hooks": {
    "Stop": [
      {
        "matcher": "",
        "hooks": [
          { "type": "command", "command": "bash \"/abs/path/to/gates/stop-gate.sh\"" }
        ]
      }
    ],
    "PreToolUse": [
      {
        "matcher": "Write|Edit|MultiEdit",
        "hooks": [
          { "type": "command", "command": "bash \"/abs/path/to/gates/secret-gate.sh\"" }
        ]
      }
    ]
  }
}
```

On Windows, use the PowerShell twins instead of the shell scripts — they need no
other dependency:

```json
{ "type": "command", "command": "powershell -NoProfile -ExecutionPolicy Bypass -File \"C:/path/to/gates/stop-gate.ps1\"" }
{ "type": "command", "command": "powershell -NoProfile -ExecutionPolicy Bypass -File \"C:/path/to/gates/secret-gate.ps1\"" }
```

## Disable

Remove the two entries from the settings file, or run `./uninstall.sh --gates`. The
gates do nothing else: they are not referenced by the skills, they hold no state
outside their own counter file, and deleting the scripts disables them.

## Escape valve

A blocking `Stop` hook can otherwise loop forever, so the stop-gate counts its
blocks per session in a counter file under the system temp directory:

```text
${TMPDIR:-/tmp}/agent-security-pack-stopgate-<session_id>.count
```

At most **two consecutive blocks** happen. The third attempt is allowed and the
counter file is deleted. Any allowed stop — a check was run, nothing was changed, or
the agent stated that no check exists — also clears the counter, so the budget is
per burst of blocks, not per session. To reset it manually, delete the file. The
counter is the only file either gate writes; the secret-gate writes nothing at all.

The stop-gate's block message is prefixed with `AGENT-SECURITY-PACK-STOP-GATE:`. The
prefix is how the gate tells an agent's own statement ("no test command exists in
this repo") apart from the agent quoting the gate's message back at it — a quoted
copy is not treated as a statement.

## Failure policy: the gates fail OPEN

If a gate cannot do its job — unreadable payload, missing transcript, malformed
JSON, a missing interpreter, an internal error — it exits 0 and the session
continues. This is deliberate. A gate that blocks a session because the gate broke
is worse than no gate, so every error path is an allow. The consequence is equally
deliberate: **a broken gate is silent**. The POSIX scripts print one line to stderr
when no Python 3 interpreter is found; nothing else reports itself. If a gate seems
inactive, run it by hand with a payload on stdin and check the exit code.

## Privacy

The stop-gate **reads the session transcript** to find out whether a check ran. It
reads it locally, it does not send it anywhere, and it makes no network connection.
The transcript path and session id are used to build the counter file name and
nothing else. If you do not want the transcript read, do not enable the stop-gate.
The secret-gate does not read the transcript: it sees only the text about to be
written and the target path.

## Dependencies

- `stop-gate.sh`, `secret-gate.sh` need Python 3 (`python3`, `python` or `py -3`).
  Without it the gate is inactive and says so on stderr.
- `stop-gate.ps1`, `secret-gate.ps1` need Windows PowerShell 5.1 or later and nothing
  else.

## Limitations

- The stop-gate recognises common test and lint command patterns, and this pack's own
  `verify.sh` / `verify.ps1`. A project with an unusual check command needs its pattern
  added to the `SPEC` list in the embedded Python core of `stop-gate.sh` **and** to
  `$SpecPatterns` in `stop-gate.ps1`; the two must stay in sync or the platforms behave
  differently.
- The stop-gate sees mutations made through the file tools. A file changed by a shell
  command (`sed -i`, a redirect) is not counted as a mutation, so a session that
  edits that way is not gated.
- The stop-gate's "no check exists" escape is asserted by the agent. The gate cannot
  verify that claim; it only checks that the agent said it.
- The secret-gate is a high-confidence detector, not a complete scanner. It gates
  `Write`, `Edit` and `MultiEdit` only: a credential written through a shell
  heredoc, a redirect or a form field is not gated. It will not catch a credential
  split across lines, one stored under a name it does not recognise, or one in a
  format it does not model. Its generic rule can also misfire on a legitimate
  long random-looking string; use a placeholder when the value is an example.

## Files

| File | Purpose |
|---|---|
| `claude-hooks.json` | the hook definitions, merged into the settings file |
| `stop-gate.sh` | stop-gate, POSIX (Python 3 core) |
| `stop-gate.ps1` | stop-gate, Windows PowerShell |
| `secret-gate.sh` | secret-gate, POSIX (Python 3 core) |
| `secret-gate.ps1` | secret-gate, Windows PowerShell |
| `README.md` | this file |

The `.sh` and `.ps1` files are behavioural twins: same decisions, same exit codes,
same messages.
