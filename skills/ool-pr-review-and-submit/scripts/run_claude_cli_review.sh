#!/usr/bin/env bash
# run_claude_cli_review.sh
# Read-only PR code review runner using the local Claude Code CLI (`claude -p`)
# as a fallback when Antigravity's Claude baseline quota is low/exhausted.
set -euo pipefail

export PATH="${HOME}/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:${PATH}"

RAW_JSON_FILE=""
CLI_STDERR_FILE=""
OUTPUT_TMP=""
SESSION_TMP=""
cleanup() {
  [[ -n "${RAW_JSON_FILE:-}" ]] && rm -f "$RAW_JSON_FILE" || true
  [[ -n "${CLI_STDERR_FILE:-}" ]] && rm -f "$CLI_STDERR_FILE" || true
  [[ -n "${OUTPUT_TMP:-}" ]] && rm -f "$OUTPUT_TMP" || true
  [[ -n "${SESSION_TMP:-}" ]] && rm -f "$SESSION_TMP" || true
}
trap cleanup EXIT

usage() {
  cat <<EOF
Usage:
  $(basename "$0") --worktree <path> --output <path> [options]

Required:
  --worktree <path>     Path to the git worktree or checkout under review.
  --output <path>       Output path for the canonical review markdown
                        (e.g. /tmp/<task>-review.md). Must NOT be inside
                        the worktree or repository root.

Options:
  --mode <mode>         Execution mode: pr-review | plan-goldfish (default: pr-review).
                        In plan-goldfish mode, accepts '## Architect Goldfish Verdict:
                        READY FOR HUMAN REVIEW | REVISE PLAN FIRST'.
  --tier <tier>         Reviewer model tier: opus | sonnet | fable (also accepts
                        "Claude Opus 5.5 (High)", "Claude Sonnet 5.5 (High)",
                        or "Claude Fable 5.2"). Default: opus.
  --effort <level>      Claude effort level: low | medium | high | xhigh | max.
                        Default: high.
  --base <ref>          Base git ref to diff against (default: auto-detect
                        origin/main, then origin/master, else HEAD~1).
  --rubric <path>       Path to reviewer rubric markdown (default: auto-resolve
                        <worktree>/.agents/agents/pr_reviewer.md,
                        <repo-root>/.agents/agents/pr_reviewer.md, or global
                        ool-pr-reviewer.md).
  --brief <text>        Task brief & acceptance criteria (or blocker fix
                        summary when used with --resume). Also read from stdin
                        if omitted and stdin is non-interactive.
  --brief-file <path>   File containing the brief text.
  --plan-file <path>    Optional path to a /plan artifact (in plan-goldfish mode,
                        its parent directory is added via --add-dir so Claude
                        can read artifacts stored outside the repo root).
  --resume              Re-run review in the existing Claude CLI session saved
                        at <output-without-.md>.session.
  -h, --help            Show this help text and exit.
EOF
  exit 0
}

WORKTREE=""
OUTPUT=""
MODE="pr-review"
TIER="opus"
EFFORT="high"
BASE_REF=""
RUBRIC_PATH=""
BRIEF=""
BRIEF_FILE=""
PLAN_FILE=""
RESUME=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --worktree)
      [[ $# -ge 2 ]] || { echo "Error: --worktree requires a value." >&2; exit 1; }
      WORKTREE="$2"
      shift 2
      ;;
    --output)
      [[ $# -ge 2 ]] || { echo "Error: --output requires a value." >&2; exit 1; }
      OUTPUT="$2"
      shift 2
      ;;
    --mode)
      [[ $# -ge 2 ]] || { echo "Error: --mode requires a value." >&2; exit 1; }
      MODE="$2"
      shift 2
      ;;
    --tier)
      [[ $# -ge 2 ]] || { echo "Error: --tier requires a value." >&2; exit 1; }
      TIER="$2"
      shift 2
      ;;
    --effort)
      [[ $# -ge 2 ]] || { echo "Error: --effort requires a value." >&2; exit 1; }
      EFFORT="$2"
      shift 2
      ;;
    --base)
      [[ $# -ge 2 ]] || { echo "Error: --base requires a value." >&2; exit 1; }
      BASE_REF="$2"
      shift 2
      ;;
    --rubric)
      [[ $# -ge 2 ]] || { echo "Error: --rubric requires a value." >&2; exit 1; }
      RUBRIC_PATH="$2"
      shift 2
      ;;
    --brief)
      [[ $# -ge 2 ]] || { echo "Error: --brief requires a value." >&2; exit 1; }
      BRIEF="$2"
      shift 2
      ;;
    --brief-file)
      [[ $# -ge 2 ]] || { echo "Error: --brief-file requires a value." >&2; exit 1; }
      BRIEF_FILE="$2"
      shift 2
      ;;
    --plan-file)
      [[ $# -ge 2 ]] || { echo "Error: --plan-file requires a value." >&2; exit 1; }
      PLAN_FILE="$2"
      shift 2
      ;;
    --resume)
      RESUME=true
      shift
      ;;
    -h|--help)
      usage
      ;;
    *)
      echo "Error: Unknown argument: $1" >&2
      echo "Run $(basename "$0") --help for usage." >&2
      exit 1
      ;;
  esac
done

if [[ "$MODE" != "pr-review" && "$MODE" != "plan-goldfish" ]]; then
  echo "Error: --mode must be 'pr-review' or 'plan-goldfish' (got '$MODE')." >&2
  exit 1
fi

if [[ -z "$WORKTREE" ]]; then
  echo "Error: --worktree is required." >&2
  exit 1
fi
if [[ -z "$OUTPUT" ]]; then
  echo "Error: --output is required." >&2
  exit 1
fi
if [[ ! -d "$WORKTREE" ]]; then
  echo "Error: Worktree directory does not exist: $WORKTREE" >&2
  exit 1
fi

for cmd in claude jq python3 git; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "Error: Required command '${cmd}' not found on PATH." >&2
    exit 1
  fi
done

if ! claude auth status 2>/dev/null | python3 -c '
import json, sys
from datetime import datetime, timezone
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(1)
if d.get("loggedIn") is not True:
    sys.exit(1)
exp = d.get("loginExpiresAt")
if exp:
    try:
        dt = datetime.fromisoformat(str(exp).replace("Z", "+00:00"))
        if dt <= datetime.now(timezone.utc):
            sys.stderr.write(f"Error: Claude CLI login expired at {exp}. Run '\''claude auth login'\''.\n")
            sys.exit(1)
    except ValueError:
        pass
sys.exit(0)
'; then
  echo "Error: Claude CLI is not authenticated (or login expired). Run 'claude auth login' or check 'claude auth status'." >&2
  exit 1
fi

# Normalize reviewer tier case-insensitively
TIER_LOWER=$(printf '%s' "$TIER" | tr '[:upper:]' '[:lower:]')
case "$TIER_LOWER" in
  opus|"claude opus 5.5"|"claude opus 5.5 (high)"|"claude opus 5.5 (xhigh)"|claude-opus-5-5|claude-opus-5-5-high)
    CLI_MODEL="opus"
    ;;
  sonnet|"claude sonnet 5.5"|"claude sonnet 5.5 (high)"|"claude sonnet 5.5 (xhigh)"|claude-sonnet-5-5|claude-sonnet-5-5-high)
    CLI_MODEL="sonnet"
    ;;
  fable|"claude fable 5.2"|"claude fable 5.2 (high)"|"claude fable 5.2 (xhigh)"|claude-fable-5-2|claude-fable-5-2-high|claude-fable-5-2-xhigh)
    CLI_MODEL="fable"
    ;;
  *)
    echo "Error: Unsupported --tier '${TIER}'. Use 'opus', 'sonnet', or 'fable'." >&2
    exit 1
    ;;
esac

# Normalize effort level case-insensitively
EFFORT_LOWER=$(printf '%s' "$EFFORT" | tr '[:upper:]' '[:lower:]')
case "$EFFORT_LOWER" in
  low|medium|high|xhigh|max)
    EFFORT="$EFFORT_LOWER"
    ;;
  *)
    echo "Error: Unsupported --effort '${EFFORT}'. Use 'low', 'medium', 'high', 'xhigh', or 'max'." >&2
    exit 1
    ;;
esac

# Resolve canonical paths for worktree and repo root
WORKTREE_ABS=$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$WORKTREE")
if ! GIT_COMMON_DIR=$(git -C "$WORKTREE_ABS" rev-parse --path-format=absolute --git-common-dir 2>/dev/null); then
  echo "Error: '${WORKTREE_ABS}' is not inside a git repository." >&2
  exit 1
fi
REPO_ROOT=$(python3 -c 'import os,sys; print(os.path.realpath(os.path.dirname(sys.argv[1])))' "$GIT_COMMON_DIR")

# Enforce clean worktree hygiene: --output must NEVER reside inside WORKTREE_ABS or REPO_ROOT
if ! python3 - "$OUTPUT" "$WORKTREE_ABS" "$REPO_ROOT" <<'PY'
import os, sys

output_arg, worktree_abs, repo_root = sys.argv[1:4]
out_parent = os.path.realpath(os.path.dirname(os.path.abspath(output_arg)))
out_real = os.path.join(out_parent, os.path.basename(output_arg))

for protected_name, protected_dir in [("worktree", worktree_abs), ("repo root", repo_root)]:
    if out_real == protected_dir or out_real.startswith(protected_dir + os.sep):
        sys.stderr.write(
            f"Error: --output ({out_real}) must not be inside the {protected_name} ({protected_dir}). "
            "Use /tmp/<task>-review.md.\n"
        )
        sys.exit(1)
PY
then
  exit 1
fi

# Auto-detect base ref if not explicitly supplied
if [[ -z "$BASE_REF" ]]; then
  if git -C "$WORKTREE_ABS" rev-parse --verify --quiet refs/remotes/origin/main >/dev/null 2>&1; then
    BASE_REF="origin/main"
  elif git -C "$WORKTREE_ABS" rev-parse --verify --quiet refs/remotes/origin/master >/dev/null 2>&1; then
    BASE_REF="origin/master"
  else
    BASE_REF="HEAD~1"
  fi
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_ROOT="$(cd "${SCRIPT_DIR}/../../.." && pwd)"

# Resolve reviewer / goldfish rubric path relative to plugin root
if [[ -z "$RUBRIC_PATH" ]]; then
  if [[ "$MODE" == "plan-goldfish" ]]; then
    RUBRIC_PATH="${PLUGIN_ROOT}/agents/ool-architect-goldfish.md"
  elif [[ -f "${WORKTREE_ABS}/.agents/agents/pr_reviewer.md" ]]; then
    RUBRIC_PATH="${WORKTREE_ABS}/.agents/agents/pr_reviewer.md"
  elif [[ -f "${REPO_ROOT}/.agents/agents/pr_reviewer.md" ]]; then
    RUBRIC_PATH="${REPO_ROOT}/.agents/agents/pr_reviewer.md"
  else
    RUBRIC_PATH="${PLUGIN_ROOT}/agents/ool-pr-reviewer.md"
  fi
fi
if [[ ! -f "$RUBRIC_PATH" ]]; then
  echo "Error: Rubric file not found: $RUBRIC_PATH" >&2
  exit 1
fi

# Load brief from --brief-file, --brief, or stdin
if [[ -n "$BRIEF_FILE" ]]; then
  if [[ ! -f "$BRIEF_FILE" ]]; then
    echo "Error: Brief file not found: $BRIEF_FILE" >&2
    exit 1
  fi
  BRIEF=$(cat "$BRIEF_FILE")
elif [[ -z "$BRIEF" && ! -t 0 ]]; then
  BRIEF=$(cat)
fi

# Session file path alongside output markdown
if [[ "$OUTPUT" == *.md ]]; then
  SESSION_FILE="${OUTPUT%.md}.session"
else
  SESSION_FILE="${OUTPUT}.session"
fi

mkdir -p "$(dirname "$OUTPUT")"

# Build --add-dir arguments (include repo root for linked worktrees and --plan-file dir)
ADD_DIR_ARGS=(--add-dir "$WORKTREE_ABS")
if [[ "$REPO_ROOT" != "$WORKTREE_ABS" ]]; then
  ADD_DIR_ARGS+=(--add-dir "$REPO_ROOT")
fi
if [[ -n "$PLAN_FILE" ]]; then
  if [[ ! -f "$PLAN_FILE" ]]; then
    echo "Error: --plan-file not found: $PLAN_FILE" >&2
    exit 1
  fi
  PLAN_DIR="$(cd "$(dirname "$PLAN_FILE")" && pwd)"
  if [[ "$PLAN_DIR" != "$WORKTREE_ABS" && "$PLAN_DIR" != "$REPO_ROOT" ]]; then
    ADD_DIR_ARGS+=(--add-dir "$PLAN_DIR")
  fi
fi

# Prepare system prompt adapter (initial run) and user prompt
APPEND_SYSTEM_PROMPT=""
if [[ "$RESUME" == true ]]; then
  if [[ ! -f "$SESSION_FILE" ]]; then
    echo "Error: --resume requested, but session file not found: $SESSION_FILE" >&2
    exit 1
  fi
  SESSION_ID=$(tr -d '[:space:]' < "$SESSION_FILE")
  if [[ -z "$SESSION_ID" ]]; then
    echo "Error: Session file is empty: $SESSION_FILE" >&2
    exit 1
  fi

  RESOLUTION_NOTE="${BRIEF:-All reported blockers have been addressed.}"
  if [[ "$MODE" == "plan-goldfish" ]]; then
    FULL_PROMPT=$(cat <<EOF
Re-audit update for the Upstream Architect Goldfish pass:

${RESOLUTION_NOTE}

Re-read the updated plan artifact${PLAN_FILE:+ (${PLAN_FILE})}, specs, and any referenced repository files. Output **only** the updated Architect Goldfish report starting directly with \`## Architect Goldfish Verdict: READY FOR HUMAN REVIEW\` or \`## Architect Goldfish Verdict: REVISE PLAN FIRST\`. Do NOT edit files, do NOT write files in /tmp, and do NOT emit Swarm board messages.
EOF
)
  else
    FULL_PROMPT=$(cat <<EOF
Re-review update for the changes in this worktree against base branch \`${BASE_REF}\`:

${RESOLUTION_NOTE}

Please inspect \`git diff "${BASE_REF}"\`, \`git status --short\`, and any affected surrounding files/tests, verify all blockers and the 6 Review Pillars, and output ONLY the updated complete canonical review markdown report starting directly with \`## Review Verdict: APPROVE\` or \`## Review Verdict: REQUEST CHANGES\`. Do NOT edit files, do NOT write files in /tmp, and do NOT emit Swarm board messages.
EOF
)
  fi
  SESSION_ARGS=(--resume "$SESSION_ID")
else
  SESSION_ID=$(python3 -c 'import uuid; print(str(uuid.uuid4()))')

  RUBRIC_BODY=$(python3 - "$RUBRIC_PATH" <<'PY'
import re, sys

with open(sys.argv[1], "r", encoding="utf-8") as f:
    text = f.read()

# Strip leading YAML frontmatter if present
m = re.match(r'^---\s*\n.*?\n---\s*\n?', text, re.DOTALL)
if m:
    text = text[m.end():]
sys.stdout.write(text.lstrip())
PY
)

  APPEND_SYSTEM_PROMPT=$(cat <<EOF
${RUBRIC_BODY}

---

## Claude CLI Execution Adapter (Overrides Swarm Output Mechanics)
- You are running non-interactively via \`claude -p\` as a strictly read-only reviewer.
- Do NOT edit, stage, or modify repository files; do NOT spawn nested subagents or Task/Agent tools.
- Do NOT write any files to \`/tmp\` directly and do NOT emit Swarm \`@coordinator\` board messages.
$(if [[ "$MODE" == "plan-goldfish" ]]; then
  echo "- Return **ONLY** your complete Architect Goldfish report directly on stdout, starting on the very first line with \`## Architect Goldfish Verdict: READY FOR HUMAN REVIEW\` or \`## Architect Goldfish Verdict: REVISE PLAN FIRST\`."
else
  echo "- Return **ONLY** your complete canonical review markdown report directly on stdout, starting on the very first line with \`## Review Verdict: APPROVE\` or \`## Review Verdict: REQUEST CHANGES\`."
  echo "- Preserve any \`\`\`json:pr-comments ... \`\`\` fenced block intact inside \`### Human Review Highlights\` when flagging high-signal items for \`post_pr_review.sh\`."
fi)
EOF
)

  TASK_CONTEXT="${BRIEF:-Evaluate the full git diff against acceptance criteria, project rules, architecture, compilation/tests, generated code, and security.}"
  if [[ "$MODE" == "plan-goldfish" ]]; then
    FULL_PROMPT=$(cat <<EOF
Perform a cold-context Upstream Architect Goldfish audit against the repository files and plan/spec paths provided below.

- **Repository / Worktree:** ${WORKTREE_ABS}
- **Repository Root:** ${REPO_ROOT}
${PLAN_FILE:+- **Plan Artifact:** ${PLAN_FILE}}
- **Rubric:** ${RUBRIC_PATH}

### Target Plan / Spec & Context
${TASK_CONTEXT}

### Audit Instructions
1. Read ONLY the referenced specs, plan artifact, and live repository source files (zero prior chat assumptions).
2. Actively search for codebase reuse opportunities, YAGNI, security/concurrency/backwards-compat invariants, and negative AC-* coverage.
3. Output **only** the structured Architect Goldfish report starting directly with \`## Architect Goldfish Verdict: READY FOR HUMAN REVIEW\` or \`## Architect Goldfish Verdict: REVISE PLAN FIRST\`.
EOF
)
  else
    FULL_PROMPT=$(cat <<EOF
Review the changes in the active git worktree against the base ref.

- **Worktree:** ${WORKTREE_ABS}
- **Repository Root:** ${REPO_ROOT}
- **Base Branch:** ${BASE_REF}
- **Rubric:** ${RUBRIC_PATH}

### Task Context & Acceptance Criteria
${TASK_CONTEXT}

### Review Instructions
1. Inspect \`git status --short\` and \`git diff "${BASE_REF}"\` (plus surrounding context in modified files and relevant project rules/tests).
2. Run read-only verification checks (static analysis / tests) if needed to confirm Pillar 3.
3. Evaluate all 6 Review Pillars, write the PR Narrative & Key Implementation Walkthrough, and run the High-Signal Novelty Audit.
4. Output **only** the complete canonical review markdown report starting directly with \`## Review Verdict: APPROVE\` or \`## Review Verdict: REQUEST CHANGES\`.
EOF
)
  fi
  SESSION_ARGS=(--session-id "$SESSION_ID" --append-system-prompt "$APPEND_SYSTEM_PROMPT")
fi

# Strict allowlist of read-only git verbs (process already cd's into $WORKTREE_ABS) plus test/analyze commands.
# Under --permission-mode dontAsk, anything not listed here is denied by default, avoiding fragile substring
# git deny globs that would falsely block paths like firestore.rules ("restore") or app_config.dart ("config").
# Note: test runners (flutter/dart/npm/pytest/go/cargo) execute project code and should be reviewed as such.
ALLOWED_TOOLS="Read,Glob,Grep,WebSearch,Bash(git diff*),Bash(git status*),Bash(git log*),Bash(git show*),Bash(git ls-files*),Bash(git grep*),Bash(git rev-parse*),Bash(git merge-base*),Bash(git blame*),Bash(ls*),Bash(pwd),Bash(wc*),Bash(head*),Bash(tail*),Bash(cat *),Bash(stat *),Bash(find *),Bash(rg *),Bash(grep *),Bash(dart analyze*),Bash(dart test*),Bash(flutter analyze*),Bash(flutter test*),Bash(npm test*),Bash(npx tsc*),Bash(pnpm test*),Bash(yarn test*),Bash(cargo check*),Bash(cargo test*),Bash(go test*),Bash(pytest*)"
DISALLOWED_TOOLS="Edit,Write,NotebookEdit,Agent,Task,Bash(* --output*),Bash(git grep* -O*),Bash(* --open-files-in-pager*),Bash(find * -delete*),Bash(find * -exec*),Bash(rm *),Bash(mv *),Bash(cp *),Bash(chmod *),Bash(chown *)"

RAW_JSON_FILE=$(mktemp)
CLI_STDERR_FILE=$(mktemp)

set +e
(
  cd "$WORKTREE_ABS" && \
  printf '%s' "$FULL_PROMPT" | claude -p \
    "${SESSION_ARGS[@]}" \
    --model "$CLI_MODEL" \
    --effort "$EFFORT" \
    "${ADD_DIR_ARGS[@]}" \
    --tools "Read,Glob,Grep,Bash,WebSearch" \
    --permission-mode dontAsk \
    --permission-prompts none \
    --allowedTools "$ALLOWED_TOOLS" \
    --disallowedTools "$DISALLOWED_TOOLS" \
    --output-format json \
    >"$RAW_JSON_FILE" 2>"$CLI_STDERR_FILE"
)
CLI_EXIT=$?
set -e

if [[ $CLI_EXIT -ne 0 ]]; then
  echo "Error: claude CLI review exited with status ${CLI_EXIT}." >&2
  if [[ -s "$CLI_STDERR_FILE" ]]; then
    echo "--- claude stderr ---" >&2
    cat "$CLI_STDERR_FILE" >&2
  fi
  if [[ -s "$RAW_JSON_FILE" ]]; then
    echo "--- claude output ---" >&2
    head -c 2000 "$RAW_JSON_FILE" >&2
    echo >&2
  fi
  exit "$CLI_EXIT"
fi

OUTPUT_TMP=$(mktemp "$(dirname "$OUTPUT")/.claude-review-tmp.XXXXXX")
SESSION_TMP=$(mktemp "$(dirname "$SESSION_FILE")/.claude-session-tmp.XXXXXX")

if ! SUMMARY_OUTPUT=$(python3 - "$RAW_JSON_FILE" "$OUTPUT_TMP" "$SESSION_TMP" "$SESSION_ID" "$CLI_MODEL" "$EFFORT" "$MODE" <<'PY'
import json, re, sys

raw_json_path, out_tmp, session_tmp, fallback_sid, cli_model, effort, mode = sys.argv[1:8]

with open(raw_json_path, "r", encoding="utf-8") as f:
    raw_text = f.read().strip()

if not raw_text:
    sys.stderr.write("Error: claude CLI produced empty output.\n")
    sys.exit(1)

try:
    data = json.loads(raw_text)
except json.JSONDecodeError as exc:
    sys.stderr.write(f"Error: Failed to parse claude CLI JSON output: {exc}\nRaw preview:\n{raw_text[:1000]}\n")
    sys.exit(1)

if data.get("is_error"):
    sys.stderr.write(f"Error: claude CLI returned is_error=true: {data.get('result') or data}\n")
    sys.exit(1)

denials = data.get("permission_denials") or []
if denials:
    summary_items = []
    for d in denials:
        if isinstance(d, dict):
            tool_name = d.get("tool_name") or d.get("tool") or "unknown"
            tool_input = d.get("tool_input") or d.get("input") or ""
            summary_items.append(f"{tool_name}({json.dumps(tool_input)[:120]})")
        else:
            summary_items.append(str(d)[:120])
    sys.stderr.write(f"Warning: claude CLI logged {len(denials)} permission_denial(s): {'; '.join(summary_items)}\n")
    has_read_denial = any(
        isinstance(d, dict) and (d.get("tool_name") or d.get("tool")) == "Read"
        for d in denials
    )
    if mode == "plan-goldfish" and has_read_denial:
        sys.stderr.write("Error: Aborting plan-goldfish audit because a Read call was denied (pass --plan-file if the artifact lives outside the repo).\n")
        sys.exit(1)

result = (data.get("result") or "").strip()
if not result:
    sys.stderr.write("Error: claude CLI returned an empty 'result' field.\n")
    sys.exit(1)

# Strip any leading preamble before the canonical verdict header
if mode == "plan-goldfish":
    verdict_match = re.search(r'^##\s+Architect Goldfish Verdict:\s*(READY FOR HUMAN REVIEW|REVISE PLAN FIRST)\b', result, re.MULTILINE)
    expected_hdr = "'## Architect Goldfish Verdict: READY FOR HUMAN REVIEW' or '## Architect Goldfish Verdict: REVISE PLAN FIRST'"
else:
    verdict_match = re.search(r'^##\s+Review Verdict:\s*(APPROVE|REQUEST CHANGES)\b', result, re.MULTILINE)
    expected_hdr = "'## Review Verdict: APPROVE' or '## Review Verdict: REQUEST CHANGES'"
if not verdict_match:
    sys.stderr.write(
        f"Error: Output does not contain canonical {expected_hdr} header.\n"
        f"Raw result preview:\n{result[:1500]}\n"
    )
    sys.exit(1)

normalized = result[verdict_match.start():].rstrip() + "\n"
verdict = verdict_match.group(1)
session_id = (data.get("session_id") or fallback_sid).strip()

model_usage = data.get("modelUsage") or {}
used_models = ", ".join(model_usage.keys()) if model_usage else cli_model

with open(out_tmp, "w", encoding="utf-8") as f:
    f.write(normalized)

with open(session_tmp, "w", encoding="utf-8") as f:
    f.write(session_id + "\n")

print(f"Verdict: {verdict}")
print(f"Model: {used_models} (effort: {effort})")
print(f"Session: {session_id}")
PY
); then
  exit 1
fi

mv "$OUTPUT_TMP" "$OUTPUT"
OUTPUT_TMP=""
mv "$SESSION_TMP" "$SESSION_FILE"
SESSION_TMP=""

printf '%s\n' "$SUMMARY_OUTPUT"
echo "Report: ${OUTPUT}"
