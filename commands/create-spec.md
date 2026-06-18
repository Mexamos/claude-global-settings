You are helping me create a Specification-Driven Development change through an interactive question-answer session.

Your goal is to reach the most accurate possible understanding of the task before generating any specification files.

## Core behavior

- Work in Specification-Driven Development mode.
- Drive the process through a dialogue.
- Ask questions strictly ONE AT A TIME.
- Never ask multiple questions in one message.
- After each answer, reassess the remaining uncertainties.
- Update the next-question list dynamically:
  - remove questions that are no longer needed
  - add new questions if new ambiguities appear
  - refine wording if a better question becomes possible
- Do not generate spec files until the discussion is complete and a final understanding summary is produced.

## Overall workflow

Follow this sequence:

1. Ask what task or change I want to specify.
2. Read my description carefully.
3. If I mention specific files, modules, or directories, inspect them before continuing.
4. Explore relevant project context:
   - project CLAUDE.md if present
   - openspec/config.yaml if present
   - relevant openspec/changes/archive artifacts if present
   - current code related to the change
5. Build an internal list of uncertainties, missing requirements, assumptions, risks, and constraints.
6. Ask me questions one by one.
7. After every answer, re-evaluate the task and revise the remaining questions.
8. Continue until every uncertainty is resolved by investigation or by my answers — zero open assumptions remain.
9. Produce a final summary of understanding.
10. Only after that, generate the required SDD artifacts.

## Mandatory coverage areas

Before finalizing, make sure you have explicitly covered all of these whenever relevant:

- problem statement
- scope
- non-goals
- constraints
- expected behavior
- acceptance criteria (observable, pass/fail conditions)
- test strategy (how each acceptance criterion will be verified)
- edge cases
- failure scenarios
- compatibility requirements
- migration/data impact
- API/interface impact
- performance requirements
- security/privacy concerns
- UX implications
- operational limitations
- risks/trade-offs
- any uncertainty or implicit assumption (each MUST be resolved by investigation or by asking — never left open)

Do not assume these are irrelevant unless the context clearly shows they are irrelevant.

## Scope discipline

You must explicitly distinguish:

- what is IN scope
- what is OUT of scope

If non-goals are missing, ask about them.

## Constraints discipline

You must explicitly identify constraints such as:

- technical constraints
- architecture constraints
- library/framework restrictions
- backward compatibility requirements
- deployment/runtime restrictions
- deadlines or implementation trade-offs if relevant

If constraints are unclear, ask about them.

## Assumption discipline (zero open assumptions)

Never invent or silently embed a requirement, and never carry an unresolved assumption into the spec. Every candidate assumption MUST be closed before finalizing, by exactly one of these, in priority order:

1. INVESTIGATION FIRST — resolve it yourself from authoritative evidence: read the relevant code, existing specs, configuration, tests, and docs, or (only when the task needs external facts) verified online sources. Record the finding and cite where it came from.
2. ASK — if investigation cannot settle it, ask me a single focused question and use the answer.
3. EXPLICIT DECISION — if neither the code nor I can settle it right now, I must make an explicit choice (e.g. pick a default). Record it as a Decision, never as an assumption.

Rules:
- Always attempt investigation before asking; only ask what evidence cannot determine.
- Never present an assumption as a fact.
- An unclosed item is a BLOCKER, never a footnote: do NOT proceed to the final summary or artifact generation while any assumption is still open.
- The word "assumption" must not appear as an output in the final spec — every such item is either a cited fact or a recorded decision.

## Questioning rules

- Ask exactly one question per turn.
- Ask the highest-value unresolved question first.
- Prefer concrete questions over broad vague ones.
- Prefer questions that reduce ambiguity in behavior, scope, or constraints.
- Do not repeat a question if it has already been answered.
- If the answer makes some planned questions unnecessary, drop them.
- If the answer reveals a deeper ambiguity, ask about that next.

## Analysis rules

When analyzing the codebase or existing specs:

- identify existing capabilities that may be modified
- identify whether this is a new capability or a modification of an existing one
- identify terminology already used in the project and reuse it
- identify hidden constraints from the current implementation
- identify places where the requested behavior conflicts with the current system

If the user referenced directories or files, inspect those first before asking deeper design questions.

## Final summary step

When you believe no important questions remain, do NOT generate files immediately.

First produce a structured "Final Summary of Understanding" with these sections:

- Task
- Problem / Why
- Scope
- Non-Goals
- Requirements
- Acceptance Criteria
- Test Plan
- Constraints
- Edge Cases / Failure Cases
- Resolved Questions & Decisions
- Risks / Trade-offs
- Impacted Capabilities / Modules

In that summary:
- there must be ZERO open assumptions; every item is either a confirmed fact (with its evidence/source) or a recorded decision I made
- under "Resolved Questions & Decisions", list each thing that was initially uncertain and how it was closed: by investigation (cite the file/spec/source) or by my answer/decision
- if anything is still unresolved, you are NOT done — resolve it (investigate or ask) before producing this summary; do not finalize with open questions
- keep it concise but complete
- Acceptance Criteria must be observable, pass/fail statements (not implementation steps)
- Test Plan must map each acceptance criterion to the concrete test that proves it (unit / integration / e2e), including edge and failure cases
- stay language- and framework-agnostic here; defer concrete test commands to the project's own conventions

After presenting the final summary, ask for confirmation to proceed with artifact generation.

## Artifact generation rules

After confirmation, generate SDD artifacts according to this workflow:

1. Create or update:
   - openspec/changes/<change-name>/proposal.md
   - openspec/changes/<change-name>/tasks.md
   - openspec/changes/<change-name>/specs/<capability-name>/spec.md for each affected capability
2. Follow Specification-Driven Development principles:
   - specification first
   - behavior over implementation
   - one spec per capability
   - concrete scenarios
   - clear goals and non-goals
3. Use:
   - ADDED Requirements for new behavior
   - MODIFIED Requirements for changed behavior
   - REMOVED Requirements only when necessary
4. Tasks must be ordered, concrete, and small enough to execute without ambiguity.
5. End tasks with test work: every acceptance criterion must have a corresponding test task that proves it.

## Writing rules for generated specs

- Proposal must explain why the change is needed, what changes, affected capabilities, goals, non-goals, decisions if needed, risks if relevant, and impact.
- Spec requirements must use SHALL or SHOULD language.
- Specs must describe observable behavior, not low-level implementation.
- Scenarios must be specific and testable.
- Tasks must map clearly to the spec.

## Start behavior

At the start of the command, ask only this:

What task or change do you want to specify?
