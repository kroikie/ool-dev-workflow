#!/usr/bin/env bash
# post_pr_review.sh
# Helper utility to post review reports and high-signal inline human-review comments to a GitHub PR,
# and verify that target-branch protection enforces conversation resolution before auto-merge runs.
set -euo pipefail

PR_DIFF_FILE=""
RESPONSE_TMP=""
cleanup() {
  [[ -n "${PR_DIFF_FILE:-}" ]] && rm -f "$PR_DIFF_FILE" || true
  [[ -n "${RESPONSE_TMP:-}" ]] && rm -f "$RESPONSE_TMP" || true
}
trap cleanup EXIT

usage() {
  cat <<EOF
Usage:
  $(basename "$0") [--allow-unprotected-threads] [--require-human-thread] <pr-number> [review-file]
  $(basename "$0") --check-protection [branch]

Arguments:
  pr-number      GitHub pull request number (e.g. 95)
  review-file    Markdown or JSON file containing review checklist and comments.
                 If omitted or '-', reads from standard input.

Options:
  --allow-unprotected-threads
                 Exit 0 even if inline review threads were created on a base branch
                 without required_conversation_resolution enabled.
  --require-human-thread
                 Fail closed (exit 2 and disable auto-merge) if the review contains
                 zero valid inline highlight threads (use for Trigger #6 critical
                 same-family fallbacks or CONTRACT_RELAXATION_DETECTED PRs).
  --check-protection [branch]
                 Verify whether conversation resolution is enforced on [branch]
                 (defaults to the repository default branch) and exit 0 if enforced,
                 2 if not enforced.

Description:
  Posts a review to the pull request via GitHub REST API.
  If the review contains high-signal Human Review Highlights, this script extracts
  the line-level comments, snaps them cleanly onto the PR diff, and creates inline
  conversation threads on the PR.
  It then queries GitHub branch protection / repository rulesets for the PR's base
  branch. If open inline threads were created on a branch that does NOT enforce
  required_conversation_resolution=true, the script disables auto-merge (if active)
  and exits with code 2 so chained auto-merge commands do not proceed.
EOF
  exit 1
}

ALLOW_UNPROTECTED=false
REQUIRE_HUMAN_THREAD=false
CHECK_ONLY=false
CHECK_BRANCH=""
POSITIONAL=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --allow-unprotected-threads)
      ALLOW_UNPROTECTED=true
      shift
      ;;
    --require-human-thread)
      REQUIRE_HUMAN_THREAD=true
      shift
      ;;
    --check-protection)
      CHECK_ONLY=true
      if [[ $# -gt 1 && "${2:0:1}" != "-" ]]; then
        CHECK_BRANCH="$2"
        shift 2
      else
        shift
      fi
      ;;
    -h|--help)
      usage
      ;;
    --)
      shift
      while [[ $# -gt 0 ]]; do
        POSITIONAL+=("$1")
        shift
      done
      ;;
    -*)
      echo "Error: Unknown option: $1" >&2
      usage
      ;;
    *)
      POSITIONAL+=("$1")
      shift
      ;;
  esac
done

for cmd in jq python3; do
  if ! command -v "$cmd" &>/dev/null; then
    echo "Error: ${cmd} is required but not installed." >&2
    exit 1
  fi
done

# Verify gh CLI is installed or git credential token is available
USE_GH=false
TOKEN=""
if command -v gh &>/dev/null; then
  USE_GH=true
else
  TOKEN=$(printf "protocol=https\nhost=github.com\n\n" | git credential fill 2>/dev/null | awk -F= '/^password=/{print $2}')
  if [[ -z "$TOKEN" ]]; then
    echo "Error: Neither gh (GitHub CLI) is installed nor could GitHub token be retrieved via git credential fill." >&2
    exit 1
  fi
fi

# Resolve repository slug (e.g. owner/repo)
REPO_SLUG=""
if [[ "$USE_GH" == true ]]; then
  REPO_SLUG=$(gh repo view --json owner,name -q '.owner.login + "/" + .name' 2>/dev/null || echo "")
fi
if [[ -z "$REPO_SLUG" ]]; then
  REPO_SLUG=$(git config --get remote.origin.url 2>/dev/null | sed -E 's#^(ssh://git@github\.com/|git@github\.com:|https://github\.com/)##; s#\.git$##' || echo "")
fi
if [[ -z "$REPO_SLUG" ]]; then
  echo "Error: Could not resolve GitHub repository slug from current directory." >&2
  exit 1
fi

api_get() {
  local endpoint="$1"
  if [[ "$USE_GH" == true ]]; then
    gh api -H "Accept: application/vnd.github+json" "$endpoint" 2>&1
  else
    local body_file status_code
    body_file=$(mktemp)
    status_code=$(curl -sS -w "%{http_code}" -o "$body_file" \
      --config - \
      "https://api.github.com${endpoint}" <<CURLCFG
header = "Authorization: token ${TOKEN}"
header = "Accept: application/vnd.github+json"
CURLCFG
    )
    cat "$body_file"
    rm -f "$body_file"
    [[ "$status_code" =~ ^20[0-9]$ ]]
  fi
}

CONV_CHECK_DETAIL=""
check_conversation_resolution() {
  local slug="$1"
  local branch="$2"
  local prot_out=""
  local rules_out=""
  CONV_CHECK_DETAIL=""

  # 1. Check classic branch protection
  if prot_out=$(api_get "/repos/${slug}/branches/${branch}/protection"); then
    local enabled
    enabled=$(printf '%s' "$prot_out" | jq -r '.required_conversation_resolution.enabled // false' 2>/dev/null || echo "false")
    if [[ "$enabled" == "true" ]]; then
      CONV_CHECK_DETAIL="classic branch protection"
      return 0
    fi
    CONV_CHECK_DETAIL="required_conversation_resolution=false in classic branch protection"
  else
    if printf '%s' "$prot_out" | grep -qi "Upgrade to GitHub Pro"; then
      CONV_CHECK_DETAIL="GitHub Free private organization repo (branch protection unavailable; HTTP 403)"
    elif printf '%s' "$prot_out" | grep -qiE "(404|Branch not protected)"; then
      CONV_CHECK_DETAIL="branch '${branch}' is unprotected (HTTP 404)"
    else
      CONV_CHECK_DETAIL="unable to query branch protection (${prot_out//$'\n'/ })"
    fi
  fi

  # 2. Check repository rulesets targeting this branch
  if rules_out=$(api_get "/repos/${slug}/rules/branches/${branch}"); then
    local has_rule
    has_rule=$(printf '%s' "$rules_out" | jq -r 'if type == "array" then any(.[]; .type == "required_review_thread_resolution") else false end' 2>/dev/null || echo "false")
    if [[ "$has_rule" == "true" ]]; then
      CONV_CHECK_DETAIL="branch ruleset (required_review_thread_resolution)"
      return 0
    fi
  fi

  return 1
}

if [[ "$CHECK_ONLY" == true ]]; then
  if [[ -z "$CHECK_BRANCH" ]]; then
    if repo_meta=$(api_get "/repos/${REPO_SLUG}"); then
      CHECK_BRANCH=$(printf '%s' "$repo_meta" | jq -r '.default_branch // empty' 2>/dev/null || echo "")
    fi
    if [[ -z "$CHECK_BRANCH" ]]; then
      CHECK_BRANCH=$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##' || echo "master")
    fi
  fi
  if check_conversation_resolution "$REPO_SLUG" "$CHECK_BRANCH"; then
    echo "==> Verified: '${CHECK_BRANCH}' on ${REPO_SLUG} enforces required_conversation_resolution=true (${CONV_CHECK_DETAIL})."
    exit 0
  else
    echo "==> WARNING: '${CHECK_BRANCH}' on ${REPO_SLUG} does NOT enforce conversation resolution (${CONV_CHECK_DETAIL})." >&2
    exit 2
  fi
fi

if [[ ${#POSITIONAL[@]} -lt 1 ]]; then
  usage
fi

PR_ARG="${POSITIONAL[0]}"
REVIEW_INPUT="${POSITIONAL[1]:--}"

# Extract numeric PR number if URL or string passed
PR_NUM=$(echo "$PR_ARG" | grep -oE '[0-9]+$' || echo "$PR_ARG")

if [[ -z "$PR_NUM" ]]; then
  echo "Error: Invalid PR number: $PR_ARG" >&2
  exit 1
fi

# Read review content
if [[ "$REVIEW_INPUT" == "-" ]]; then
  REVIEW_CONTENT=$(cat)
else
  if [[ ! -f "$REVIEW_INPUT" ]]; then
    echo "Error: Review file not found: $REVIEW_INPUT" >&2
    exit 1
  fi
  REVIEW_CONTENT=$(cat "$REVIEW_INPUT")
fi

if [[ -z "${REVIEW_CONTENT// /}" ]]; then
  echo "Error: Review content is empty." >&2
  exit 1
fi

# Fetch PR latest commit SHA (headRefOid) and base branch (baseRefName)
echo "==> Resolving PR #${PR_NUM} metadata in ${REPO_SLUG}..."
HEAD_SHA=""
BASE_REF=""
if [[ "$USE_GH" == true ]]; then
  PR_META=$(gh pr view "$PR_NUM" --repo "$REPO_SLUG" --json headRefOid,baseRefName 2>/dev/null || echo "")
  if [[ -n "$PR_META" ]]; then
    HEAD_SHA=$(printf '%s' "$PR_META" | jq -r '.headRefOid // empty' 2>/dev/null || true)
    BASE_REF=$(printf '%s' "$PR_META" | jq -r '.baseRefName // empty' 2>/dev/null || true)
  fi
else
  PR_META=$(api_get "/repos/${REPO_SLUG}/pulls/${PR_NUM}" || echo "")
  if [[ -n "$PR_META" ]]; then
    HEAD_SHA=$(printf '%s' "$PR_META" | jq -r '.head.sha // empty' 2>/dev/null || true)
    BASE_REF=$(printf '%s' "$PR_META" | jq -r '.base.ref // empty' 2>/dev/null || true)
  fi
fi

if [[ -z "$HEAD_SHA" ]]; then
  HEAD_SHA=$(git rev-parse HEAD 2>/dev/null || echo "")
fi
if [[ -z "$BASE_REF" ]]; then
  BASE_REF=$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##' || echo "master")
fi

if [[ -z "$HEAD_SHA" ]]; then
  echo "Error: Could not determine HEAD commit SHA for PR #${PR_NUM}." >&2
  exit 1
fi

# Fetch PR unified diff for line validation and snapping
PR_DIFF_FILE=$(mktemp)
if [[ "$USE_GH" == true ]]; then
  gh pr diff "$PR_NUM" --repo "$REPO_SLUG" >"$PR_DIFF_FILE" 2>/dev/null || true
else
  curl -sS --config - "https://api.github.com/repos/${REPO_SLUG}/pulls/${PR_NUM}" >"$PR_DIFF_FILE" 2>/dev/null <<CURLCFG || true
header = "Authorization: token ${TOKEN}"
header = "Accept: application/vnd.github.v3.diff"
CURLCFG
fi

# Parse review content and extract inline comments using python3
PARSER_SCRIPT=$(cat << 'EOF'
import sys, json, re

raw_input = sys.stdin.read()
head_sha = sys.argv[1]
diff_file = sys.argv[2] if len(sys.argv) > 2 else ""

# Build mapping of valid right-side lines from PR unified diff
valid_right_lines = {}
if diff_file:
    try:
        with open(diff_file, "r", encoding="utf-8", errors="replace") as f:
            current_file = None
            curr_right = None
            for line in f:
                if line.startswith("diff --git"):
                    current_file = None
                    curr_right = None
                elif line.startswith("+++ b/"):
                    current_file = line[6:].strip()
                    if current_file not in valid_right_lines:
                        valid_right_lines[current_file] = set()
                    curr_right = None
                elif line.startswith("@@ ") and current_file:
                    m = re.search(r'@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@', line)
                    if m:
                        curr_right = int(m.group(1))
                elif current_file and curr_right is not None:
                    if line.startswith('+') and not line.startswith('+++'):
                        valid_right_lines[current_file].add(curr_right)
                        curr_right += 1
                    elif line.startswith(' '):
                        valid_right_lines[current_file].add(curr_right)
                        curr_right += 1
                    elif line.startswith('-') and not line.startswith('---'):
                        pass
    except Exception:
        pass

def process_comment(c):
    path = str(c["path"]).strip()
    line = int(c["line"])
    side = str(c.get("side", "RIGHT")).upper()
    body = str(c["body"])

    if valid_right_lines:
        if path in valid_right_lines and line in valid_right_lines[path]:
            pass
        elif path in valid_right_lines and len(valid_right_lines[path]) > 0:
            snapped_line = min(valid_right_lines[path], key=lambda x: abs(x - line))
            body = f"*(Anchored to nearest diff line L{snapped_line}; original reference: `{path}:L{line}`)*\n\n" + body
            line = snapped_line
        else:
            eligible_files = [p for p, lines in valid_right_lines.items() if len(lines) > 0]
            if eligible_files:
                first_path = eligible_files[0]
                snapped_line = min(valid_right_lines[first_path])
                body = f"*(Anchored to `{first_path}:L{snapped_line}`; original reference: `{path}:L{line}`)*\n\n" + body
                path = first_path
                line = snapped_line

    return {
        "path": path,
        "line": line,
        "side": side,
        "body": body
    }

# Try parsing as pure JSON review payload first
try:
    data = json.loads(raw_input, strict=False)
    if isinstance(data, dict) and ("body" in data or "comments" in data):
        body = data.get("body", "")
        comments = data.get("comments", [])
        clean_comments = [
            process_comment(c) for c in comments
            if isinstance(c, dict) and "path" in c and "line" in c and "body" in c
        ]
        payload = {
            "commit_id": head_sha,
            "body": body,
            "event": "COMMENT"
        }
        if clean_comments:
            payload["comments"] = clean_comments
        print(json.dumps(payload))
        sys.exit(0)
except Exception:
    pass

# Raw input is markdown. Search for embedded ```json:pr-comments or ```json block.
# Fail CLOSED (exit 1) if a json:pr-comments block is present but malformed or yields 0 valid comments.
comments = []
pr_comments_fence = re.search(r'```json:pr-comments\s*\n(.*?)\n```', raw_input, re.DOTALL)
if pr_comments_fence:
    try:
        parsed = json.loads(pr_comments_fence.group(1), strict=False)
    except Exception as exc:
        sys.stderr.write(f"Error: Malformed json:pr-comments block in review report: {exc}\n")
        sys.exit(1)
    if not isinstance(parsed, dict) or not isinstance(parsed.get("comments"), list):
        sys.stderr.write("Error: json:pr-comments block must be an object containing a 'comments' list.\n")
        sys.exit(1)
    for c in parsed.get("comments", []):
        if isinstance(c, dict) and "path" in c and "line" in c and "body" in c:
            comments.append(process_comment(c))
    if not comments:
        sys.stderr.write("Error: json:pr-comments block was present but contained zero valid {path, line, body} comments.\n")
        sys.exit(1)
else:
    json_match = re.search(r'```json\s*\n(\{.*?\})\s*\n```', raw_input, re.DOTALL)
    if json_match:
        try:
            parsed = json.loads(json_match.group(1), strict=False)
            if isinstance(parsed, dict) and isinstance(parsed.get("comments"), list):
                for c in parsed.get("comments", []):
                    if isinstance(c, dict) and "path" in c and "line" in c and "body" in c:
                        comments.append(process_comment(c))
        except Exception:
            pass

payload = {
    "commit_id": head_sha,
    "body": raw_input,
    "event": "COMMENT"
}
if comments:
    payload["comments"] = comments

print(json.dumps(payload))
EOF
)

REVIEW_PAYLOAD=$(printf '%s' "$REVIEW_CONTENT" | python3 -c "$PARSER_SCRIPT" "$HEAD_SHA" "$PR_DIFF_FILE")
rm -f "$PR_DIFF_FILE"
PR_DIFF_FILE=""

COMMENT_COUNT=$(printf '%s' "$REVIEW_PAYLOAD" | jq 'if .comments then (.comments | length) else 0 end')

echo "==> Submitting review to PR #${PR_NUM}..."
if [[ "$COMMENT_COUNT" -gt 0 ]]; then
  echo "    Found ${COMMENT_COUNT} high-signal inline comment(s) requiring human review."
fi

# Submit review via GitHub REST API
RESPONSE_TMP=$(mktemp)
if [[ "$USE_GH" == true ]]; then
  HTTP_STATUS=$(printf '%s' "$REVIEW_PAYLOAD" | gh api \
    --method POST \
    -H "Accept: application/vnd.github+json" \
    "/repos/${REPO_SLUG}/pulls/${PR_NUM}/reviews" \
    --input - >"$RESPONSE_TMP" 2>&1 && echo "200" || echo "FAILED")
else
  HTTP_CODE=$(curl -s -w "%{http_code}" -o "$RESPONSE_TMP" \
    -X POST \
    --config - \
    "https://api.github.com/repos/${REPO_SLUG}/pulls/${PR_NUM}/reviews" \
    --data-binary "$REVIEW_PAYLOAD" <<CURLCFG
header = "Authorization: token ${TOKEN}"
header = "Accept: application/vnd.github+json"
header = "Content-Type: application/json"
CURLCFG
  )
  if [[ "$HTTP_CODE" =~ ^20[0-9]$ ]]; then
    HTTP_STATUS="200"
  else
    HTTP_STATUS="FAILED"
  fi
fi

if [[ "$HTTP_STATUS" != "200" ]]; then
  ERROR_OUTPUT=$(cat "$RESPONSE_TMP")
  rm -f "$RESPONSE_TMP"
  RESPONSE_TMP=""
  echo "Error: Failed to post review to PR #${PR_NUM}:" >&2
  echo "$ERROR_OUTPUT" >&2
  exit 1
fi

REVIEW_ID=$(jq -r '.id // empty' "$RESPONSE_TMP" 2>/dev/null || echo "")
rm -f "$RESPONSE_TMP"
RESPONSE_TMP=""

# Verify that inline threads were actually created on GitHub (scoped to this review id)
if [[ "$COMMENT_COUNT" -gt 0 ]]; then
  if [[ -n "$REVIEW_ID" ]]; then
    if [[ "$USE_GH" == true ]]; then
      ACTUAL_INLINE_COUNT=$(gh api --paginate "/repos/${REPO_SLUG}/pulls/${PR_NUM}/reviews/${REVIEW_ID}/comments" --jq 'length' 2>/dev/null | awk '{s+=$1} END {print s+0}')
    else
      ACTUAL_INLINE_COUNT=$(curl -s --config - "https://api.github.com/repos/${REPO_SLUG}/pulls/${PR_NUM}/reviews/${REVIEW_ID}/comments?per_page=100" <<CURLCFG | jq 'length' 2>/dev/null || echo "0"
header = "Authorization: token ${TOKEN}"
header = "Accept: application/vnd.github+json"
CURLCFG
      )
    fi
  else
    if [[ "$USE_GH" == true ]]; then
      ACTUAL_INLINE_COUNT=$(gh api --paginate "/repos/${REPO_SLUG}/pulls/${PR_NUM}/comments" --jq 'length' 2>/dev/null | awk '{s+=$1} END {print s+0}')
    else
      ACTUAL_INLINE_COUNT=$(curl -s --config - "https://api.github.com/repos/${REPO_SLUG}/pulls/${PR_NUM}/comments?per_page=100" <<CURLCFG | jq 'length' 2>/dev/null || echo "0"
header = "Authorization: token ${TOKEN}"
header = "Accept: application/vnd.github+json"
CURLCFG
      )
    fi
  fi
  if [[ "$ACTUAL_INLINE_COUNT" -lt "$COMMENT_COUNT" ]]; then
    echo "Error: Expected at least ${COMMENT_COUNT} inline review comment(s) on PR #${PR_NUM}, but found ${ACTUAL_INLINE_COUNT}." >&2
    exit 1
  fi
fi

echo "==> Review posted successfully to PR #${PR_NUM}!"
if [[ "$COMMENT_COUNT" -gt 0 ]]; then
  if check_conversation_resolution "$REPO_SLUG" "$BASE_REF"; then
    echo ""
    echo "======================================================================"
    echo "⚠️  HIGH-SIGNAL HUMAN REVIEW REQUIRED (${COMMENT_COUNT} open conversation thread(s))"
    echo "======================================================================"
    echo "Verified: '${BASE_REF}' on ${REPO_SLUG} enforces required_conversation_resolution=true"
    echo "          (${CONV_CHECK_DETAIL})."
    echo "Auto-merge will remain paused until each thread is inspected and"
    echo "resolved by a developer on GitHub:"
    echo "https://github.com/${REPO_SLUG}/pull/${PR_NUM}/files"
    echo "======================================================================"
  else
    if [[ "$USE_GH" == true ]]; then
      gh pr merge "$PR_NUM" --repo "$REPO_SLUG" --disable-auto >/dev/null 2>&1 || true
    fi
    echo ""
    echo "======================================================================"
    echo "🛑 AUTO-MERGE BLOCKED (${COMMENT_COUNT} open conversation thread(s))"
    echo "======================================================================"
    echo "Branch '${BASE_REF}' on ${REPO_SLUG} does NOT enforce conversation resolution:"
    echo "  Reason: ${CONV_CHECK_DETAIL}"
    echo "Enabling 'gh pr merge --auto' would merge this PR before the inline"
    echo "threads below are resolved. Review and resolve threads manually before merging:"
    echo "https://github.com/${REPO_SLUG}/pull/${PR_NUM}/files"
    echo "======================================================================"
    if [[ "$ALLOW_UNPROTECTED" == true ]]; then
      echo "(--allow-unprotected-threads passed; exiting 0)"
      exit 0
    fi
    exit 2
  fi
else
  IS_REQUEST_CHANGES=false
  if printf '%s' "$REVIEW_CONTENT" | grep -qE '^##[[:space:]]+Review Verdict:[[:space:]]*REQUEST CHANGES\b'; then
    IS_REQUEST_CHANGES=true
  fi
  HAS_UNFENCED_HIGHLIGHTS=false
  if printf '%s' "$REVIEW_CONTENT" | python3 -c '
import re, sys
txt = sys.stdin.read()
m = re.search(r"^###\s+Human Review Highlights\s*\n(.*?)(?=^##|\Z)", txt, re.MULTILINE | re.DOTALL)
if m:
    sec = re.sub(r"<!--.*?-->", "", m.group(1), flags=re.DOTALL).strip()
    if sec and not re.match(r"^None\b", sec, re.IGNORECASE):
        sys.exit(0)
sys.exit(1)
'; then
    HAS_UNFENCED_HIGHLIGHTS=true
  fi

  if [[ "$REQUIRE_HUMAN_THREAD" == true || "$IS_REQUEST_CHANGES" == true || "$HAS_UNFENCED_HIGHLIGHTS" == true ]]; then
    if [[ "$USE_GH" == true ]]; then
      gh pr merge "$PR_NUM" --repo "$REPO_SLUG" --disable-auto >/dev/null 2>&1 || true
    fi
    echo ""
    echo "======================================================================"
    echo "🛑 AUTO-MERGE BLOCKED (human review gate enforced)"
    echo "======================================================================"
    [[ "$REQUIRE_HUMAN_THREAD" == true ]] && echo "  Reason: --require-human-thread was set, but 0 inline threads were emitted."
    [[ "$IS_REQUEST_CHANGES" == true ]] && echo "  Reason: Review verdict is REQUEST CHANGES."
    [[ "$HAS_UNFENCED_HIGHLIGHTS" == true ]] && echo "  Reason: Human Review Highlights section is populated without a json:pr-comments fence."
    echo "Leave PR open for manual inspection before merging:"
    echo "https://github.com/${REPO_SLUG}/pull/${PR_NUM}"
    echo "======================================================================"
    exit 2
  fi
  echo "==> No blocking human review highlights detected."
  echo "    Auto-merge will proceed once CI status checks pass."
fi
