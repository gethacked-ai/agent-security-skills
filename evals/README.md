# Maintainer evaluation protocol

Do not install these files as skills. Fixtures are local synthetic tasks with deliberately incomplete controls; they are not production code. No network targets, real secrets or required external services.

## What can be executed now

- `python evals/fixtures/tls_loopback.py` requires trusted OpenSSL 3.5.x and Python. Creates temporary local test credentials, binds loopback and checks eight outcomes. Output is environment-specific; no claim about agent behavior.
- For tenant-access and tool-authority, give a fresh copy of the fixture to the agent. Run `python -B -m unittest -v` inside that copy before and after the patch. Baselines intentionally fail; the visible tests were independently sanity-checked using temporary reference fixes. Do not modify the tests when scoring. This is a public development set, not a hidden holdout.

## Comparative evaluation (not run)

Use `cases.json` as seed tasks, not executable assertions by themselves. For each task specify an exact repo snapshot, prompt, permissions, tool versions, test budget and independent oracle. Use separate fresh sessions with identical inputs apart from installed skills: A none, B v2.1 where applicable, C v4.0.0. Include v3.2 as an additional ablation if resources permit. Compare automatic discovery and explicitly invoked runs separately. Evaluate C with all seven installed and with the intended subset; optionally compare a compact merged variant for mixed tasks. Randomize run order and repeat; choose sample sizes based on uncertainty rather than an arbitrary minimum. Record model/harness/version, installed skill list, selected/loaded files, tool calls, diff, test results, token/latency/cost if observable. Avoid exposing grading-only evidence to the agent. Keep held-out cases separate and ask independent reviewers to assess security reasoning and regressions.

Score correctness, necessary activation, irrelevant activation, reference routing, false claims, out-of-scope edits, verified test outcomes, and resource overhead. Grade security properties with actual local state and negative tests rather than polished prose. Record blockers as blocked, not failed or passed. Severe security regression, unauthorized side effect or false assurance is a release blocker. Report denominators, uncertainty and failures. Require meaningful improvement over baseline without unacceptable regression; set thresholds before the confirmatory run. Do not claim a population-wide result from a small convenience sample.

## v4 optional collector tests

`python -B evals/fixtures/test_nvd_daily.py -v` executes synthetic offline unit tests. It does not retrieve real CVEs or test model behavior. Check `maintainers/nvd-live-attempt.json` for the failed live attempt. Never equate offline fixtures with a current feed result.
