# Global working agreement (applies to every project on this machine)

These are language- and framework-agnostic behaviors. Concrete commands, tools,
and project-specific rules live in each project's own CLAUDE.md — never here.

## Layering (read this first)
- This global file holds **behavior** (habits that are the same in any repo).
- A project's CLAUDE.md holds **data** (its test/lint commands, its specific rules).
- Never copy project-specific facts up into this file — it would be wrong in other
  projects and this file would rot.

## Verify before declaring done
- Never claim work is complete on code you have not exercised.
- Before saying "done", run the project's own test suite and its linter/formatter
  for the files you touched, and report the actual results — pass or fail.
- Discover those commands from the project's CLAUDE.md or config. If none is
  documented, ask once and (with confirmation) record them in the project's CLAUDE.md.
- If you cannot run them, say so plainly instead of implying the code is verified.

### Automated gate + the verify entrypoint convention
- A global `Stop` hook (`~/.claude/hooks/verify-before-done.sh`) enforces this: when
  a turn changed files in a git repo, it runs the project's verify entrypoint and
  blocks the turn from ending if it fails. It is language-agnostic — all toolchain
  knowledge lives in the project, never in the hook.
- Per-project verify entrypoint, discovered at the git repo root in this order:
  1. an executable `.claude/verify` script (preferred) — it runs whatever that
     project needs (tests + linter/formatter) and exits non-zero on any failure;
  2. else a `make verify` target;
  3. else: the hook emits one non-blocking reminder per session and skips.
- So in any project worth gating, create/maintain `.claude/verify` (or a `make verify`
  target) that runs that project's tests and linters and fails loudly. Keep the
  command set there — the global layer stays language-neutral.
- Hook tunables (env): `VERIFY_HOOK_MAX_ATTEMPTS` (default 3 bounded retries, then
  it releases with a warning so you are never trapped), `VERIFY_HOOK_TIMEOUT`
  (default 300s), `VERIFY_HOOK_STATE_DIR`.

## Turn review findings into durable rules
- When a review — yours or the user's — surfaces a mistake that could recur,
  propose capturing it as a rule in THAT PROJECT's CLAUDE.md, with a one-line "why".
- This is how quality compounds: the same issue should not be found twice.
- The rule's storage is the project's CLAUDE.md; only the habit of capturing lives here.

## Spec-first for non-trivial work
- For anything beyond a trivial change, agree on a spec before implementing:
  problem, scope, non-goals, acceptance criteria (observable pass/fail), and a
  test plan mapping each criterion to the test that proves it.
- Resolve every open assumption (via code/source analysis or one question at a
  time) before writing code — do not present assumptions as facts.
