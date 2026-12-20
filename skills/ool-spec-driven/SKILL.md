---
name: ool-spec-driven
description: >-
  Spec-Anchored Spec-Driven Development (SDD) workflow with Hybrid Living specs
  (`specs/<capability>.md` using EARS `REQ-*` + Given/When/Then `AC-*`),
  protected `test/acceptance/` scenarios, and Firebase Emulator Mini Digital Twin
  verification (`firebase emulators:exec`). Use when planning or implementing
  new features, domain logic, schema changes, or security rules.
---

# Spec-Anchored SDD + Lightweight Software Factory Guardrails

Follow this workflow to keep product behavior anchored in version-controlled specs (`specs/<capability>.md`) while keeping `/plan` artifacts (`implementation_plan.md`) disposable per PR.

---

## 1. The 4-Layer Hierarchy & Refactor Test

| Layer | Location | Scope | Owns |
| :--- | :--- | :--- | :--- |
| **1. Plugin Rules** | `ool-dev-workflow/rules/AGENTS.md` | Cross-project | Engineering workflow, model roles, SDD sizing, Goldfish & review gates |
| **2. Repo Constitution** | `<repo>/AGENTS.md`, `Infrastructure.md`, `DESIGN.md` | Per-repo | Architecture boundaries, state/codegen patterns, visual tokens |
| **3. Living Specs** | `<repo>/specs/<capability>.md` | Per-capability (Git) | **WHAT & WHY:** behavior, `REQ-*`, `AC-*`, security/data invariants |
| **4. Implementation Plan** | `<Artifact Directory>/implementation_plan.md` | Per-PR (Ephemeral) | **HOW & NOW:** exact files, symbols, `AC-*` -> test matrix, commands |

Apply the **Refactor Test** before writing anything into a spec:
- *"If I rewrote the Flutter UI or refactored the Dart backend tomorrow, would this sentence still be true?"*
  - **Yes** -> put it in `specs/<capability>.md` (no `.dart` paths, widget trees, class names, or pixel/color tokens).
  - **No** -> put it in `implementation_plan.md` (or `DESIGN.md` for visual tokens).

---

## 2. Hybrid Living Spec Template (`specs/<capability>.md`)

Keep each spec concise (1–2 pages max). One living file per capability/domain (e.g., `specs/avatars.md`, `specs/booking-flow.md`) evolves in place across PRs without separate change-delta folders.

```markdown
# <Capability Title>

## Goal & Non-Goals
- **Goal:** <What problem this capability solves for users/systems.>
- **Non-Goals:** <Explicit boundaries / deferred scope.>

## Requirements
<!-- EARS syntax:
  - Always:       The system shall <action>.
  - Trigger:      WHEN <event>, the system shall <action>.
  - State:        WHILE <state>, the system shall <action>.
  - Guard/Error:  IF <condition>, THEN the system shall <action>.
  - Feature flag: WHERE <feature>, the system shall <action>.
-->
- **REQ-1:** WHEN <trigger>, the system shall <observable behavior>.
- **REQ-2:** IF <condition>, THEN the system shall <guard/fallback behavior>.

## Acceptance Criteria
- **AC-1:** Given <precondition>, when <action>, then <verifiable outcome>.
- **AC-2:** Given <precondition>, when <action>, then <verifiable outcome>.

## Invariants & Security Constraints
- Authentication, Firestore/Storage ownership, and App Check constraints.
- Backwards compatibility with older deployed iOS/Android app versions and legacy Firestore documents.

## Edge Cases & Decisions
- Updated iteratively when implementation uncovers real-world constraints.
```

---

## 3. SDD Sizing Matrix (Avoiding Waterfall Overhead)

| Change Type | `specs/<capability>.md` (Git) | `/plan` Artifact | Verification & Review Tier |
| :--- | :--- | :--- | :--- |
| **New feature / domain logic / schema / security change** | Create or update (`REQ-*`, `AC-*`, invariants) before or alongside `/plan` | Required (include **AC → Test Matrix**) | `Opus 5.5` (or `Fable 5.2` for critical security/payments) |
| **Multi-file refactor** | Update only if behavioral contracts or edge cases change | Required | `Opus 5.5` |
| **Bug violating an existing `REQ-*` / `AC-*`** | Do **not** alter the spec | Skip for small fixes | Write failing regression test for the violated `AC-*`, fix, verify (`Sonnet 5.5` if small) |
| **Bug uncovering an undocumented edge case** | Add 1–3 lines (`REQ-*`/`AC-*`/edge case) to existing spec in same PR | Skip for small fixes | Regression test + fix (`Sonnet 5.5` or `Opus 5.5`) |
| **Pure UI polish / Gradle / Xcode / CI fix** | Skip | Skip (unless risky migration) | Standard build/test + `Sonnet 5.5` / `Opus 5.5` |

**Iterative Learning Loop:** If implementation in the worktree reveals a real Flutter/Firebase constraint (e.g., iOS background limits, composite index requirements, or legacy document shapes), update `specs/<capability>.md` in the **same worktree** so spec, code, and tests land atomically in one PR.

---

## 3.5 Upstream Goldfish Plan Gate (2-Agent Tiered Split: Parallel Routine / Sequential High-Stakes)

Before handing an **`Opus`/`Fable`-tier** `/plan` artifact to the user with `RequestFeedback: true`, run **two strictly orthogonal, cold-context read-only Goldfish reviewers** using a hybrid topology (skip both on `Sonnet`-tier small fixes):

| Plan Tier | Topology | Agent 1: `ool-architect-goldfish` (Design / YAGNI / Reuse / Invariants) | Agent 2: `ool-executor-goldfish` (Cold Paraphrase / Literal Dry-Run / Verify) |
| :--- | :--- | :--- | :--- |
| **Small fix (`Sonnet`)** | *Skip* | *Skip* | *Skip* |
| **Routine feature (`Opus` PR)** | **Parallel** *(re-run Executor if Architect changes structure)* | `invoke_subagent(TypeName: "ool-architect-goldfish", Model: "Gemini Carbon (High)")` *(fallback `"pro"`)* | `invoke_subagent(TypeName: "ool-executor-goldfish", Model: "Gemini Helium (XHigh)")` |
| **High-stakes / Multi-milestone / `Fable` design** *(major refactors, rules overhauls, payments)* | **Sequential** *(Architect -> revise spec/plan -> Executor)* | `ool-architect-goldfish` rubric on **`Claude Opus 5.5 (High)`** (`swarm` `> 5%` writing `/tmp/<task>-arch-goldfish.md` & posting `@coordinator`, or `run_claude_cli_review.sh --mode plan-goldfish --tier opus --plan-file "<Artifact Directory>/implementation_plan.md" --rubric "$HOME/.gemini/config/plugins/ool-dev-workflow/agents/ool-architect-goldfish.md" --output /tmp/<task>-arch-goldfish.md` when `<= 5%`; collaborator fallback `Gemini Carbon (High)`) | `invoke_subagent(TypeName: "ool-executor-goldfish", Model: "Gemini Helium (XHigh)")` *(dispatched cold after Architect findings are resolved)* |

- **Context isolation:** Pass only the target `specs/<capability>.md` path, the `/plan` artifact path, and relevant repository paths — never paste brainstorming chat history.
- **Mandatory post-redesign Executor re-run & round cap:** On routine parallel runs, if `ool-architect-goldfish` changes the architecture, schema, or touched file list, discard stale `ool-executor-goldfish` notes from the superseded draft, revise the spec & plan, and **always re-run `ool-executor-goldfish`** on the revised plan before requesting human approval. On high-stakes sequential runs, resolve `ool-architect-goldfish` blockers first and then launch `ool-executor-goldfish` cold against the settled plan. Never dispatch Executor ahead of (or without) Architect. Cap automated revision loops at 2 rounds; if the cap is reached (including a round-2 structural change), stop automating and record unresolved Architect/Executor items under `## Upstream Goldfish Audit` for human judgment.
- Append a concise `## Upstream Goldfish Audit` section inside the `/plan` artifact summarizing verdicts, key plan revisions made, and any remaining trade-offs requiring human judgment.

---

## 4. Software Factory Guardrail #1 — Mini Digital Twin (`firebase emulators:exec`)

Treat the project's configured `firebase.json` Emulator Suite as a local **Digital Twin** for security rules and backend/client integration:

- Whenever `firestore.rules`, `storage.rules`, or Cloud Functions (`functions/` / `engine/`) behavior changes, verify behavioral `AC-*` scenarios against real local emulators rather than relying solely on mocked unit tests:
  ```bash
  firebase emulators:exec --only auth,firestore,storage,functions "<test-command>"
  ```
- **Worktree & Port Awareness:** Check the repo's `firebase.json` before launching emulators in parallel worktrees (e.g., custom Firestore or Data Connect ports configured in `firebase.json`). Avoid colliding with an already-running emulator instance on the same ports.

---

## 4.5 Artifact-Based UI Validation (Flutter Screens)

For PRs that introduce a new Flutter screen or substantially rework interactive UI flows/layouts (excluding minor copy/color tweaks), pair `flutter analyze` + unit/widget tests with artifact-backed visual verification:
- Flutter golden tests (`flutter test` / `--update-goldens`), **OR**
- Rendered emulator/device screenshot inspection or `flutter_driver` / `widget_inspector` verification confirming layout bounds (no overflows), dark/light theme readability, and preserved interactive controls.

---

## 5. Software Factory Guardrail #2 — Red-Green Negative-First Acceptance Protocol & Anti-Reward-Hacking

Separate stable behavioral contracts from implementation unit tests, and break single-turn confirmation bias:

- **Dedicated Layout:** Place behavioral acceptance, security-rules, and emulator-backed E2E tests mapped to `AC-*` in dedicated **`test/acceptance/`** directories (e.g., `test/acceptance/`, `app/test/acceptance/`, `functions/test/acceptance/`, `engine/test/acceptance/`). Tag unit/widget tests that cover specific acceptance criteria with `// AC-<n>`.
- **Negative / Adversarial Assertions Required (`Opus`/`Fable` Tiers):** Every `/plan` `AC -> Test Matrix` must include at least one explicit **negative/adversarial test** per applicable invariant:
  - *Security / Rules:* Unauthorized or cross-tenant reads and writes return `PERMISSION_DENIED`.
  - *Mobile Backwards Compatibility:* Legacy Firestore document missing new optional fields deserializes cleanly.
  - *Concurrency / Idempotency:* Duplicate Cloud Function invocation or concurrent mutation produces a safe, consistent state.
  - *Offline / Error Path:* Cached state or graceful error UI renders without unhandled exceptions.
- **Red-Green Execution Order:** In the worktree, write and run the `test/acceptance/` tests **first (Red — confirming failure for the expected missing behavior)** before implementing production code (**Green**).
- **Anti-Reward-Hacking Rule:** Coding agents **must never** weaken assertions, delete test cases, or add `skip: true` (or `skip:` arguments) to existing `test/acceptance/`, `*rules*test*`, or `// AC-*` tests just to make CI green. `pre_review_gate.sh` enforces this mechanically (net test/assertion count diffs and full-file `skip:` scanning across protected tests).
- **Intentional Contract Changes:** If a product change legitimately modifies or relaxes an existing `AC-*`, update the matching `REQ-*`/`AC-*` in `specs/<capability>.md` in the **same PR** and explain the contract change clearly; `pre_review_gate.sh` flags it and the reviewer emits a `Contract Relaxation` inline highlight for human sign-off.

---

## 6. Organic Adoption Rule

Do **not** stop to backfill `specs/` or `test/acceptance/` across legacy untouched modules. Seed `specs/<capability>.md` and `test/acceptance/` **just-in-time** on the next feature or non-trivial domain change touched in each repository.
