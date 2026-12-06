---
name: tdd
description: >-
  Use when adding a feature, fixing a bug, or changing existing behaviour. Defines acceptance criteria and a user-visible receipt, forces a failing test before any implementation, writes the minimum code to pass, verifies by risk and reports coverage, then refactors only while green. Includes the bug-fix variant, per-language test naming conventions and the local-commit rule.
metadata:
  version: "1.0"
---

# Test-Driven Development

The order is fixed: red test first, then the minimum implementation, then refactor. A test that has never failed has never been tested.

## When to Use

New features, bug fixes, behaviour changes, and any change to a contract that a caller depends on.

## Workflow

### 1. Understand the requirement

- Write the expected behaviour as acceptance criteria in plain sentences before touching code.
- List the edge cases explicitly: empty, boundary values, wrong type, unauthorized, concurrent access, and the failure path.
- Decide the **receipt**: the command the operator runs and what they will see when it works. That command is the acceptance test, and it is what proves the feature exists for a person.
- Resolve ordinary ambiguity by choosing the reading that serves the stated intent, **record the assumption** where the work is tracked, and name the rejected alternative. Do not stop to ask.
- **Do not decide security semantics alone.** When the ambiguity changes a security property, an authorisation decision, a data-access boundary or a monetary outcome — whether administrators can read customer data, whether a token stays valid after logout, whether a failed payment can still create an order — state the options and the recommendation, and get a decision before implementing. Deciding is for trade-offs the request leaves open; it is not for semantics the request never specified (OWASP LLM06:2025 Excessive Agency: "Utilise human-in-the-loop control to require a human to approve high-impact actions before they are taken").

### 2. Write the failing test first

1. Create the test file if needed, in the layout the project already uses.
2. Write one test per acceptance criterion, naming the behaviour rather than the implementation.
3. Run the test — it **must fail**, and it must fail for the right reason (an assertion failure, not an import, syntax or fixture error).
4. If it passes on the first run, **establish why before writing implementation**: the behaviour may already exist, the test may assert the wrong thing, or an existing test may have encoded an assumption the requirement never stated.
   - **An existing test is not automatically authoritative.** A changed expectation is legitimate when the requirement it encoded was wrong — justify it in the commit message and have it reviewed. Never edit it silently.
   - A test that asserts an **insecure behaviour** — a token that survives logout, a failed payment that still creates an order — is a **finding**, not an obstacle to edit around. Report it.
   - If the requirement is genuinely ambiguous and the existing test is the only specification, treat the change as a requirement decision and get it confirmed before editing the test.
5. Run the test at the narrowest scope that exercises it (single file, single test id) before widening.

### 3. Implement the minimum

- Write the smallest amount of code that turns the test green.
- Follow an existing working pattern in the codebase — copy a real example rather than invent one.
- Run an impact check before modifying existing code: the change must not break current callers.
- Do not add behaviour that no test requires.

### 4. Verify

- The new test passes.
- Run the project's **approved checks that cover the affected behaviour**, at the scope the change touches. Verification is risk-based:

| Change | Appropriate verification |
|---|---|
| Ordinary feature | acceptance tests and focused regression tests |
| Security fix | negative and positive security tests |
| Pure refactor | existing behaviour and characterisation tests |
| Infrastructure change | configuration validation and isolated integration checks |
| Cryptographic change | conformance, interoperability and negative tests |
| Production migration | rehearsal, rollback and data-integrity verification |
| Documentation | link, example and factual validation |

- Test-first is the default "where practical". When the behaviour cannot be pinned by a failing test before the change — a migration rehearsal, a configuration validation — use the documented alternative from the table, and name it and its coverage in the report.
- Report which checks ran, what they covered, and what was not run. A check that did not run is listed under `not verified`, never omitted.
- Commit immediately: one fix, one commit, specific files staged (never `git add -A`).
- **A commit is local**: it creates an object in this repository and nothing leaves the machine. **Push, pull request, merge, release and deploy are publication**, and each needs explicit authorisation before it happens. Grant the narrowest capability that still completes the task (OWASP LLM06:2025 Excessive Agency: "Utilise human-in-the-loop control to require a human to approve high-impact actions before they are taken").

### 5. Refactor (optional, only while green)

- Refactor only if the code is unclear, duplicated, or the file exceeds the project's size limit.
- Re-run the checks that cover the affected behaviour after every refactor step. A refactor that breaks a test is a bug, not a style note.

## Bug-fix variant

1. Write a test that reproduces the bug. It must fail on the current code — if it passes, the reported bug is not the bug that was reported.
2. Run the impact check on the fix location.
3. Make the minimal fix.
4. The reproducing test passes. A passing suite establishes that **the executed tests passed**; it does not establish that there are no regressions — untested behaviour, and behaviour the suite never covered, are outside it. Say what the evidence is and what it is not.
5. Commit the test and the fix together, in one local commit (§4).

## Report

Report the receipt and the coverage in the pack's format:

```
verified: <command> -> <exit status and relevant output>
not verified: <check> -> <why>
changes: <file:lines> <one-line change>
```

Quote the relevant output, not the whole log, and never paste output that may carry credentials, tokens or personal data.

## Test naming

```python
# Python: test_<behavior>_<scenario>_<expected>
def test_checkout_empty_cart_returns_error():

# JS/TS: '<behavior> should <outcome> when <scenario>'
test('checkout should return error when cart is empty', () => {

# Go: Test<Behavior>_<Scenario>
func TestCheckout_EmptyCart(t *testing.T) {
```
