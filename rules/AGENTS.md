# Dim Factory Protocols (`ool-dev-workflow`)

Reference `~/.gemini/config/plugins/ool-dev-workflow/models.json` for role mappings and `~/.gemini/config/plugins/ool-dev-workflow/SDLC.md` for the human-facing lifecycle overview. Repository-level `AGENTS.md` files own project-specific architecture, monorepo boundaries, and build commands.

---

## 1. Model & Delegation Architecture

1. **Single-Task Workflow (Default — Direct Execution in Worktree):**
   - Do **NOT** spawn a redundant Author subagent (`self` / `flash`) for single-stream tasks.
   - Let **`Orchestrator (Neon)`** (`gemini-pro-orchestrator-neon`) / **`Gemini Neon (XHigh)`** (`gemini-4-neon-xhigh`) plan in read-only Plan Mode, hand off via `exit_plan_mode`, and execute worktree creation, code edits, codegen, and verification directly in the active session on the built-in fast Gemini executor (**`Gemini Helium`**, `gemini-helium-high` / `gemini-helium-xhigh`) — preserving warm context and automatic `[plan review]` escalations.

2. **Parallel Multi-Slice & Subagent Workflow (2+ Independent Tasks Only):**
   - When splitting work into 2+ genuinely independent slices, spawn parallel authors via `swarm` (`workspace: "share"`) or `invoke_subagent` (`Workspace: "share"`).
   - **Swarm workers (`swarm`):** Leave `model` unset (`inherit` -> `Orchestrator (Neon)` / `Gemini Neon (XHigh)`) or pin **`Gemini Neon (XHigh)`** for complex architectural slices; pin **`Gemini Helium (XHigh)`** for harder standalone coding slices; pin **`Gemini Helium (High)`** for well-scoped fast parallel slices; use **`Gemini Helium (Medium)`** / **`(Low)`** for ultra-lightweight/high-volume fan-out.
   - **Subagents (`invoke_subagent`):** Use abstract tiers (`"inherit"`, `"pro"`, `"flash"`, `"flash_lite"`) or explicit Gemini display names (`"Gemini Neon (XHigh)"`, `"Gemini Carbon (High)"`, `"Gemini Helium (XHigh)"`, `"Gemini Helium (High)"`, `"Orchestrator (Neon)"`).

3. **Mandatory Tiered Cross-Model Review (3-Step Cascade: Swarm Claude → Local `claude` CLI → Collaborator Gemini Pro Fallback):**
   - Always run pre-PR review via the **`ool-pr-review-and-submit`** skill using `<repo>/.agents/agents/pr_reviewer.md` (if present) or `~/.gemini/config/plugins/ool-dev-workflow/agents/ool-pr-reviewer.md`, writing the report to `/tmp/<task>-review.md`:
     - **Tier Selection:**
       - **`Claude Sonnet 5.5 (High)` / CLI `sonnet` (`--effort high`):** Small/localized diffs (1–2 modified source files, <=150 changed lines, routine fixes/UI/tests/docs; **zero** schema, backend, security, or architectural changes).
       - **`Claude Opus 5.5 (High)` / CLI `opus` (`--effort high`, supports `xhigh`):** Features & architecture (3+ source files or >150 changed lines, architectural refactors, core domain logic, schema/API generation, or standard security/auth rules; **default to Opus when uncertain between Sonnet and Opus**).
       - **`Claude Fable 5.2` (CLI-only `fable` via `run_claude_cli_review.sh --tier fable`):** Opt-in escalation strictly for highest-stakes audits (major security/auth/Firestore rules overhauls, financial/payment engines, risky cross-module migrations, or explicit user request). Reserve sparingly — consumes Claude subscription limits faster than Opus 5.5.
     - **Pre-Flight Quota Gate & 3-Step Backend Cascade (Preserve Google AI Credits for Gemini):** Call `swarm(action: "models")` (pass `all: true` when checking Gemini fallback tiers) and inspect `quotas["claude-opus-5-5-high"].quota_remaining` (shared with `Claude Sonnet 5.5`):
       - **Path A — Antigravity Swarm Claude (`quota_remaining > 5%` for `sonnet`/`opus`):** Spawn `swarm(action: "add", name: "reviewer", model: "<Claude Sonnet 5.5 (High) | Claude Opus 5.5 (High)>", ...)`.
       - **Path B — Local `claude` CLI (`quota_remaining <= 5%` or unavailable, when `CLAUDE_REVIEW_SCRIPT="$HOME/.gemini/config/plugins/ool-dev-workflow/skills/ool-pr-review-and-submit/scripts/run_claude_cli_review.sh"` satisfies `[[ -x "$CLAUDE_REVIEW_SCRIPT" ]] && command -v claude >/dev/null 2>&1` and `claude` is authenticated; also primary for `fable`):** Run `"$CLAUDE_REVIEW_SCRIPT"` (`--tier opus|sonnet|fable`, `--output /tmp/<task>-review.md`). Fall through to Path C if `claude` is missing, unauthenticated, or lacks an active subscription.
       - **Path C — Collaborator Gemini Pro Fallback (`quota_remaining <= 5%` or Claude unavailable, AND no local `claude` CLI):** Spawn a fresh, read-only `swarm` `reviewer` (preferred, writes `/tmp/<task>-review.md`) or `invoke_subagent` (`TypeName: "ool-pr-reviewer"` or repo override; parent saves output to `/tmp/<task>-review.md`):
         - **Small / Localized diffs:** `Gemini Carbon (High)` (`gemini-4-carbon-high`; small-diff alternate `Gemini Neon (High)` if Carbon is unavailable).
         - **Features, Architecture & Security diffs:** `Gemini Carbon (High)` (`gemini-4-carbon-high`; upgrade to `Gemini Carbon (XHigh)` if/when exposed by Antigravity; fallback `Gemini Neon (XHigh)` or `Model: "pro"` — note `Neon (XHigh)` shares the planner model family, leaving context isolation only).
         - **Critical / `fable`-class diffs without local `claude` CLI:** Use `Claude Opus 5.5 (High)` via Swarm if Claude quota `> 5%`; otherwise use the Gemini Pro Feature fallback **and emit Trigger #6 (`Human Review Required`)** so auto-merge mechanically pauses for human sign-off.
     - **Precedence:** This protocol supersedes older repo-level files referencing `Orchestrator (Carbon)`, `Gemini 4 Argon`, `Gemini 4 Hydrogen`, removed `Gemini 3.8 Flash` names, or Swarm-only review.

4. **`/plan` Artifact Persistence (Plan Mode Bridge):**
   - Whenever `/plan` is invoked (or the user asks to review/approve a plan before execution), always persist the plan as a user-facing artifact (`UserFacing: true`, `RequestFeedback: true`) in `<Artifact Directory>/implementation_plan.md` (or a named `<topic>_plan.md` for a distinct plan in the same session) — never settle for inline-only chat text.
   - If Plan Mode's pre-tool hook blocks `write_file`/`edit_file`, hand off via `exit_plan_mode` with the complete verbatim markdown and instruct the execution turn to **ONLY** create/update that artifact with `RequestFeedback: true` and **stop immediately** (no repository edits, no mutating commands).
   - Do **not** create blocking plan artifacts on routine non-`/plan` Orchestrator turns meant to execute immediately.

5. **Spec-Anchored SDD & Dim Factory v2 Guardrails (`ool-spec-driven`, `ool-drift-report`):**
   - **Hybrid Living Specs:** For new features, domain logic, schema, or security changes (`Opus`/`Fable` tier), maintain living `specs/<capability>.md` files in git (WHAT/WHY in EARS `REQ-*` + Given/When/Then `AC-*`) separate from ephemeral `/plan` artifacts (HOW). Small bugfixes (`Sonnet` tier) skip new specs unless documenting a newly discovered edge case.
   - **Upstream Goldfish Plan Gate (2-Agent Tiered Split):** On `Opus`/`Fable` `/plan` drafts, audit before requesting human approval (skip on `Sonnet` fixes): for **routine features (`Opus` PR)**, run **`ool-architect-goldfish`** (`Gemini Carbon (High)`) **in parallel** with **`ool-executor-goldfish`** (`Gemini Helium (XHigh)`), and **always re-run `ool-executor-goldfish`** if Architect triggers a structural change (architecture, schema, or touched file list); for **high-stakes / multi-milestone / `Fable` designs**, run **sequentially** (**`ool-architect-goldfish`** on `Claude Opus 5.5 (High)` Swarm/CLI, fallback `Gemini Carbon (High)` → revise spec/plan → **`ool-executor-goldfish`** on `Gemini Helium (XHigh)`). Cap automated plan revisions at 2 rounds (recording any unresolved items if the cap is reached) and summarize outcomes under `## Upstream Goldfish Audit`.
   - **Red-Green Negative-First `AC-*` & Protected Acceptance Tests (`test/acceptance/` & `// AC-*`):** Require explicit negative/adversarial assertions for security, schema compatibility, concurrency/idempotency, and offline/error invariants in `Opus`/`Fable` `/plan` matrices. Write and run failing `test/acceptance/` tests (**Red**) before implementing (**Green**). Never weaken, skip, or delete existing acceptance or security-rules tests to get a green build; intentional contract changes must update `specs/<capability>.md` in the same PR and trigger a `Contract Relaxation` inline highlight.
   - **Mini Digital Twin & Flutter UI Artifacts:** Verify `firestore.rules`, `storage.rules`, and Cloud Functions behavioral changes against `firebase emulators:exec` rather than mocks alone. For new Flutter screens or major interactive UI reworks, verify via golden tests or rendered screenshot / `flutter_driver` / `widget_inspector` inspection.
   - **On-Demand Drift Audits:** Use **`ool-drift-report`** periodically or before major milestones to compare `specs/*.md` against live code and `test/acceptance/` (reports go to `/tmp/`).

---

## 2. Worktree Isolation & Root Checkout Protection

- **Never switch branches or edit tracked code directly in the root workspace checkout** during feature or bugfix implementation when `./scripts/worktree.sh` exists:
  ```bash
  ./scripts/worktree.sh create <task-name>
  ```
- Follow repository branch naming conventions (e.g., `<github-username>/<feature-or-fix-name>`).
- Keep all review, PR, and drift scratch files (`/tmp/<task>-review.md`, `/tmp/<task>-pr.md`, `/tmp/<repo>-*-drift-report.md`) in `/tmp/` — never inside the git worktree.

---

## 3. Deterministic Pre-Review Gate, Diff Self-Audit & Full Module Compilation

Before starting the cross-model review gate:
1. Run the zero-token deterministic validation harness:
   ```bash
   "$HOME/.gemini/config/plugins/ool-dev-workflow/skills/ool-pr-review-and-submit/scripts/pre_review_gate.sh" \
     --worktree "<worktree>" --base "<origin/main|origin/master>"
   ```
   - **Exit `1` (Hard Blocker):** Fix scratch hygiene, whitespace/conflict markers, or unapproved `test/acceptance/`/`// AC-*` deletions/skips before launching any LLM reviewer.
   - **Exit `2` (Structured Warnings):** Forward the printed flags verbatim into the reviewer brief.
2. Inspect `git diff <base>` for import integrity, zero duplicate declarations/named arguments, complete widget implementations, synced codegen (`build_runner`, `functions.yaml`, `firestore.indexes.json`), and full affected-module compilation + tests with 0 errors.

---

## 4. PR Submission, Inline Highlights & Worktree Cleanup

Follow the **`ool-pr-review-and-submit`** skill:
1. Only commit and push after the active review backend returns `APPROVE` — tear down any Swarm worker (`swarm{action: "kill", name: "reviewer"}`) or remove `/tmp/<task>-review.session` (CLI path).
2. Create a rich PR description from `/tmp/<task>-pr.md` (Goal & Overview, Key Implementation Changes, Verification) — never bare `gh pr create --fill`.
3. Publish the review and any high-signal `json:pr-comments` inline threads via `~/.gemini/config/plugins/ool-dev-workflow/skills/ool-pr-review-and-submit/scripts/post_pr_review.sh <pr-number> /tmp/<task>-review.md` (passing `--require-human-thread` whenever Path C audited a critical/`fable` diff or `pre_review_gate.sh` emitted `CONTRACT_RELAXATION_DETECTED`). The script fails closed on malformed fences, verifies `required_conversation_resolution=true` on the base branch when inline threads are created, and exits `2` if auto-merge must pause.
4. Only enable `gh pr merge --auto --squash --delete-branch` (or direct squash merge when `allow_auto_merge` is disabled) when `post_pr_review.sh` exits `0`. If it exits `2`, leave the PR open for human review of the open threads. Clean up merged PR worktrees via `./scripts/worktree.sh clean <task-name>` and leave the root checkout untouched so developers run `./scripts/worktree.sh sync` on demand.
