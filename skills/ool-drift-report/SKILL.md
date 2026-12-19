---
name: ool-drift-report
description: >-
  On-demand read-only audit comparing living `specs/*.md` files against live
  source code and `test/acceptance/` (or `// AC-*` tests). Reports only
  discrepancies with dual citations, classification, priority, and recommended
  action, writing the report to `/tmp/<repo>-YYYY-MM-DD-drift-report.md`.
---

# Spec-to-Code Drift Report (`ool-drift-report`)

Run this skill periodically (e.g., monthly) or before major milestones to catch silent drift between living specifications (`specs/*.md`), implementation code, and acceptance tests.

## Boundaries

- **Strictly Read-Only on Repository Files:** Never edit specs, code, or tests while generating a drift report. Write the report exclusively to `/tmp/<repo>-YYYY-MM-DD-drift-report.md` so the git checkout stays clean.
- **Discrepancies Only:** Do **not** summarize what matches or pad the report with praise. If every requirement and acceptance criterion matches code and tests, emit `No drift detected.` for that spec.

## Procedure

1. **Discover Living Specs:**
   - Locate `<repo>/specs/*.md`.
   - If `specs/` does not exist or contains no `.md` files, stop cleanly and report that no living specs exist yet in the repository.
2. **Audit Each Spec Against Code & Tests:**
   - For each `specs/<capability>.md`, list every `REQ-*`, `AC-*`, and security/schema invariant.
   - Locate implementing code and covering tests (`test/acceptance/`, `*/test/acceptance/`, or `// AC-*` tagged unit/widget/rules tests) using `rg` / `git grep` / `read_file`.
   - Record **only** discrepancies.
3. **Require Strict Dual Citations for Every Finding:**
   - **Spec evidence:** `specs/<capability>.md` + section/`REQ-*`/`AC-*` ID + short quote.
   - **Code/test evidence:** `path/to/file.ext:L<n>` (or the exact search pattern that returned zero matches).
   - Drop any claim that lacks both citations.
4. **Classify, Prioritize & Recommend One Action:**
   - **Classification:**
     - `Missing implementation`: required by the spec, absent in live code.
     - `Missing acceptance test`: implemented in code, but no `test/acceptance/` or `// AC-*` test covers the `AC-*`.
     - `Intentional deviation`: code differs on purpose — must cite the commit, PR, issue, or code comment documenting why.
     - `Unexplained deviation`: code differs from spec with no documented rationale.
   - **Priority:**
     - `High`: silent production/security/data bug, or a developer trusting the spec would build broken code.
     - `Medium`: missing acceptance test for an important invariant, or stale behavioral detail.
     - `Low`: minor naming or wording drift.
   - **Recommended Action:** `Code change` | `Add test` | `Spec correction` | `Accept deviation`.
     *(Never recommend `Code change` for a documented `Intentional deviation`.)*
5. **Write Report & Present Summary:**
   - Write the full report sorted `High` -> `Medium` -> `Low` to `/tmp/<repo>-YYYY-MM-DD-drift-report.md`.
   - Reply concisely in chat with the report path (clickable `file://` link) and a compact summary table (`Priority`, `Spec / ID`, `Category`, `Action`).

## Output Template (`/tmp/<repo>-YYYY-MM-DD-drift-report.md`)

```markdown
# Drift Report — <repo> (<YYYY-MM-DD>)

- **Specs audited:** <count>
- **Discrepancies found:** <total> (High: <h>, Medium: <m>, Low: <l>)

## Findings

### 1. [High | Medium | Low] <Category> — `specs/<capability>.md` (`REQ-X` / `AC-Y`)
- **Spec:** `specs/<capability>.md:L<n>` — "<short quote>"
- **Code / Test Evidence:** `path/to/file.dart:L<n>` (or search `<pattern>` -> 0 matches)
- **Why it matters:** <1 sentence>
- **Recommended Action:** `Code change` | `Add test` | `Spec correction` | `Accept deviation`
```
