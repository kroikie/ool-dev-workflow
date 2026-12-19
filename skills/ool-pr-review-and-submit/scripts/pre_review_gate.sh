#!/usr/bin/env bash
# pre_review_gate.sh
# Deterministic, zero-token, strictly read-only pre-review validation harness
# executed before invoking any LLM PR reviewer.
#
# Exit codes:
#   0  Clean pass (zero blockers, zero warnings).
#   1  Hard blocker(s) found — fix before launching an LLM reviewer.
#   2  Passed hard checks with structured warning flag(s) to forward verbatim
#      into the reviewer brief.
set -euo pipefail

usage() {
  cat <<EOF
Usage:
  $(basename "$0") --worktree <path> [--base <ref>] [--emulator-log <path>] [--json]

Options:
  --worktree <path>     Path to the git worktree or checkout under audit (required).
  --base <ref>          Base git ref to diff against (default: origin/main, origin/master, else HEAD~1).
  --emulator-log <path> Optional path to a fresh, non-empty Firebase Emulator test log proving emulator verification ran.
  --json                Emit structured JSON instead of Markdown summary.
  -h, --help            Show this help text and exit.

Exit codes:
  0  Clean pass.
  1  Hard blocker(s) detected (scratch hygiene, whitespace/conflict markers, or unapproved acceptance/rules/AC-* test weakening).
  2  No hard blockers, but structured warning flag(s) detected (forward to reviewer brief).
EOF
  exit 0
}

WORKTREE=""
BASE_REF=""
EMULATOR_LOG=""
JSON_OUT=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --worktree)
      [[ $# -ge 2 ]] || { echo "Error: --worktree requires a path" >&2; exit 1; }
      WORKTREE="$2"
      shift 2
      ;;
    --base)
      [[ $# -ge 2 ]] || { echo "Error: --base requires a git ref" >&2; exit 1; }
      BASE_REF="$2"
      shift 2
      ;;
    --emulator-log)
      [[ $# -ge 2 ]] || { echo "Error: --emulator-log requires a file path" >&2; exit 1; }
      EMULATOR_LOG="$2"
      shift 2
      ;;
    --json)
      JSON_OUT=1
      shift
      ;;
    -h|--help)
      usage
      ;;
    *)
      echo "Error: Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

if [[ -z "$WORKTREE" ]]; then
  echo "Error: --worktree is required." >&2
  exit 1
fi

if [[ ! -d "$WORKTREE" ]]; then
  echo "Error: Worktree directory does not exist: $WORKTREE" >&2
  exit 1
fi

python3 - "$WORKTREE" "$BASE_REF" "$EMULATOR_LOG" "$JSON_OUT" <<'PYEOF'
import json
import posixpath
import re
import subprocess
import sys
from pathlib import Path

worktree = Path(sys.argv[1]).resolve()
base_ref = sys.argv[2].strip()
emulator_log = sys.argv[3].strip()
json_out = sys.argv[4] == "1"


def git(*args):
    return subprocess.run(
        ["git", "-C", str(worktree), *args],
        capture_output=True,
        text=True,
    )


def die_usage(msg):
    print(f"Error: {msg}", file=sys.stderr)
    sys.exit(1)


if git("rev-parse", "--is-inside-work-tree").returncode != 0:
    die_usage(f"Not a git worktree: {worktree}")

base_arg = sys.argv[2].strip()
if base_arg:
    if git("rev-parse", "--verify", "--quiet", base_arg).returncode != 0:
        die_usage(f"Base ref does not exist: {base_arg}")
    base_ref = base_arg
else:
    base_ref = ""
    for candidate in ("origin/main", "origin/master"):
        if git("rev-parse", "--verify", "--quiet", candidate).returncode == 0:
            base_ref = candidate
            break
    if not base_ref:
        if git("rev-parse", "--verify", "--quiet", "HEAD~1").returncode == 0:
            base_ref = "HEAD~1"
        else:
            die_usage("Could not auto-detect base ref (pass --base explicitly).")

# Resolve merge-base against HEAD so upstream advances after branching never cause
# false-positive "deleted" acceptance tests. Fall back to base_ref for empty-tree / root diffs.
merge_base_ref = base_ref
mb_proc = git("merge-base", base_ref, "HEAD")
if mb_proc.returncode == 0 and mb_proc.stdout.strip():
    merge_base_ref = mb_proc.stdout.strip()

blockers = []
warnings = []


def add_blocker(code, message, details=None):
    blockers.append({"code": code, "message": message, "details": details or []})


def add_warning(code, message, details=None):
    warnings.append({"code": code, "message": message, "details": details or []})


# Collect tracked diff entries (NUL-delimited to handle quoted/non-ASCII paths) and untracked files
name_status_proc = git("diff", "-z", "--name-status", "--find-renames", merge_base_ref)
diff_entries = []
tokens = name_status_proc.stdout.split("\0")
ti = 0
while ti < len(tokens):
    status = tokens[ti]
    ti += 1
    if not status:
        continue
    if status.startswith(("R", "C")):
        if ti + 1 < len(tokens):
            old_p = tokens[ti]
            new_p = tokens[ti + 1]
            ti += 2
            diff_entries.append((status[0], new_p, old_p))
    else:
        if ti < len(tokens):
            p = tokens[ti]
            ti += 1
            diff_entries.append((status[0], p, None))

untracked_std = [
    ln for ln in git("ls-files", "--others", "--exclude-standard").stdout.splitlines() if ln.strip()
]
# Also inspect ignored untracked files for scratch hygiene (skip heavy/irrelevant build dirs)
untracked_all = [
    ln for ln in git("ls-files", "--others").stdout.splitlines()
    if ln.strip() and not re.search(r"(^|/)(node_modules|build|\.dart_tool|\.git|__pycache__)/", ln)
]

touched_tracked_set = {p for _, p, _ in diff_entries}
touched_all_nonignored = set(touched_tracked_set) | set(untracked_std)

# Restrict specs/ companion check strictly to tracked A/M/R entries (never untracked or deleted)
has_specs_diff = any(
    status in ("A", "M", "R") and re.search(r"(^|/)specs/.*\.md$", path)
    for status, path, _ in diff_entries
)

# 1. Hard Blocker: Worktree Scratch Hygiene (untracked incl. gitignored OR diff-added/modified)
scratch_re = re.compile(r"(-review\.md|-pr\.md|-review\.session)$")
scratch_hits = []
for status, path, _ in diff_entries:
    if status in ("A", "M", "C", "R") and scratch_re.search(path):
        scratch_hits.append(f"{status}: {path}")
for path in untracked_all:
    if scratch_re.search(path):
        scratch_hits.append(f"untracked: {path}")
if scratch_hits:
    add_blocker(
        "WORKTREE_SCRATCH_HYGIENE",
        "Temporary review/PR scratch files found in worktree (move to /tmp/).",
        sorted(set(scratch_hits)),
    )

# 2. Hard Blocker: Diff Whitespace & Conflict Markers
diff_check_proc = git("diff", "--check", merge_base_ref)
whitespace_lines = [
    ln.strip() for ln in (diff_check_proc.stdout + "\n" + diff_check_proc.stderr).splitlines() if ln.strip()
]

full_diff_proc = git("diff", "--unified=10", merge_base_ref)
conflict_hits = []

file_hunks = {}
current_file = None
current_hunk = None
for line in full_diff_proc.stdout.splitlines():
    if line.startswith("diff --git "):
        current_file = None
        current_hunk = None
    elif line.startswith("+++ b/"):
        current_file = line[6:]
        file_hunks.setdefault(current_file, [])
    elif line.startswith("@@ ") and current_file is not None:
        current_hunk = []
        file_hunks[current_file].append(current_hunk)
    elif current_hunk is not None:
        current_hunk.append(line)

for path, hunks in file_hunks.items():
    for hunk in hunks:
        has_start_or_end = any(
            ln.startswith("+") and not ln.startswith("+++") and re.match(r"^\+(<{7}|>{7})(\s|$)", ln)
            for ln in hunk
        )
        for ln in hunk:
            if not ln.startswith("+") or ln.startswith("+++"):
                continue
            if re.match(r"^\+(<{7}|>{7})(\s|$)", ln):
                conflict_hits.append(f"{path}: {ln[1:].strip()}")
            elif has_start_or_end and re.match(r"^\+={7}(\s|$)", ln):
                conflict_hits.append(f"{path}: {ln[1:].strip()}")

if whitespace_lines or conflict_hits:
    details = []
    if conflict_hits:
        details.extend([f"conflict marker: {h}" for h in conflict_hits])
    if whitespace_lines:
        details.extend([f"diff --check: {w}" for w in whitespace_lines[:20]])
    add_blocker(
        "DIFF_WHITESPACE_OR_CONFLICTS",
        "Diff whitespace errors or unresolved git conflict markers detected.",
        details,
    )

# 3. Mechanical Anti-Reward-Hacking Guard (net test/assertion counts + full-file AC-* skip scan)
protected_path_re = re.compile(
    r"(^|/)test/acceptance/|(^|/)[^/]*rules[^/]*\.(test|spec)\.(ts|tsx|js|jsx|mjs)$|(^|/)[^/]*_rules_test\.dart$"
)
ac_tag_re = re.compile(r"(//|#)\s*AC-\d+")
test_decl_re = re.compile(r"\b(test|testWidgets|it|group)\s*\(")
assertion_re = re.compile(
    r"\b(expect|expectLater|assertFails|assertSucceeds|assert\.\w+|assertThrows\w*|self\.assert\w+)\s*\(|\bassert\s+(?!true\b|false\b)"
)
skip_code_re = re.compile(
    r"(\bskip\s*:\s*(true|'[^']*'|\"[^\"]*\")|\b(?:test|it|describe|group|testWidgets)\s*\.\s*skip\s*\(|\bxit\s*\(|\bxtest\s*\()"
)
code_ext_re = re.compile(r"\.(dart|ts|tsx|js|jsx|mjs|py)$")


def strip_comments(line):
    stripped = line.lstrip()
    if stripped.startswith(("//", "/*", "*", "#")):
        return ""
    return line


def count_in_code(text, regex):
    return sum(len(regex.findall(strip_comments(ln))) for ln in text.splitlines())


def extract_ac_skip_hits(text):
    """Associate trailing skip arguments (even >10 lines later) with preceding // AC-* blocks."""
    lines = text.splitlines()
    hits = set()
    active_ac = None
    brace_depth = 0
    started_block = False
    for idx, raw in enumerate(lines, start=1):
        m_ac = ac_tag_re.search(raw)
        if m_ac:
            active_ac = m_ac.group(0).strip()
            brace_depth = 0
            started_block = False
        code = strip_comments(raw)
        if active_ac and code:
            if skip_code_re.search(code):
                hits.add(f"{active_ac}: {code.strip()[:100]}")
            opens = code.count("{")
            closes = code.count("}")
            if opens > 0:
                started_block = True
            brace_depth += opens - closes
            if started_block and brace_depth <= 0 and ";" in code:
                active_ac = None
                started_block = False
    return hits


test_relaxations = []

for status, path, old_path in diff_entries:
    if status == "D":
        if protected_path_re.search(path):
            test_relaxations.append(f"deleted protected test file: {path}")
        elif code_ext_re.search(path):
            old_proc = git("show", f"{merge_base_ref}:{path}")
            if old_proc.returncode == 0 and ac_tag_re.search(old_proc.stdout):
                test_relaxations.append(f"deleted AC-tagged test file: {path}")
    elif status == "R" and old_path:
        if protected_path_re.search(old_path) and not protected_path_re.search(path):
            test_relaxations.append(f"moved out of protected test path: {old_path} -> {path}")
        elif code_ext_re.search(old_path) and not code_ext_re.search(path):
            old_proc = git("show", f"{merge_base_ref}:{old_path}")
            if old_proc.returncode == 0 and ac_tag_re.search(old_proc.stdout):
                test_relaxations.append(f"renamed AC-tagged test file to non-code path: {old_path} -> {path}")
        elif code_ext_re.search(path):
            old_proc = git("show", f"{merge_base_ref}:{old_path}")
            work_file = worktree / path
            if old_proc.returncode == 0 and work_file.is_file():
                old_text = old_proc.stdout
                new_text = work_file.read_text(encoding="utf-8", errors="ignore")
                is_protected = bool(protected_path_re.search(path))
                has_ac = bool(ac_tag_re.search(old_text) or ac_tag_re.search(new_text))
                if is_protected or has_ac:
                    if count_in_code(new_text, test_decl_re) < count_in_code(old_text, test_decl_re):
                        test_relaxations.append(
                            f"net test declaration count dropped in {path}: {count_in_code(old_text, test_decl_re)} -> {count_in_code(new_text, test_decl_re)}"
                        )
                    if count_in_code(new_text, assertion_re) < count_in_code(old_text, assertion_re):
                        test_relaxations.append(
                            f"net assertion count dropped in {path}: {count_in_code(old_text, assertion_re)} -> {count_in_code(new_text, assertion_re)}"
                        )
                    if is_protected:
                        old_skips = sum(1 for ln in old_text.splitlines() if skip_code_re.search(strip_comments(ln)))
                        new_skips = sum(1 for ln in new_text.splitlines() if skip_code_re.search(strip_comments(ln)))
                        if new_skips > old_skips:
                            test_relaxations.append(
                                f"skip marker count increased in {path}: {old_skips} -> {new_skips}"
                            )
                    else:
                        new_ac_skips = extract_ac_skip_hits(new_text) - extract_ac_skip_hits(old_text)
                        for hit in sorted(new_ac_skips):
                            test_relaxations.append(f"added skip on AC-tagged test in {path}: {hit}")
    elif status == "M" and code_ext_re.search(path):
        old_proc = git("show", f"{merge_base_ref}:{path}")
        if old_proc.returncode != 0:
            continue
        work_file = worktree / path
        if not work_file.is_file():
            continue
        old_text = old_proc.stdout
        new_text = work_file.read_text(encoding="utf-8", errors="ignore")
        is_protected = bool(protected_path_re.search(path))
        has_ac = bool(ac_tag_re.search(old_text) or ac_tag_re.search(new_text))
        if not is_protected and not has_ac:
            continue

        # Net test declaration and assertion count comparison (benign title renames pass!)
        old_tests = count_in_code(old_text, test_decl_re)
        new_tests = count_in_code(new_text, test_decl_re)
        if new_tests < old_tests:
            test_relaxations.append(
                f"net test declaration count dropped in {path}: {old_tests} -> {new_tests}"
            )

        old_asserts = count_in_code(old_text, assertion_re)
        new_asserts = count_in_code(new_text, assertion_re)
        if new_asserts < old_asserts:
            test_relaxations.append(
                f"net assertion count dropped in {path}: {old_asserts} -> {new_asserts}"
            )

        # Full-file skip detection (catches trailing skip: true even on >10-line Flutter closures)
        if is_protected:
            old_skips = sum(1 for ln in old_text.splitlines() if skip_code_re.search(strip_comments(ln)))
            new_skips = sum(1 for ln in new_text.splitlines() if skip_code_re.search(strip_comments(ln)))
            if new_skips > old_skips:
                test_relaxations.append(
                    f"skip marker count increased in {path}: {old_skips} -> {new_skips}"
                )
        else:
            new_ac_skips = extract_ac_skip_hits(new_text) - extract_ac_skip_hits(old_text)
            for hit in sorted(new_ac_skips):
                test_relaxations.append(f"added skip on AC-tagged test in {path}: {hit}")

test_relaxations = sorted(set(test_relaxations))
if test_relaxations:
    if has_specs_diff:
        add_warning(
            "CONTRACT_RELAXATION_DETECTED",
            "Protected acceptance/rules/AC-* tests were weakened, deleted, or skipped alongside a tracked specs/ update — reviewer must emit a Contract Relaxation inline highlight (and verify spec-to-test pairing).",
            test_relaxations,
        )
    else:
        add_blocker(
            "ANTI_REWARD_HACKING",
            "Protected acceptance/rules/AC-* tests were weakened, deleted, or skipped WITHOUT a tracked specs/ update in the same diff.",
            test_relaxations,
        )

# 4. Warning: Newly Added Dependencies & Source Swaps (pubspec.yaml / package.json)
def parse_pubspec_entries(text):
    entries = {}
    in_section = None
    dep_indent = None
    current_pkg = None
    for raw in text.splitlines():
        if not raw.strip() or raw.lstrip().startswith("#"):
            continue
        indent = len(raw) - len(raw.lstrip(" "))
        stripped = raw.strip()
        if indent == 0:
            m_sec = re.match(r"^(dependencies|dev_dependencies|dependency_overrides)\s*:", stripped)
            in_section = m_sec.group(1) if m_sec else None
            dep_indent = None
            current_pkg = None
            continue
        if not in_section:
            continue
        if dep_indent is None or indent <= dep_indent:
            m_pkg = re.match(r"^([A-Za-z0-9_]+)\s*:(.*)$", stripped)
            if m_pkg:
                dep_indent = indent
                current_pkg = (in_section, m_pkg.group(1))
                entries[current_pkg] = m_pkg.group(2).strip()
        elif current_pkg is not None:
            entries[current_pkg] += " " + stripped
    return entries


def parse_package_json_entries(text):
    try:
        data = json.loads(text)
    except Exception:
        return {}
    entries = {}
    for key in ("dependencies", "devDependencies", "peerDependencies", "optionalDependencies"):
        section = data.get(key)
        if isinstance(section, dict):
            for pkg, val in section.items():
                entries[(key, pkg)] = str(val)
    return entries


dep_flags = []
candidate_files = sorted(touched_all_nonignored)
deleted_set = {p for s, p, _ in diff_entries if s == "D"}

for path in candidate_files:
    if path in deleted_set:
        continue
    basename = posixpath.basename(path)
    if basename not in ("pubspec.yaml", "package.json"):
        continue
    work_file = worktree / path
    if not work_file.is_file():
        continue
    new_text = work_file.read_text(encoding="utf-8", errors="ignore")
    old_proc = git("show", f"{merge_base_ref}:{path}")
    old_text = old_proc.stdout if old_proc.returncode == 0 else ""
    if basename == "pubspec.yaml":
        old_map = parse_pubspec_entries(old_text)
        new_map = parse_pubspec_entries(new_text)
        source_swap_re = re.compile(r"\b(git|path|hosted)\s*:")
    else:
        old_map = parse_package_json_entries(old_text)
        new_map = parse_package_json_entries(new_text)
        source_swap_re = re.compile(r"^(git\+|https?://|file:|github:|ssh://)")
    for key, val in sorted(new_map.items()):
        section, pkg = key
        if key not in old_map:
            dep_flags.append(f"{path} [{section}]: {pkg}")
        elif source_swap_re.search(val) and not source_swap_re.search(old_map[key]):
            dep_flags.append(f"{path} [{section}]: {pkg} (source changed to {val[:80]})")

if dep_flags:
    add_warning(
        "NEW_DEPENDENCIES_ADDED",
        "New package dependencies, overrides, or non-registry source swaps detected — verify every package exists, is reputable, and is explicitly intended.",
        dep_flags,
    )

# 5. Warning: Codegen, functions.yaml & firestore.indexes.json attention
codegen_notes = []

for path in candidate_files:
    if path in deleted_set or not path.endswith(".dart") or path.endswith(".mapper.dart"):
        continue
    work_file = worktree / path
    if not work_file.is_file():
        continue
    content = work_file.read_text(encoding="utf-8", errors="ignore")
    if "@MappableClass" in content:
        companion = path[:-5] + ".mapper.dart"
        if companion not in touched_all_nonignored and (
            (worktree / companion).exists()
            or git("cat-file", "-e", f"{merge_base_ref}:{companion}").returncode == 0
        ):
            codegen_notes.append(
                f"{path}: contains @MappableClass, but companion {companion} was not updated."
            )

backend_pkg_roots = set()
for path in candidate_files:
    if path in deleted_set:
        continue
    m = re.match(r"^((?:[^/]+/)*(?:engine|functions))/(.+)$", path)
    if m and m.group(2).endswith((".dart", ".ts", ".js", ".mjs")) and "/test/" not in f"/{m.group(2)}":
        backend_pkg_roots.add(m.group(1))
for pkg_root in sorted(backend_pkg_roots):
    yaml_path = f"{pkg_root}/functions.yaml"
    if (worktree / yaml_path).exists() and yaml_path not in touched_all_nonignored:
        codegen_notes.append(
            f"{pkg_root}/ changed, but {yaml_path} was not updated."
        )

# Parse firebase.json once for custom firestore.indexes path and emulator config
firebase_json = worktree / "firebase.json"
fb_data = {}
if firebase_json.is_file():
    try:
        fb_data = json.loads(firebase_json.read_text(encoding="utf-8", errors="ignore"))
    except Exception:
        fb_data = {}

indexes_candidates = []
fs_cfg = fb_data.get("firestore")
if isinstance(fs_cfg, dict) and isinstance(fs_cfg.get("indexes"), str):
    indexes_candidates.append(fs_cfg["indexes"])
elif isinstance(fs_cfg, list):
    for item in fs_cfg:
        if isinstance(item, dict) and isinstance(item.get("indexes"), str):
            indexes_candidates.append(item["indexes"])
if "firestore.indexes.json" not in indexes_candidates:
    indexes_candidates.append("firestore.indexes.json")
existing_indexes = [p for p in indexes_candidates if (worktree / p).exists()]

if existing_indexes and not any(idx in touched_all_nonignored for idx in existing_indexes):
    compound_hits = []
    for path, hunks in file_hunks.items():
        if not path.endswith((".dart", ".ts", ".js", ".py")):
            continue
        added_text = "\n".join(
            ln[1:] for hunk in hunks for ln in hunk if ln.startswith("+") and not ln.startswith("+++")
        )
        where_count = len(re.findall(r"\.where\s*\(", added_text))
        has_order_by = bool(re.search(r"\.orderBy\s*\(", added_text))
        if (where_count >= 1 and has_order_by) or where_count >= 2:
            compound_hits.append(path)
    for path in untracked_std:
        if not path.endswith((".dart", ".ts", ".js", ".py")):
            continue
        wf = worktree / path
        if wf.is_file():
            txt = wf.read_text(encoding="utf-8", errors="ignore")
            where_count = len(re.findall(r"\.where\s*\(", txt))
            has_order_by = bool(re.search(r"\.orderBy\s*\(", txt))
            if (where_count >= 1 and has_order_by) or where_count >= 2:
                compound_hits.append(path)
    if compound_hits:
        codegen_notes.append(
            f"Possible compound Firestore query added in {', '.join(sorted(set(compound_hits)))}, "
            f"but {', '.join(existing_indexes)} was not updated."
        )

if codegen_notes:
    add_warning(
        "CODEGEN_OR_INDEX_ATTENTION",
        "Codegen, function manifest, or Firestore index file may need syncing.",
        codegen_notes,
    )

# 6. Warning: Emulator proof missing or stale/failed when rules or backend code changed
has_emulators = isinstance(fb_data.get("emulators"), dict) and bool(fb_data.get("emulators"))

rules_or_backend_changed = []
for path in candidate_files:
    if path in deleted_set:
        continue
    if re.search(r"(^|/)(firestore|storage)\.rules$", path):
        rules_or_backend_changed.append(path)
    elif re.match(r"^(?:[^/]+/)*(?:engine|functions)/", path) and path.endswith((".dart", ".ts", ".js", ".mjs")) and "/test/" not in f"/{path}":
        rules_or_backend_changed.append(path)

if rules_or_backend_changed and has_emulators:
    log_reason = None
    if not emulator_log:
        log_reason = "no --emulator-log was supplied"
    else:
        log_path = Path(emulator_log)
        if not log_path.is_file() or log_path.stat().st_size == 0:
            log_reason = f"--emulator-log is missing or empty ({emulator_log})"
        else:
            newest_mtime = max(
                ((worktree / p).stat().st_mtime for p in rules_or_backend_changed if (worktree / p).is_file()),
                default=0,
            )
            if log_path.stat().st_mtime < newest_mtime:
                log_reason = f"--emulator-log ({emulator_log}) is older than modified rules/backend files (stale log)"
            else:
                log_text = log_path.read_text(encoding="utf-8", errors="ignore")
                if re.search(r"(Error:\s+Could not start|emulators:\s+Error|Script exited unsuccessfully|\bFAIL\b)", log_text):
                    log_reason = f"--emulator-log ({emulator_log}) contains error/failure markers"
    if log_reason:
        add_warning(
            "EMULATOR_PROOF_MISSING",
            f"Rules or Cloud Functions changed in a repo with firebase.json emulators ({log_reason}).",
            sorted(set(rules_or_backend_changed)),
        )

if blockers:
    exit_code = 1
    status_label = "BLOCKED"
elif warnings:
    exit_code = 2
    status_label = "PASS_WITH_FLAGS"
else:
    exit_code = 0
    status_label = "CLEAN"

base_display = base_ref if merge_base_ref == base_ref else f"{base_ref} (merge-base {merge_base_ref[:7]})"
if json_out:
    print(
        json.dumps(
            {
                "status": status_label,
                "exit_code": exit_code,
                "worktree": str(worktree),
                "base": base_ref,
                "merge_base": merge_base_ref,
                "blockers": blockers,
                "warnings": warnings,
            },
            indent=2,
        )
    )
else:
    print(f"## Deterministic Pre-Review Gate: {status_label} (exit {exit_code})")
    print(f"- **Worktree:** `{worktree}`")
    print(f"- **Base:** `{base_display}`")
    if blockers:
        print("\n### Blockers (fix before LLM review)")
        for b in blockers:
            print(f"- **`{b['code']}`**: {b['message']}")
            for d in b["details"]:
                print(f"  - `{d}`")
    if warnings:
        print("\n### Structured Warning Flags (forward verbatim to reviewer brief)")
        for w in warnings:
            print(f"- **`{w['code']}`**: {w['message']}")
            for d in w["details"]:
                print(f"  - `{d}`")
    if not blockers and not warnings:
        print("- All deterministic checks passed with zero warnings.")

sys.exit(exit_code)
PYEOF
