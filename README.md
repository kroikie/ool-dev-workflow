# OOL Dev Workflow (`ool-dev-workflow`)

Opinionated "dim factory" workflow plugin built for our Antigravity + Flutter/Firebase projects. MIT-licensed if you want to fork or borrow ideas for your own setup—not maintained as a general-purpose framework.

See [**`SDLC.md`**](./SDLC.md) for the human-readable lifecycle guide (why "Dim" beats "Dark", sizing cheat sheet, validation stack, and Mermaid flowchart).

---

## Install & Update

```bash
# Recommended (makes future updates a single git pull):
git clone https://github.com/kroikie/ool-dev-workflow ~/.gemini/config/plugins/ool-dev-workflow

# Alternative via Antigravity CLI:
agy plugin install https://github.com/kroikie/ool-dev-workflow

# Update later (git clone installs):
git -C ~/.gemini/config/plugins/ool-dev-workflow pull
# (If installed via `agy plugin install`, re-run `agy plugin install` to update.)
```

> **Migrating from an existing `~/.gemini/config/AGENTS.md`?** Remove legacy Dim Factory / model-role blocks from `~/.gemini/config/AGENTS.md` (keeping only machine-personal overrides) so Antigravity does not inject conflicting duplicate rule blocks alongside `rules/AGENTS.md`.

---

## Included Customizations (`v1.4.1`)

| Type | Path | Purpose |
| :--- | :--- | :--- |
| **Rules** | [`rules/AGENTS.md`](./rules/AGENTS.md) | Portable Dim Factory protocols (model roles, 3-step review cascade, `/plan` persistence, SDD/Goldfish/Red-Green guardrails, worktree isolation). Loaded automatically when enabled. |
| **Manual** | [`SDLC.md`](./SDLC.md) | Human-first SDLC overview for onboarding collaborators (and as a live reference). |
| **Models** | [`models.json`](./models.json) | Canonical `v3.2` model role mapping (`Orchestrator (Neon)` + `Gemini Helium`, 2-Agent Goldfish, Path A/B/C reviewers). |
| **Agent** | [`agents/ool-architect-goldfish.md`](./agents/ool-architect-goldfish.md) | Cold-context Upstream Architect Goldfish: YAGNI, codebase reuse, security/concurrency/backwards-compat invariants, negative `AC-*` coverage. |
| **Agent** | [`agents/ool-executor-goldfish.md`](./agents/ool-executor-goldfish.md) | Cold-context Upstream Executor Goldfish (`Gemini Helium (XHigh)`): Cold Paraphrase-first, literal path/symbol check, verification coverage. |
| **Agent** | [`agents/ool-pr-reviewer.md`](./agents/ool-pr-reviewer.md) | Cold 6-Pillar PR reviewer with anti-sycophancy/citation standards, `pre_review_gate.sh` checks, and Trigger #6 (critical-tier same-family fallback gate). |
| **Skill** | [`skills/ool-spec-driven/SKILL.md`](./skills/ool-spec-driven/SKILL.md) | Hybrid Living `specs/<capability>.md`, 2-Agent Tiered Upstream Goldfish gate (parallel routine / sequential high-stakes), Firebase Emulator Digital Twin, Flutter UI artifacts, and Red-Green negative-first `test/acceptance/`. |
| **Skill** | [`skills/ool-drift-report/SKILL.md`](./skills/ool-drift-report/SKILL.md) | On-demand read-only drift audit comparing `specs/*.md` against live code and acceptance tests. |
| **Skill** | [`skills/ool-pr-review-and-submit/SKILL.md`](./skills/ool-pr-review-and-submit/SKILL.md) | Runs `pre_review_gate.sh`, executes the 3-step PR review cascade, opens a rich PR, publishes inline threads via `post_pr_review.sh`, gates auto-merge, and cleans up the worktree. |
| **Script** | [`scripts/pre_review_gate.sh`](./skills/ool-pr-review-and-submit/scripts/pre_review_gate.sh) | Zero-token deterministic validation harness (scratch hygiene, conflict markers, Anti-Reward-Hacking, new dependencies, codegen/index sync, emulator log proof). |
| **Script** | [`scripts/run_claude_cli_review.sh`](./skills/ool-pr-review-and-submit/scripts/run_claude_cli_review.sh) | Read-only `claude -p` wrapper (`--mode pr-review\|plan-goldfish`, `--tier opus\|sonnet\|fable`, `--effort high\|xhigh`, `--plan-file`, `--resume`). |
| **Script** | [`scripts/post_pr_review.sh`](./skills/ool-pr-review-and-submit/scripts/post_pr_review.sh) | Posts PR review reports + inline `json:pr-comments` threads and exits `2` if open threads exist on an unprotected base branch. |

---

## Upstream Goldfish & Downstream Review Cascade

### Upstream `/plan` Check (2-Agent Tiered Split)
| Plan Tier | Topology | `ool-architect-goldfish` | `ool-executor-goldfish` |
| :--- | :--- | :--- | :--- |
| **Small fix (`Sonnet`)** | *Skip* | *Skip* | *Skip* |
| **Routine feature (`Opus`)** | **Parallel** *(re-run Executor on structural changes)* | `Gemini Carbon (High)` | `Gemini Helium (XHigh)` |
| **High-stakes / Multi-milestone / `Fable`** | **Sequential** *(Architect → revise → Executor)* | `Claude Opus 5.5 (High)` (Swarm/CLI; fallback `Gemini Carbon (High)`) | `Gemini Helium (XHigh)` |

### Downstream PR Review (3-Step Cascade)
Antigravity shares one baseline quota pool across `Claude Sonnet 5.5` and `Claude Opus 5.5`. When `quota_remaining <= 5%`, reviews never spill onto Google AI credits:

| Tier | Path A: Swarm (`> 5%`) | Path B: Local `claude` CLI (`<= 5%` if installed) | Path C: Collaborator Fallback (`<= 5%`, no CLI) |
| :--- | :--- | :--- | :--- |
| **Small / Localized** | `Claude Sonnet 5.5 (High)` | `claude -p --model sonnet --effort high` | `Gemini Carbon (High)` *(alt: `Gemini Neon (High)`)* |
| **Feature / Architecture** | `Claude Opus 5.5 (High)` | `claude -p --model opus --effort high` | `Gemini Carbon (High)` *(fallback: `Gemini Neon (XHigh)` / `pro`)* |
| **Critical Escalation (Opt-In)** | `Claude Opus 5.5 (High)` *(if no CLI)* | `claude -p --model fable --effort high` | `Gemini Carbon (High)` + mandatory Trigger #6 human thread |

## License

[MIT](./LICENSE)
