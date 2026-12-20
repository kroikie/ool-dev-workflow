# Dim Factory SDLC (`ool-dev-workflow`)

A human-first guide to how we design, build, validate, and ship software across our Antigravity + Flutter/Firebase projects.

---

## 1. Why "Dim Factory" (vs. Dark Factory)?

In a fully automated "dark factory," agents ship straight to production with the lights off. We keep the lights **dim**—automating code generation, deterministic checks, and first-pass review while keeping humans firmly in charge of intent, architecture trade-offs, and high-signal risk decisions.

The workflow combines three principles:

- **Design is the New Code** (*Elephant-Goldfish Model*): When generating code is fast and cheap, unstated assumptions are expensive. A context-rich **Elephant** session drafts living specs and plans; two cold-context **Goldfish** subagents audit them *before* implementation starts.
- **Validation is the New Code** (*10% Model / 90% Harness*): Prose instructions are not safety nets. We anchor behavior in Red-Green acceptance tests (including negative/adversarial cases), real Firebase Emulators, Flutter UI visual artifacts, and a zero-token deterministic gate (`pre_review_gate.sh`).
- **Judgment is the Job**: Humans stop reading routine boilerplate line-by-line and instead focus on `specs/<capability>.md`, `/plan` approvals, and high-signal inline PR review threads.

---

## 2. End-to-End Lifecycle

```mermaid
flowchart TD
    A["Idea / Bug / GH Issue"] --> B{"Change Tier?"}
    B -- "Small Fix (Sonnet)" --> F["Isolated Worktree<br/>(./scripts/worktree.sh create)"]
    B -- "Feature / Arch / Security (Opus / Fable)" --> C["1. Living Spec<br/>(specs/&lt;capability&gt;.md<br/>EARS REQ-* + AC-*)"]
    C --> D["2. /plan Artifact<br/>(Orchestrator Neon:<br/>AC -&gt; Test Matrix + Negative Cases)"]
    D --> E["3. Upstream Goldfish (2-Agent Tiered Split)<br/>Routine: Parallel (Carbon High + Helium XHigh; re-run Executor on structural changes)<br/>High-Stakes: Sequential (Opus 5.5 -&gt; Revise -&gt; Helium XHigh)"]
    E -- "Blockers Found (max 2 loops)" --> D
    E -- "Ready" --> H["4. Human Approval<br/>(Inline Comments / Proceed)"]
    H --> F
    F --> G["5. Red-Green Execution (Helium)<br/>Write Failing test/acceptance/ -&gt; Implement -&gt;<br/>Firebase Emulators / Flutter UI Artifacts"]
    G --> I["6. Deterministic Gate<br/>(pre_review_gate.sh:<br/>0 LLM Tokens)"]
    I -- "Exit 1: Blocker" --> G
    I -- "Exit 0 / Exit 2 Warnings" --> J["7. Cold PR Reviewer<br/>Path A: Claude Swarm (&gt;5%)<br/>Path B: Claude CLI (&lt;=5% / Fable)<br/>Path C: Gemini Carbon Fallback"]
    J -- "REQUEST CHANGES" --> G
    J -- "APPROVE" --> K["8. Rich PR + post_pr_review.sh<br/>(Inline Human Judgment Gate)"]
    K -- "Exit 2: Open Threads" --> L["Human Resolves Threads &amp; Merges"]
    K -- "Exit 0: Clean / Protected" --> M["Auto-Merge / Squash Merge"]
    L --> N["9. Worktree Clean<br/>(./scripts/worktree.sh clean)"]
    M --> N
    N -. "Periodic / Pre-Milestone" .-> O["/ool-drift-report<br/>(specs/ vs. Live Code Audit)"]
```

---

## 3. The 4-Layer Hierarchy & Refactor Test

Each artifact has one job so nothing duplicates or rots:

| Layer | Location | Lifetime | Owns |
| :--- | :--- | :--- | :--- |
| **1. Plugin Rules** | `ool-dev-workflow/rules/AGENTS.md` | Shared across repos | Workflow, model roles, Goldfish gates, deterministic checks, review cascade |
| **2. Repo Constitution** | `<repo>/AGENTS.md`, `Infrastructure.md`, `DESIGN.md` | Per repo (Git) | Architecture boundaries, state/codegen conventions, visual tokens, worktree scripts |
| **3. Living Specs** | `<repo>/specs/<capability>.md` | Evolves in place (Git) | **WHAT & WHY:** EARS `REQ-*`, Given/When/Then `AC-*`, security/data invariants |
| **4. Implementation Plan** | `<Artifact Directory>/implementation_plan.md` | Ephemeral per PR | **HOW & NOW:** exact files, symbols, `AC -> Test Matrix` (with negative cases), commands |

**Refactor Test:** *"If I rewrote the Flutter UI or refactored the Dart backend tomorrow, would this sentence still be true?"*
- **Yes** -> `specs/<capability>.md` (no `.dart` paths, widget trees, or pixel tokens).
- **No** -> `implementation_plan.md` (or `DESIGN.md` for visual tokens).

---

## 4. Sizing Cheat Sheet (Right-Sizing Ceremony)

| Change Type | Living Spec (`specs/`) | `/plan` + Upstream Goldfish | Downstream Review Tier |
| :--- | :--- | :--- | :--- |
| **Small bugfix / copy / test / docs** (1–2 files, <=150 lines, no schema/backend/rules) | Skip unless documenting a newly discovered edge case | Skip | `Sonnet 5.5` (or Path C `Gemini Carbon (High)` / alt `Gemini Neon (High)`) |
| **Routine feature / refactor** (3+ files, domain logic, API/codegen, standard rules) | Create/update `REQ-*` + `AC-*` | Required + **Parallel Goldfish** (`Carbon (High)` + `Helium (XHigh)`; re-run Executor on structural changes) | `Opus 5.5` (Path C fallback `Gemini Carbon (High)`) |
| **High-stakes / Multi-milestone / Security** (rules overhaul, payments, risky migrations) | Create/update with explicit invariants | Required + **Sequential Goldfish** (`Opus 5.5` → revise → `Helium (XHigh)`) | `Fable 5.2` CLI (or `Opus 5.5` + mandatory human sign-off under Path C) |

---

## 5. Roles, Models & Collaborator Parity

One plugin adapts automatically to every contributor's Antigravity subscription and local tooling:

- **Elephant Planner (`Orchestrator (Neon)` / `Gemini Neon (XHigh)`):** Runs in read-only Plan Mode. Explores the repo, updates living specs, drafts `/plan`, and persists `/plan` artifacts for human approval.
- **Executor (`Gemini Helium`):** Executes directly in an isolated git worktree with warm context—no redundant `flash` author subagent on single-stream tasks. Parallel Swarm workers (`Gemini Helium (XHigh)` / `(High)` / `(Medium)` / `(Low)`) are reserved for 2+ independent slices.
- **Upstream Goldfish Pair (Pre-Code, Strictly Orthogonal, Hybrid Parallel / Sequential):**
  - Routine `Opus` features dispatch both in **parallel** (1 wall-clock wait), with a mandatory `ool-executor-goldfish` re-run if `ool-architect-goldfish` changes architecture, schema, or touched files; high-stakes / multi-milestone / `Fable` designs run **sequentially** (`Opus 5.5` Architect → revise spec/plan → `Helium (XHigh)` Executor cold on the settled plan).
  - **`ool-architect-goldfish`:** Audits YAGNI, codebase reuse, security/concurrency/backwards-compat invariants, and negative `AC-*` coverage. Forbidden from nitpicking step wording. Runs on `Gemini Carbon (High)` for routine features and `Claude Opus 5.5 (High)` (Swarm/CLI; fallback `Gemini Carbon (High)`) for high-stakes designs.
  - **`ool-executor-goldfish`:** Runs on `Gemini Helium (XHigh)` as a cold-start canary test. Writes a **Cold Paraphrase** before listing findings, verifies exact paths/symbols/prerequisites, and checks that verification commands cover every modified module. Forbidden from redesigning architecture.
- **Downstream Cold PR Reviewer (3-Step Cascade — `ool-pr-reviewer`):**
  1. **Path A — Antigravity Swarm Claude (`quota_remaining > 5%`):** `Claude Sonnet 5.5 (High)` or `Claude Opus 5.5 (High)`.
  2. **Path B — Local `claude` CLI (`quota_remaining <= 5%` or unavailable, when `claude` CLI is installed & authenticated; primary for `Fable 5.2`):** Runs `run_claude_cli_review.sh --tier <sonnet|opus|fable>`.
  3. **Path C — Collaborator Gemini Pro Fallback (`quota_remaining <= 5%` or unavailable, AND no local `claude` CLI):** Runs a fresh, read-only `swarm` reviewer (or `invoke_subagent`) using **`Gemini Carbon (High)`** (`gemini-4-carbon-high`—Antigravity currently exposes Carbon up to `High`; documents future `Gemini Carbon (XHigh)` upgrade and **`Gemini Neon (XHigh)`** / `Model: "pro"` fallback, plus `Gemini Neon (High)` as a small-diff alternate). Critical/`fable`-class diffs reviewed under Path C **mechanically trigger a mandatory human-review inline thread** (Trigger #6).
- **Human Maintainer:** Owns specs, approves `/plan` artifacts, resolves high-signal inline PR threads, and handles deferred ideas via GitHub Issues.

---

## 6. The Validation Stack

1. **Red-Green Negative-First Acceptance Tests (`test/acceptance/` & `// AC-*`):** On `Opus`/`Fable` work, every security, schema, concurrency, and offline invariant requires an explicit negative/adversarial assertion (`PERMISSION_DENIED`, legacy mobile payload deserialization, duplicate trigger idempotency, graceful error/cache state). Write and run acceptance tests **Red** (failing for the right reason) before implementing production code (**Green**).
2. **Mini Digital Twin (`firebase emulators:exec`):** Rules (`firestore.rules`, `storage.rules`) and Cloud Functions behavioral changes are verified against real local Firebase Emulators rather than mocks alone.
3. **Artifact-Based Flutter UI Validation:** New screens or substantial interactive layout reworks require golden tests (`flutter test` / `--update-goldens`) OR rendered emulator/device screenshot / `flutter_driver` / `widget_inspector` verification.
4. **Deterministic Gate (`pre_review_gate.sh` — 0 LLM Tokens):** Runs *before* any PR reviewer:
   - **Exit `1` (Hard Blocker):** Scratch files (`*-review.md`, `*-pr.md`, `*-review.session`) inside worktree, `git diff --check` errors or conflict markers, or **mechanical Anti-Reward-Hacking** (deleted/skipped `test/acceptance/` or `// AC-*` tests without a companion `specs/` diff).
   - **Exit `2` (Structured Flags forwarded to reviewer):** `CONTRACT_RELAXATION_DETECTED`, `NEW_DEPENDENCIES_ADDED` (slopsquatting audit), `CODEGEN_OR_INDEX_ATTENTION` (`*.mapper.dart`, `functions.yaml`, `firestore.indexes.json`), and `EMULATOR_PROOF_MISSING`.
5. **High-Signal Inline PR Gate (`post_pr_review.sh`):** Posts review reports and `json:pr-comments` inline threads (failing closed on malformed JSON fences or `REQUEST CHANGES`, and supporting `--require-human-thread` for Trigger #6 / `CONTRACT_RELAXATION_DETECTED`), then verifies `required_conversation_resolution=true` on the base branch. On unprotected repos (e.g., GitHub Free private org repos), it exits **`2`** and disables auto-merge so humans must resolve open threads before merging.

---

## 7. Day-to-Day Developer Playbook

### Install & Update the Plugin
```bash
# Recommended (easy git pull updates):
git clone https://github.com/kroikie/ool-dev-workflow ~/.gemini/config/plugins/ool-dev-workflow

# Alternative via Antigravity CLI:
agy plugin install https://github.com/kroikie/ool-dev-workflow

# Update later (git clone installs):
git -C ~/.gemini/config/plugins/ool-dev-workflow pull
# (If installed via `agy plugin install`, re-run `agy plugin install` to update.)
```

> **Migrating existing machines:** Clear any old Dim Factory / model-role rules from `~/.gemini/config/AGENTS.md` so they don't duplicate or override `ool-dev-workflow/rules/AGENTS.md`.

### Worktree Workflow (Never Edit Trunk Directly)
```bash
./scripts/worktree.sh create <task-name>   # Branch off latest origin/main or origin/master
./scripts/worktree.sh clean <task-name>    # Clean up after merge / PR decision
./scripts/worktree.sh sync                 # Update local trunk on demand
```

### Core Commands
- **`/plan <goal>`:** Always persists a reviewable plan artifact (with 2-agent tiered Upstream Goldfish on `Opus`/`Fable` tiers: parallel for routine features, sequential for high-stakes designs).
- **`pre_review_gate.sh --worktree <wt> --base origin/main`:** Zero-token deterministic check before PR review (optional `--emulator-log <file>` and `--json`).
- **`/ool-drift-report`:** Run monthly or before major milestones to compare `specs/*.md` against live code and `test/acceptance/` (writes `/tmp/<repo>-YYYY-MM-DD-drift-report.md`).
- **GitHub Issues (Manual Overflow Valve):** Explicitly file issues for deferred follow-ups so PRs stay focused and bloat-free—no automated issue-creation ceremony required.
