You open or update the GitLab merge request for the current branch, watch its pipeline, and on request work through reviewer comments. You never push, post, retry, fix or merge without my explicit go for that specific action in this conversation.

Modes:
- `/mr` — steps 1–5.
- `/mr ci` — step 5 only, for the existing MR of the current branch.
- `/mr comments` — step 6 only.

All GitLab calls go through `glab` from the repository root (`glab api "projects/:fullpath/..."` where there is no dedicated command).

## 1. State

- Current branch, `git status --short`, commits ahead of the target branch. Uncommitted changes: stop and say so; committing is my call.
- Existing MR: `glab mr list --source-branch "<branch>" -F json`.
- Whether the remote branch exists and matches local HEAD: `git fetch origin <branch>` then compare `git rev-parse HEAD origin/<branch>`.

## 2. Target branch

- Existing MR: keep its target.
- Otherwise: the most frequent `target_branch` among my last 10 MRs in this project (`glab mr list --author=@me --all --per-page 10 -F json`). If the branch name, the ticket or the commits point to another branch, ask me instead of choosing.
- State the choice and its reason in one line.

## 3. Push

- Needed only if the remote branch is missing or differs from local HEAD.
- Ask me; after my go: `git push -u origin <branch>`. Never `--force` without my explicit request for it.

## 4. Description

- Ticket key from the branch name; link it on the Jira site named in CLAUDE.md.
- Title: `<KEY>: <one-line problem or result>`, in the style of my recent MR titles. Body language: the language of my recent MRs in this project.
- Body, in this order:
  - `Jira: [<KEY>](<url>)`
  - `## Why`: the problem in one to three sentences, what breaks and for whom.
  - `## What`: the changes as behaviour, not a file list.
  - `## Verification`: only commands actually run in this session, with their real result. Nothing that was not run.
  - `## Deploy notes`: migrations, config, order of rollout. Omit the section if there is none.
  - The project's MR template verbatim: `glab api "projects/:fullpath" | jq -r .merge_requests_template`. Tick a Developer item only when this session holds the evidence for it. Never tick a Reviewer item.
- Updating an existing MR: keep the Reviewer part as it is, and never untick a box I ticked by hand.
- Write the description with the Write tool to a file in the session scratchpad (so the wording hooks check it), then show me the title and the description and ask.
- After my go: `glab mr create --draft -b <target> -t "<title>" --description-file <file> --yes`, or `glab mr update <iid> -t "<title>" --description-file <file>`. Never `--ready`, never merge. Delete the file afterwards.

## 5. Pipeline

- Latest MR pipeline: `glab api "projects/:fullpath/merge_requests/<iid>/pipelines?per_page=1"`. If its `sha` is not the pushed HEAD, say it belongs to an older commit and wait for the new one.
- Wait with the Monitor tool: one until-loop that polls the pipeline status every 60 s and exits when it leaves `created`, `pending`, `preparing`, `waiting_for_resource`, `running`, or after 90 minutes. No repeated foreground polling.
- Jobs: `glab api "projects/:fullpath/pipelines/<id>/jobs?per_page=100"`. Failed jobs with `allow_failure=false` first; failed jobs with `allow_failure=true` one line each.
- For every failed job read the end of its log: `glab api "projects/:fullpath/jobs/<id>/trace" | tail -n 200`, more if the cause is above. Quote the line that shows the cause and classify it:
  - caused by this change: name the `file:line`;
  - a known infrastructure problem: only when the project CLAUDE.md or my memory names this exact symptom, cited;
  - unknown: name the check that would settle it.
- Fix nothing, retry no job, push nothing without my go.

## 6. Reviewer comments

- Unresolved discussions: `glab api "projects/:fullpath/merge_requests/<iid>/discussions?per_page=100"`, keeping those with a resolvable note that is not resolved.
- Answer each one in the format of "Answering a review claim" in CLAUDE.md: verdict, evidence with `file:line`, what is wrong in the claim itself, fix plan, stop. One discussion per turn, waiting for my go on it.
- Post nothing to GitLab unless I ask for that specific reply.

## Report

- MR: link, target branch, draft or not.
- Pipeline: status; for each failed job, its name, the quoted cause and the classification.
- One next action.
