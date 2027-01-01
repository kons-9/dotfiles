#!/usr/bin/env bash
# ai-review-snapshot.sh - Record a multi-repo Git Shadow Snapshot compatible with ai-review.nvim.
# Uses the exact ref format:
#   refs/worktree/ai-review/snapshots/<id>
#   refs/worktree/ai-review/latest -> refs/worktree/ai-review/snapshots/<id>
# Never mutates the user's real git index, HEAD, or `git status`.

set -euo pipefail

LABEL=""
WORKSPACE_FILE=""
REPOS=()

usage() {
  cat <<'EOF'
Usage: ai-review-snapshot.sh [options] [repo_dir ...]

Options:
  -m, --label <text>         Snapshot label / commit message
  -w, --workspace <file>     Parse repo paths from a *.code-workspace file
  -h, --help                 Show this help message

If neither --workspace nor repo directories are provided, snapshots the
current working directory's git repository.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -m|--label)
      [[ $# -ge 2 ]] || { echo "error: --label requires an argument" >&2; exit 1; }
      LABEL="$2"
      shift 2
      ;;
    -w|--workspace)
      [[ $# -ge 2 ]] || { echo "error: --workspace requires an argument" >&2; exit 1; }
      WORKSPACE_FILE="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      while [[ $# -gt 0 ]]; do
        REPOS+=("$1")
        shift
      done
      ;;
    -*)
      echo "error: unknown option: $1" >&2
      exit 1
      ;;
    *)
      REPOS+=("$1")
      shift
      ;;
  esac
done

parse_workspace_folders() {
  local ws_file="$1"
  local ws_dir ws_file_native
  ws_dir="$(cd "$(dirname "$ws_file")" && (pwd -W 2>/dev/null || pwd))"
  ws_file_native="$(cygpath -m "$ws_file" 2>/dev/null || printf '%s' "$ws_file")"

  if command -v node >/dev/null 2>&1; then
    node -e '
      const fs = require("fs");
      const path = require("path");
      let raw = fs.readFileSync(process.argv[1], "utf8").replace(/^\uFEFF/, "");
      raw = raw.replace(/"(?:\\.|[^"\\])*"|\/\*[\s\S]*?\*\/|\/\/[^\r\n]*/g, (m) =>
        m[0] === "\"" ? m : ""
      );
      raw = raw.replace(/"(?:\\.|[^"\\])*"|,\s*([}\]])/g, (m, close) =>
        m[0] === "\"" ? m : close
      );
      const data = JSON.parse(raw);
      for (const f of (data.folders || [])) {
        if (f && typeof f.path === "string" && f.path.length > 0) {
          console.log(path.resolve(process.argv[2], f.path));
        }
      }
    ' "$ws_file_native" "$ws_dir"
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c '
import json, os, re, sys
raw = open(sys.argv[1], "r", encoding="utf-8-sig").read()
if raw.startswith("\ufeff"):
    raw = raw[1:]
raw = re.sub(
    r"\x22(?:\\.|[^\x22\\])*\x22|/\*[\s\S]*?\*/|//[^\r\n]*",
    lambda m: m.group(0) if m.group(0).startswith("\"") else "",
    raw,
)
raw = re.sub(
    r"\x22(?:\\.|[^\x22\\])*\x22|,\s*([}\]])",
    lambda m: m.group(0) if m.group(0).startswith("\"") else m.group(1),
    raw,
)
data = json.loads(raw)
for f in data.get("folders", []):
    p = f.get("path") if isinstance(f, dict) else None
    if p:
        print(os.path.normpath(os.path.join(sys.argv[2], p)))
' "$ws_file_native" "$ws_dir"
  else
    echo "error: --workspace requires node or python3 to parse JSON" >&2
    exit 1
  fi
}

if [[ -n "$WORKSPACE_FILE" ]]; then
  [[ -f "$WORKSPACE_FILE" ]] || { echo "error: workspace file not found: $WORKSPACE_FILE" >&2; exit 1; }
  while IFS= read -r folder; do
    folder="${folder%$'\r'}"
    [[ -n "$folder" ]] && REPOS+=("$folder")
  done < <(parse_workspace_folders "$WORKSPACE_FILE")
fi

if [[ ${#REPOS[@]} -eq 0 ]]; then
  if top="$(git rev-parse --show-toplevel 2>/dev/null)"; then
    top="${top%$'\r'}"
    REPOS+=("$top")
  else
    echo "error: not inside a git repository and no repo paths provided" >&2
    exit 1
  fi
fi

generate_hex4() {
  if [[ -r /dev/urandom ]] && command -v od >/dev/null 2>&1; then
    od -An -N2 -tx1 /dev/urandom | tr -d ' \t\r\n'
  else
    printf '%04x' $(( (RANDOM ^ $$) & 65535 ))
  fi
}

ID="$(date +%Y%m%d-%H%M%S)-$(generate_hex4)"
if [[ -z "$LABEL" ]]; then
  LABEL="snapshot $ID"
fi

REF="refs/worktree/ai-review/snapshots/$ID"
LATEST_REF="refs/worktree/ai-review/latest"

TEMP_INDEXES=()

cleanup_temp_indexes() {
  if [[ ${#TEMP_INDEXES[@]} -gt 0 ]]; then
    local idx
    for idx in "${TEMP_INDEXES[@]}"; do
      [[ -n "$idx" ]] && rm -f "$idx" "${idx}.lock"
    done
  fi
}
trap cleanup_temp_indexes EXIT

snapshot_repo() {
  local dir="$1"
  local repo_root git_dir real_index temp_index tree_oid commit_oid

  repo_root="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || return 0
  repo_root="${repo_root%$'\r'}"
  git_dir="$(git -C "$repo_root" rev-parse --absolute-git-dir)"
  git_dir="${git_dir%$'\r'}"
  real_index="$git_dir/index"
  temp_index="$git_dir/ai-review-index-$$-${RANDOM:-0}"
  TEMP_INDEXES+=("$temp_index")

  rm -f "$temp_index" "${temp_index}.lock"
  if [[ -f "$real_index" ]]; then
    cp "$real_index" "$temp_index"
  fi

  GIT_INDEX_FILE="$temp_index" git -C "$repo_root" add --all --ignore-errors .
  tree_oid="$(GIT_INDEX_FILE="$temp_index" git -C "$repo_root" write-tree)"
  tree_oid="${tree_oid%$'\r'}"
  rm -f "$temp_index" "${temp_index}.lock"

  commit_oid="$(
    GIT_AUTHOR_NAME="ai-review" \
    GIT_AUTHOR_EMAIL="ai-review@local" \
    GIT_COMMITTER_NAME="ai-review" \
    GIT_COMMITTER_EMAIL="ai-review@local" \
    git -C "$repo_root" commit-tree "$tree_oid" -m "$LABEL"
  )"
  commit_oid="${commit_oid%$'\r'}"

  git -C "$repo_root" update-ref "$REF" "$commit_oid"
  git -C "$repo_root" symbolic-ref "$LATEST_REF" "$REF" || git -C "$repo_root" update-ref "$LATEST_REF" "$commit_oid"
}

for dir in "${REPOS[@]}"; do
  if [[ -d "$dir" ]]; then
    snapshot_repo "$dir"
  fi
done

printf '%s\n' "$ID"
