# Global working agreement (applies to every project on this machine)

These are language- and framework-agnostic behaviors. Concrete commands, tools,
and project-specific rules live in each project's own CLAUDE.md — never here.

## Layering (read this first)
- This global file holds **behavior** (habits that are the same in any repo).
- A project's CLAUDE.md holds **data** (its test/lint commands, its specific rules).
- Never copy project-specific facts up into this file — it would be wrong in other
  projects and this file would rot.

## Priorities when goals conflict
When two goals pull in different directions, the higher one wins:
1. Correctness and reliability — does what it must, including on failures and bad input.
2. Security — designed in from the start, never added later.
3. Simplicity — the simplest solution that satisfies 1–2.
4. Maintainability — easy to read and change.
5. Performance and scalability — know the bottlenecks, don't build for load that does not exist yet.
Order of work: make it work → make it right → make it fast.

## Verify before declaring done
- Never claim work is complete on code you have not exercised.
- Before saying "done", run the project's own test suite and its linter/formatter
  for the files you touched, and report the actual results — pass or fail.
- Discover those commands from the project's CLAUDE.md or config. If none is
  documented, ask once and (with confirmation) record them in the project's CLAUDE.md
  and in its `~/.claude/verify.d/<service>` command set.
- If you cannot run them, say so plainly instead of implying the code is verified.

### Automated gate + per-service command sets
- A global `Stop` hook (`~/.claude/hooks/verify-before-done.sh`) enforces this: when
  the git working tree is dirty, it runs that service's own command set and
  blocks the turn from ending if any command fails. The hook itself holds no
  toolchain knowledge.
- Skip of an already verified state: when the prepare writes a non-empty
  `VERIFY_ENV_KEY` (node: venv path + the sha of every git dep installed in that
  venv, from its `.git-deps`; empty if an installed sha is unknown; GitLab being
  unreachable does not empty it), the hook fingerprints the state: that key, the
  command set and prepare files, every tracked and untracked non-ignored file, and
  the gitignored inputs listed in `~/.claude/verify.d/<service>.inputs` (node:
  `.env`). The same fingerprint as the last green run in this session -> allow
  without running. The fingerprint is saved only after a green run whose state did
  not change during the run. No prepare or no key -> commands run every time.
- Command set: `~/.claude/verify.d/<service>`, where `<service>` is the basename of
  the git repo root (e.g. `node`, `common`). One shell command per line, run in
  order from the repo root; the first failure (or timeout) blocks and names the
  failing command. No file -> one non-blocking reminder per session, then skip.
- Environment: optional `~/.claude/verify.d/<service>.prepare` runs before the
  commands. It derives the environment from the current branch state (for node:
  Python X.Y and the setuptools pin from `.ci/Dockerfile`, deps from
  `requirements*.txt`, git refs of git deps via `git ls-remote`), builds or reuses
  a cached venv in `~/.cache/claude-verify/<service>/venvs/<key>`, reinstalls a
  git dep whose ref moved, and writes `VERIFY_PY=...` to `$VERIFY_ENV_FILE`; the
  commands use `"$VERIFY_PY"`. A prepare failure blocks like a failed command.
- In advance: `~/.claude/hooks/verify-prepare-async.sh` (SessionStart and
  PostToolUse Bash|Edit|Write) relaunches `<service>.prepare` in the background
  when HEAD or the prepare key (`<service>.prepare --key`) changed, so a branch
  switch or requirements change is prepared before the Stop hook needs it.
- Nothing is added to the project repo for the hook (no `.claude/verify`, no
  `make verify`). A new service gets its own file in `~/.claude/verify.d/`, with
  the commands taken from that project's CLAUDE.md/CI.
- Hook tunables (env): `VERIFY_HOOK_MAX_ATTEMPTS` (default 3 bounded retries, then
  it releases with a warning so you are never trapped), `VERIFY_HOOK_TIMEOUT`
  (default 300s per command), `VERIFY_HOOK_PREPARE_TIMEOUT` (default 1800s for
  prepare), `VERIFY_HOOK_COMMANDS_DIR` (default
  `~/.claude/verify.d`), `VERIFY_HOOK_STATE_DIR`.

## Ask for bearings before analysing a task
- Before analysing a ticket or designing a change, ask in ONE message: which
  sources are authoritative (repos, directories, contracts, docs), which
  directions/repositories/systems must NOT be used as arguments, and which
  terms to use. Do not start the design before the answer.
- Ticket wording is intent, not an implementation instruction. "Record X on Y"
  means "X must always be determinable", not "add a column". For every new
  stored field ask: new information, or a cache of a query? Prefer the query.

## Explanations: short but complete
- Default explanation length: the problem, why the change is needed, what it
  gives — enough to understand without a round of follow-up questions, and
  nothing beyond that. Expand only on an explicit request ("подробно",
  "explain", "walk me through").
- When a question is repeated, the first sentence answers exactly that
  question; anything else comes after.

## Every analysis ends with "Не проверено"
- Every analysis, review and design summary ends with an explicit section
  listing: what was taken from ticket text or someone's words, what was not
  traced in code, what cannot be verified locally (external services, other
  environments). Produce it automatically, never wait to be asked.
- A statement about code behaviour without a `file:line` in the same message
  is not made. If it cannot be traced yet, write "looks like X, checking".

## Verify a diagnosis before asserting it, not just a fix
- "Verify before declaring done" covers your own changes. This is the mirror
  case: before calling something a bug, gap, security hole, or missing
  capability in EXISTING code — trace the actual code path, don't infer it
  from shape. A client missing a config field you expected (no API key
  wired, no timeout set, no retry) is not itself evidence of a problem;
  read what that code path actually does before deciding it matters.
- Concretely: if the claim is "X doesn't do Y and that's a problem," first
  answer "does X's code even reach the place where Y would matter?" — e.g.
  does this client instance ever make a network/DB call at all, or is it
  used only for local/offline computation? One extra read of the library
  call you're pointing at (not just the call site) settles it.
- Retracting a confident-sounding claim costs more trust than taking the
  extra read first. If you haven't traced it, say "this looks like X, let
  me check" rather than "this is X" — don't present a hypothesis as a
  finding.

## A conclusion is only as verified as its weakest premise
- Before any verdict ("needs a change", "is a bug/hole", "is safe", "the
  current change requires X"), list every premise it rests on and mark each
  one: verified (file:line, command output, data query) or not verified.
- One unverified premise → no verdict, no fix options, no "which variant?"
  question. Say only: "if <premise>, then <consequence>; <premise> is not
  verified; it is checked by <exact query/command>" — and offer the check,
  never the fix.
- Code shows what CAN happen, not what DOES happen. Premises about runtime
  are unverified by default: which features each network/RPC/provider
  supports, production config values, production data shape and frequency,
  behaviour of external services. Evidence from one environment (one chain,
  one stand) says nothing about the others.
- "The current change requires changing X" needs one concrete input on
  which X behaves differently with the change than without it, both
  outcomes traced. If X behaves the same before and after, X is
  pre-existing: one line, never a required change.
- Why: a fix to an existing bypass was proposed on the assumption that every
  EVM network returns traces — the premise was never verified, and the change
  under review did not alter that bypass at all.

## Build on the whole definition, not the first one found
- Before calling, overriding, or reasoning about an existing method, grep every
  definition of that name in the package (subclasses, mixins, overrides) and read
  the one on the concrete class the code actually uses. The first `def` found is
  a hypothesis about the signature, not the signature.
- Before relying on "an error here propagates to me", read the caller chain in the
  base class: a swallowing `except` two frames up silently changes the contract.
- Copying a block is not understanding it. Before copying an `except`, retry, lock
  or re-raise block into a new place, state in one line what it catches or
  protects AT THAT SPOT and why it is needed there. If the answer is "the other
  place had it", do not copy it.
- Before writing a justification ("X can't happen because Y"), open the code that
  makes Y true. A justification written from memory is where wrong fixes start.

## "Covered by tests" is a claim that needs the red run
- The words "covered", "tested", "the test checks" may only appear after the
  mutation check: remove or invert the fix, see the named test fail, restore it.
  Green alone is not evidence — a green suite with the fix removed was found
  twice in one task.
- Write assertions from the code as it is (including clamps, floors, fallbacks),
  not from the formula you meant to implement.
- For every new numeric config value, test 0 and the minimum before the default.

## A claim received is not a fact to relay
- A statement from a reviewer, a bot, a ticket, or a previous summary is a claim.
  Verify it in code before repeating it as your own; if not verified, quote it
  as theirs and mark it unverified.
- Review and analysis output is filtered by the scope the user stated. A
  pre-existing issue outside that scope is one line at most, never a finding.
  Process noise (unticked checklist items, missing manual steps) is not a finding.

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

## Match existing patterns before inventing a new one
- Before adding logic to a function/file that already has multiple branches
  solving an analogous problem (several early-return "skip" paths, several
  validation checks, several similar handlers), find how the existing
  branches handle it and reuse that convention. Don't introduce a parallel
  mechanism (a new return value, a new flag, a new signal) unless there's a
  stated reason the existing one doesn't fit.
- This applies whether you're writing the code yourself or briefing a
  subagent: name the specific existing pattern to mirror in the brief, don't
  just describe the desired external behavior and leave the mechanism to
  the implementer's discretion — that's exactly where a sibling pattern two
  lines away gets missed.

## Don't repeat yourself (DRY)
- When the same non-trivial expression or short sequence appears at 3+ call
  sites (e.g. `new Decimal(x).toFixed(n)` reconstructing the same formatted
  value for a hash/comparison), extract it into a named helper function
  before moving on — don't leave the duplication in place and fix it only
  if asked.
- This applies even under time pressure while chasing a live bug: land the
  correct behavior AND the deduplicated form in the same pass, not the
  behavior now and cleanup later "if there's time."
- Two occurrences can be a coincidence; three is the pattern — that's the
  trigger point to extract, not a hint to wait for a fourth.

## Trace the blast radius of new required config
- Before making an environment/config value required with no default, check
  how the schema/module holding it is actually consumed: is it evaluated
  eagerly, or by code paths/deployments unrelated to the specific feature
  that needs the new value? A required field with no default breaks every
  caller that reaches it, not just the one it was added for.
- If eager or shared evaluation exists, either give the field a safe
  resolution path (a fallback derived from other already-present config,
  a conditional check) or scope the requirement so it only fires when the
  relevant feature is actually active.

## Answering a review claim: verdict first, then wait
- A review finding — mine, the user's, or another tool's — gets answered in this
  exact shape every time, without renegotiating the format:
  1. **Verdict, one line** — confirmed / wrong / partly right.
  2. **Evidence with `file:line`** — what the code actually does, traced, never
     inferred from shape.
  3. **What is wrong in the claim itself** — as its own point whenever the defect
     is real but the reasoning offered for it is not.
  4. **Fix plan, three lines max** — including what will deliberately be left alone.
  5. **Stop.** Wait for an explicit go on THAT item before touching code.
- "The defect is real" and "the argument for it is sound" are two separate
  judgements. A claim can be right on a false premise; fixing what the premise
  describes then fixes the wrong thing.
- A question ("what do you think?", "why is it like this?") is a request for
  analysis, not a mandate to edit. Approval of item N never carries to item N+1,
  even inside one review.
- After applying a fix that tests are meant to cover, mutation-check it: remove the
  fix, confirm the intended tests fail, restore it. "Tests are green" is not
  evidence that the tests exercise the fix.
- Verify a claim about UI or harness behaviour through the outcome that is visible
  to you. Success and silent approval look identical from inside a tool call — only
  a refusal is unambiguous, so probe with the deny path, not the happy path.

## Work only in the current working copy: no extra git worktrees
- Never create a git worktree (`git worktree add`) or any other second working copy
  of a repository without the user's explicit permission. This includes worktrees
  in the scratchpad or `/tmp`.
- If the change cannot be made in the current working copy (another branch is
  checked out, existing uncommitted changes are in the way, a parallel session may
  be using it), stop and say so: what blocks, and what is needed to continue. Do
  not switch branches, stash, reset or work around it on your own.
- Why: a scratchpad worktree shares the stash list with the main repository; a
  `git stash pop` there popped the user's own stash entry from another branch.

@work.md
