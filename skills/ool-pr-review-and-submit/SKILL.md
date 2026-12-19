---
name: ool-pr-review-and-submit
description: >-
  Runs the deterministic `pre_review_gate.sh` harness, then executes tiered
  cross-model PR review against the 6 Review Pillars using a 3-step backend
  cascade: (Path A) Antigravity Swarm Claude 5.5 (`> 5%` baseline quota),
  (Path B) local `claude` CLI (`<= 5%`, or opt-in `Claude Fable 5.2`
  escalation), or (Path C) fresh read-only Gemini Pro collaborator fallback
  (`Gemini Carbon (High)`). Creates a rich GitHub PR, publishes inline review
  highlight threads via `post_pr_review.sh`, gates auto-merge, and cleans up
  the worktree.
---

# Tiered PR Review (3-Step Cascade + Deterministic Gate) & PR Submission

Follow this runbook whenever implementation in an isolated worktree or feature branch is ready for pre-PR review and GitHub submission.

---

## Step 1: Deterministic Pre-Review Gate (`pre_review_gate.sh`) & Compilation Check

Before invoking any LLM reviewer:
1. **Run the zero-token deterministic validation harness:**
   ```bash
   PRE_GATE="$HOME/.gemini/config/plugins/ool-dev-workflow/skills/ool-pr-review-and-submit/scripts/pre_review_gate.sh"
   "$PRE_GATE" --worktree "<worktree>" --base "<base>"
   ```
   (Pass `--emulator-log /tmp/<task>-emulator.log` when you ran `firebase emulators:exec` for rules/backend changes.)
   - **Exit `1` (Hard Blocker):** Stop. Fix scratch files (`*-review.md`, `*-pr.md`, `*-review.session` inside worktree), whitespace/conflict markers, or unapproved `test/acceptance/` / `// AC-*` deletions or skips **before** calling any LLM reviewer.
   - **Exit `2` (Structured Warning Flags):** Capture the output verbatim and inject it into the reviewer brief in Step 3 (`CONTRACT_RELAXATION_DETECTED`, `NEW_DEPENDENCIES_ADDED`, `CODEGEN_OR_INDEX_ATTENTION`, `EMULATOR_PROOF_MISSING`).
   - **Exit `0`:** Clean pass.
2. **Verify Diff Self-Audit, Compilation, Emulators & UI Artifacts:** Confirm import integrity, zero duplicate declarations/arguments, no broken placeholder widgets, synced codegen (`build_runner` / `functions.yaml` / `firestore.indexes.json` + mobile backwards compatibility), `firebase emulators:exec` proof for rules/backend changes, Flutter UI artifacts (golden tests or screenshot/`widget_inspector` check) for major screen changes, and full module static analysis + tests passing with 0 errors.

---

## Step 2: Select Reviewer Tier & Run Pre-Flight 3-Step Backend Cascade

### 2.1 Pick the Tier
Inspect `git -C <worktree> diff --stat <base>` and the nature of the changes:

- **Small / Localized Tier (`Sonnet` class) when ALL hold:**
  - 1–2 modified source files, <=150 changed lines (excluding lockfiles/generated files).
  - Routine bug fix, isolated UI tweak, unit/widget test addition, documentation update, or minor config edit.
  - **Zero** schema/model migrations, backend/API endpoint changes, cross-module refactors, new architectural patterns, or security/auth rule edits.

- **Feature / Architecture Tier (`Opus` class) when ANY hold:**
  - 3+ modified source files OR >150 changed lines.
  - New feature or cross-module workflow.
  - Architectural refactoring or core domain logic (scheduling, timezones, payments, concurrency, state management).
  - Schema, codegen, or API contract changes (`dart_mappable`, `functions.yaml`, DB schemas, `shared/` or `engine/` packages).
  - Standard security, authentication, or access-control edits (`firestore.rules`, IAM, auth gates, `storage.rules`).
  - **When uncertain between Sonnet and Opus, default up to Opus.**

- **Critical / Frontier Escalation Tier (`Fable` class, opt-in only):**
  - Strictly opt-in for highest-stakes audits: major security/auth/`firestore.rules` overhauls, financial/payment engine changes, high-risk cross-module migrations, or explicit user request.
  - **Usage caution:** `Claude Fable 5.2` is CLI-only and draws down Claude subscription usage much faster than `Opus 5.5` — reserve sparingly.

### 2.2 Pre-Flight Quota Gate (Preserve Google AI Credits for Gemini)
Antigravity shares one baseline quota pool across `Claude Opus 5.5` and `Claude Sonnet 5.5`. With AI credits enabled (`useG1Credits: true`), `swarm` silently bills Google AI credits once baseline quota reaches `0%`.

1. Call `swarm{action: "models"}` (pass `all: true` if checking Gemini fallback tiers) and read `quotas["claude-opus-5-5-high"].quota_remaining`.
2. Probe local `claude` CLI availability:
   ```bash
   CLAUDE_REVIEW_SCRIPT="$HOME/.gemini/config/plugins/ool-dev-workflow/skills/ool-pr-review-and-submit/scripts/run_claude_cli_review.sh"
   [[ -x "$CLAUDE_REVIEW_SCRIPT" ]] && command -v claude >/dev/null 2>&1
   ```
3. Route along the **3-Step Cascade**:
   - **If `fable` tier:** Use **Path B (`--tier fable`)** when local `claude` CLI is installed & authenticated. If not available (collaborators without local `claude` CLI), use **Path A (`Claude Opus 5.5 (High)`)** when `quota_remaining > 5%`, else **Path C** *(which mechanically emits Trigger #6 `Human Review Required` so auto-merge pauses)*.
   - **For `sonnet` and `opus` tiers:**
     - **Path A — Antigravity Swarm Claude (`quota_remaining > 5%`):** Proceed to **Step 3A**.
     - **Path B — Local `claude` CLI (`quota_remaining <= 5%`, `0%`, or unavailable, AND local `claude` CLI is installed & authenticated):** Proceed to **Step 3B**.
     - **Path C — Collaborator Gemini Pro Fallback (`quota_remaining <= 5%` or Claude unavailable, AND no local `claude` CLI fallback):** Proceed to **Step 3C**.

---

## Step 3: Run the Review (Path A, B, or C)

First locate the rubric file:
- Check `<worktree>/.agents/agents/pr_reviewer.md`, then `<repo-root>/.agents/agents/pr_reviewer.md` (workspace rules take precedence when present).
- Otherwise use `$HOME/.gemini/config/plugins/ool-dev-workflow/agents/ool-pr-reviewer.md`.

### Step 3A: Antigravity Swarm Claude Reviewer (`quota_remaining > 5%`)
1. Call `swarm{action: "title", title: "Review: <task-name>"}`.
2. Call `swarm{action: "add", name: "reviewer", model: "<Claude Sonnet 5.5 (High) | Claude Opus 5.5 (High)>", brief: "..."}` with a self-contained brief containing `<worktree>`, `<base>`, relevant `specs/<capability>.md` paths, acceptance criteria, and any `pre_review_gate.sh` exit-`2` flags verbatim:
   > Read `<rubric-path>` first and follow its 6 Review Pillars, Anti-Sycophancy/Citation rules, PR Narrative, and High-Signal Novelty Audit strictly. Do NOT edit any repository files; do NOT invoke child subagents. Inspect `git -C <worktree> diff <base>` and surrounding context, write your complete canonical review markdown report to `/tmp/<task>-review.md`, and post `@coordinator Verdict: <APPROVE|REQUEST CHANGES> — /tmp/<task>-review.md` on the board.
3. End your turn to park at zero cost until `@coordinator` wakes you. If quota drops to `<= 5%`, kill the worker and fall through to Step 3B or Step 3C.

### Step 3B: Local `claude` CLI Reviewer (`quota_remaining <= 5%` or `fable` escalation)
```bash
"$HOME/.gemini/config/plugins/ool-dev-workflow/skills/ool-pr-review-and-submit/scripts/run_claude_cli_review.sh" \
  --worktree "<worktree>" \
  --base "<base>" \
  --tier "<opus|sonnet|fable>" \
  --effort "<high|xhigh>" \
  --rubric "<rubric-path>" \
  --output "/tmp/<task>-review.md" \
  --brief "<task summary, acceptance criteria, relevant specs/<capability>.md paths, and pre_review_gate.sh flags>"
```
This runs `claude -p --model <opus|sonnet|fable> --effort <high|xhigh>` (default `high`) read-only, writes `/tmp/<task>-review.md`, and saves `/tmp/<task>-review.session` for `--resume`.

### Step 3C: Collaborator Gemini Pro Fallback (`quota_remaining <= 5%` & no local `claude` CLI)
Spawn a **fresh, read-only** reviewer (preferred via `swarm`, or via `invoke_subagent` with parent saving output to `/tmp/<task>-review.md`) enforcing `<rubric-path>`:
- **Small / Localized diffs:** **`Gemini Carbon (High)`** (`gemini-4-carbon-high`; small-diff alternate **`Gemini Neon (High)`** if Carbon is unavailable).
- **Features, Architecture & Security diffs:** **`Gemini Carbon (High)`** (`gemini-4-carbon-high`, upgrading to `Gemini Carbon (XHigh)` if/when exposed by `swarm(action: "models", all: true)`; fallback **`Gemini Neon (XHigh)`** or `Model: "pro"` — note `Neon (XHigh)` shares the planner model family, leaving context isolation only).
- **Critical / `fable`-class diffs:** Use the Feature fallback **and state explicitly in the brief that this is a critical-tier same-family fallback** so Trigger #6 emits a mandatory `Human Review Required` inline thread.
- Include the exact `pre_review_gate.sh` flags and `specs/` paths in the brief.

---

## Step 4: Handle Verdict & Tear Down Reviewer

Read `/tmp/<task>-review.md` completely once the review finishes.

1. **If `REQUEST CHANGES`:** Fix every blocker in `<worktree>`, re-run `pre_review_gate.sh` + static analysis/codegen/tests, then re-review on the active backend:
   - **Swarm path (Claude Swarm or Gemini Pro Swarm fallback):** Re-check Claude quota if on Claude Swarm; post `@reviewer` on the board (`swarm_wait` / end turn). If Claude quota dropped `<= 5%`, kill the worker and fall over to Step 3B or Step 3C.
   - **Local `claude` CLI path:** Re-run with `--resume`, `--worktree`, and `--output`:
     ```bash
     "$HOME/.gemini/config/plugins/ool-dev-workflow/skills/ool-pr-review-and-submit/scripts/run_claude_cli_review.sh" \
       --resume --worktree "<worktree>" --base "<base>" \
       --tier "<opus|sonnet|fable>" --output "/tmp/<task>-review.md" \
       --brief "Resolved blockers: <summary>"
     ```
   - **Subagent fallback path:** Follow up via `send_message` to the existing subagent's `conversationId` (or re-invoke a fresh reviewer with the prior report attached if `send_message` is unavailable).
2. **Once `APPROVE`:**
   - **Swarm path:** `swarm{action: "kill", name: "reviewer"}`.
   - **CLI path:** `rm -f "/tmp/<task>-review.session"`.
   - Confirm `/tmp/<task>-review.md` exists before proceeding to Step 5.

---

## Step 5: Commit, Create Rich PR, Publish Inline Threads & Clean Worktree

1. **Commit and Push:**
   ```bash
   git -C <worktree> add -A
   git -C <worktree> commit -m "<type>(<scope>): <summary>"
   git -C <worktree> push -u origin <branch-name>
   ```
2. **Create Rich PR Description (Never bare `gh pr create --fill`):**
   Write `/tmp/<task>-pr.md` with **Goal & Overview**, **Key Implementation Changes**, and **Verification** (including `pre_review_gate.sh`, tests, emulators/UI artifacts, and codegen sync), then run:
   ```bash
   (cd <worktree> && gh pr create --title "<type>(<scope>): <summary>" --body-file /tmp/<task>-pr.md)
   ```
3. **Publish Review & Inline Highlight Threads:**
   ```bash
   POST_REVIEW_SCRIPT="$HOME/.gemini/config/plugins/ool-dev-workflow/skills/ool-pr-review-and-submit/scripts/post_pr_review.sh"
   [[ -x "$POST_REVIEW_SCRIPT" ]] || POST_REVIEW_SCRIPT="./scripts/post_pr_review.sh"
   (cd <worktree> && "$POST_REVIEW_SCRIPT" <pr-number> /tmp/<task>-review.md)
   # Whenever Path C audited a critical/fable diff OR pre_review_gate.sh emitted
   # CONTRACT_RELAXATION_DETECTED, pass --require-human-thread to fail closed:
   (cd <worktree> && "$POST_REVIEW_SCRIPT" --require-human-thread <pr-number> /tmp/<task>-review.md)
   ```
4. **Enable Auto-Merge (Gated on Conversation Resolution):**
   - **Exit `0`** (zero inline threads, OR `required_conversation_resolution=true` verified on base branch):
     ```bash
     (cd <worktree> && gh pr merge <pr-number> --auto --squash --delete-branch)
     # If allow_auto_merge is disabled on the repo, use direct squash merge:
     # gh pr merge <pr-number> --squash --delete-branch
     ```
   - **Exit `2`** (inline threads exist on an unprotected base branch, OR `--require-human-thread` fired with 0 inline threads): **Do NOT merge or enable `--auto`.** Leave the PR open for human review of the open threads.
5. **Clean Up Worktree & Protect Root Checkout:**
   - If the PR is merged or auto-merge is active (and `./scripts/worktree.sh` exists), run `./scripts/worktree.sh clean <task-name>` from `<repo-root>`. Never run `git checkout`, `git pull`, or edit files in the root checkout automatically.
   - Report to the user: clickable PR URL, review backend (`Antigravity Swarm (Claude)` vs. `Claude CLI` vs. `Gemini Pro Fallback (Swarm/Subagent)`) + model/tier used, `pre_review_gate.sh` result, summary of any open inline threads requiring sign-off, and reminder to run `./scripts/worktree.sh sync` on demand.
