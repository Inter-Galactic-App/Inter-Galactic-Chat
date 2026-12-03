#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(git rev-parse --show-toplevel)"
cd "$ROOT_DIR"

scan_paths=(
  "CHANGE_LOG.md"
  "docs/"
)

pattern_file="$(mktemp)"
trap 'rm -f "$pattern_file"' EXIT

resolve_commit() {
  [[ -n "$1" ]] && git rev-parse --verify --end-of-options "$1^{commit}" 2>/dev/null
}

collect_changed_files() {
  local base head before after
  case "${GITHUB_EVENT_NAME:-}" in
    push)
      before="${GITHUB_PUSH_BEFORE_SHA:-}"
      after="${GITHUB_PUSH_AFTER_SHA:-}"
      local full_oid='^([0-9a-f]{40}|[0-9a-f]{64})$'
      [[ "$before" =~ $full_oid && "$after" =~ $full_oid ]] || return 1
      [[ "$before" == "$(resolve_commit "$before")" &&
         "$after" == "$(resolve_commit "$after")" &&
         "$after" == "$(resolve_commit HEAD)" ]] || return 1
      # Missing history or a non-fast-forward update needs a full scan.
      git merge-base --is-ancestor "$before" "$after" 2>/dev/null || return 1
      git diff --no-ext-diff --name-only -z --diff-filter=ACMRT \
        "$before" "$after" -- "${scan_paths[@]}" 2>/dev/null
      ;;
    pull_request)
      if [[ -n "${GITHUB_BASE_SHA:-}" && -n "${GITHUB_HEAD_SHA:-}" ]]; then
        base="$(resolve_commit "$GITHUB_BASE_SHA")" || return 1
        head="$(resolve_commit "$GITHUB_HEAD_SHA")" || return 1
      elif [[ -n "${GITHUB_BASE_REF:-}" && -n "${GITHUB_HEAD_REF:-}" ]]; then
        base="$(resolve_commit "origin/$GITHUB_BASE_REF")" || return 1
        head="$(resolve_commit "origin/$GITHUB_HEAD_REF")" || return 1
      else
        return 1
      fi
      git diff --no-ext-diff --name-only -z --diff-filter=ACMRT \
        "$base...$head" -- "${scan_paths[@]}" 2>/dev/null
      ;;
    *) return 1 ;;
  esac
}

# Check Git's status before consuming its output; a failed diff may emit a
# partial file list. Reuse the temporary file for the patterns after reading it.
if ! collect_changed_files > "$pattern_file" || [[ ! -s "$pattern_file" ]]; then
  # Manual runs, workflow-only changes and unreliable ranges scan all tracked docs.
  if ! git ls-files -z -- "${scan_paths[@]}" > "$pattern_file" 2>/dev/null; then
    echo "Unable to enumerate tracked documentation for the docs secret scan." >&2
    exit 1
  fi
fi
mapfile -d '' -t candidate_paths < "$pattern_file"

cat > "$pattern_file" <<'EOF'
(sk|pk)_(live|publishable|secret)_[A-Za-z0-9]{20,}
(sk|pk)_[A-Za-z0-9]{36,}
AKIA[0-9A-Z]{16}
AIza[0-9A-Za-z\-_]{35}
xox[baprs]-[0-9A-Za-z-]{10,}
gh[pousr]_[A-Za-z0-9]{36,}
BEGIN (RSA|EC|DSA|OPENSSH|ENCRYPTED) PRIVATE KEY
eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+
https?://[^ \t\n:]+:[^ \t\n@]+@
\b(secret|api[_-]?key|access[_-]?token|refresh[_-]?token|client[_-]?secret)\b\s*[:=]\s*["']?[A-Za-z0-9_./+=-]{24,}
EOF

findings=0
matrix_patch='docs/release/evidence/license-sources/matrix-nse-local/product.patch'
matrix_patch_sha256='f354fe006653d640b5fc55274425c4af218d2262b089d4eda74fbb0b05452fb1'
for file in "${candidate_paths[@]}"; do
  [[ -f "$file" ]] || continue
  exact_matrix_patch=false
  # The pinned patch has two verified unquoted member assignments, not keys.
  # Any byte change invalidates the exception; all other matches still fail.
  if [[ "$file" == "$matrix_patch" ]]; then
    if patch_digest=$(sha256sum < "$file") && [[ "${patch_digest%% *}" == "$matrix_patch_sha256" ]]; then
      exact_matrix_patch=true
    fi
  fi

  while IFS= read -r match; do
    if [[ -n "$match" ]]; then
      line_no="${match%%:*}"
      if [[ "$exact_matrix_patch" == true && ( "$line_no" == 893 || "$line_no" == 895 ) ]]; then
        continue
      fi
      ((findings += 1))
      if [[ "$file" == *[[:cntrl:]]* ]]; then
        printf '[Potential secret found] %q:%s\n' "$file" "$line_no"
      else
        printf '[Potential secret found] %s:%s\n' "$file" "$line_no"
      fi
    fi
  done < <(grep -n -E -i -f "$pattern_file" "$file" || true)
done

if [[ $findings -gt 0 ]]; then
  echo ""
  echo "Docs secret scan found ${findings} suspicious matches. Investigate these matches and rerun after redaction."
  exit 1
fi

echo "Docs secret scan passed: no suspicious secrets found in changelog/docs candidates."
