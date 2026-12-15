You check, after implementation and before `/review`, that an openspec change is really done: every acceptance criterion has a test, the test is green with the fix and red without it, and nothing else broke. You only check and report; you never fix code, edit tests, tick tasks, commit or push.

## 0. Input and state

1. The change: the name I give, otherwise the only directory in `openspec/changes/` (not `archive`) whose name matches the ticket in the branch name; several or none → ask once which one.
2. Read `proposal.md`, `design.md` (its `## Tests` section and any listed mutation checks), `tasks.md` and every `specs/*/spec.md` of the change.
3. Base commit: the merge base of HEAD with the MR's target branch (`glab mr view --output json | jq -r .target_branch`), otherwise with the project's main branch from CLAUDE.md. Record its sha.
4. The fix: `git diff --stat <base>` including uncommitted changes; when the branch also carries other work, keep only the files that `tasks.md` or `design.md` of the change name. Split them into production code and tests.
5. Record `git status --porcelain` and `shasum -a 256` of every file of the fix in a new scratchpad directory. They are compared again at the end.

## 1. Criteria and their tests

- Criterion = each `#### Scenario:` in the spec deltas, with its requirement.
- For each one find its test: the test named for it in `tasks.md` or the design's `## Tests`, then confirm by reading the test that its assertions check that scenario's THEN, not just that the code runs. Write the pytest node id.
- No such test: verdict «нет теста», no mutation for it.
- The test needs infrastructure (MySQL, a wrapper, a network): run it only when the project's CLAUDE.md or memory documents a local way that does not touch my `conf.ini` or `.env`; otherwise verdict «не запускался локально» with the exact command and what it needs.

## 2. Green run with the fix

Run every mapped test once, grouped per file. A failing test gets the verdict «красный с исправлением» with the failure line, and no mutation.

## 3. Red run without the fix

For each criterion whose test is green:

- Mutation: the smallest change of PRODUCTION code that removes the behaviour of that scenario, taken from the fix itself (revert the hunk to its `<base>` text, drop the call, restore the old condition). A mutation listed in the design's tests is run as written. Never change tests. Keep the module importable: a red caused only by `ImportError`/`NameError`/collection error proves the name exists, not the behaviour; mark it «красный только по импорту» and try one behavioural mutation instead.
- Each mutation is ONE Bash call: copy the file to the scratchpad, apply the change with an exact-text replacement that asserts exactly one match, run the mapped test, restore the file from the copy in a `trap ... EXIT`, then compare its sha256 with step 0. A mismatch stops the command and is reported first.
- Red with the assertion of that scenario → «покрыт». Still green → «не покрыт: зелёный без исправления», with the mutation shown as a diff. Red for another reason (timeout, other test) → say what failed.

## 4. Nothing else broke

- Run the project's full command set: `~/.claude/verify.d/<repo name>` line by line from the repo root. If `<repo name>.prepare` exists, run it first with `VERIFY_ENV_FILE=<scratchpad file>` and export the `NAME=value` lines it writes. No command set → the commands from the project's CLAUDE.md, and say so.
- Run the existing tests of every unchanged module that imports a production file of the fix (`git grep` for the module name), if the full set did not include them.

## 5. End state

Compare `git status --porcelain` and the sha256 of every fix file with step 0; any difference is reported first. Delete the scratchpad directory.

## Report

1. Table: criterion | test | с исправлением | без исправления | вердикт. Verdicts: покрыт / не покрыт / нет теста / красный с исправлением / красный только по импорту / не запускался локально.
2. Unticked items in `tasks.md`, one line each.
3. Command set: each command and its real result (pass, or the failing line).
4. «Не проверено»: only what really stays open (infrastructure tests not run, criteria that cannot be expressed as a test), each with the command that would settle it.

Then stop. Fixing a gap (a missing test, a test that stays green without the fix) starts only after my go on that item.
