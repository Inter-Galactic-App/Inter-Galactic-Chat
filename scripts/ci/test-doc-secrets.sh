#!/usr/bin/env bash
# Offline regression controls for the docs scan; never print fixture contents.
set -euo pipefail

script_dir="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
root="$(cd "$script_dir/../.." && pwd)"
scanner="$root/.github/scripts/scan-doc-secrets.sh"
exception='docs/release/evidence/license-sources/matrix-nse-local/product.patch'
tmpdir="$(mktemp -d "${TMPDIR:-/tmp}/docs-secret-scan-test.XXXXXX")"
trap 'rm -rf -- "$tmpdir"' EXIT
fixture='AKIA'
fixture+='0000000000000001'
zero='0000000000000000000000000000000000000000'
unavailable='ffffffffffffffffffffffffffffffffffffffff'
passed=0

fail() {
  printf 'FAIL: %s (%s)\n' "$label" "$1" >&2
  exit 1
}

new_repo() {
  cd "$tmpdir"
  mkdir "$1"
  cd "$1"
  git init -q -b main
  git config user.name 'Docs scanner regression'
  git config user.email 'scanner@example.invalid'
  git config core.autocrlf false
  mkdir docs
  printf 'initial note\n' > docs/clean.md
  commit
}

commit() {
  git add --all
  git -c commit.gpgsign=false commit -qm fixture
}

# A faulty Git can emit a valid-looking prefix before it fails.
git() {
  case "$1:${SCAN_TEST_GIT_FAULT:-}" in
    diff:diff|ls-files:ls-files)
      printf 'docs/clean.md\0'
      printf '%s\n' "$SCAN_TEST_DIAGNOSTIC" >&2
      return 74
      ;;
    *) command git "$@" ;;
  esac
}
export -f git

scan() {
  label="$1"
  local expected="$2" event="$3" before="$4" after="$5" expected_path="$6"
  local fault="${7:-}" actual=0
  output="$(
    GITHUB_EVENT_NAME="$event" GITHUB_PUSH_BEFORE_SHA="$before" GITHUB_PUSH_AFTER_SHA="$after" \
      GITHUB_BASE_SHA="$before" GITHUB_HEAD_SHA="$after" GITHUB_BASE_REF= GITHUB_HEAD_REF= \
      SCAN_TEST_GIT_FAULT="$fault" SCAN_TEST_DIAGNOSTIC="$fixture" bash "$scanner" 2>&1
  )" || actual=$?
  [[ "$actual" == "$expected" ]] || fail "expected exit $expected, got $actual"
  [[ "$output" != *"$fixture"* ]] || fail 'credential-like contents were printed'
  if [[ -n "$expected_path" ]]; then
    grep -Fxq -- "[Potential secret found] $expected_path" <<< "$output" || fail 'expected path/line missing'
  fi
  if [[ "$expected" != 0 ]]; then
    [[ "$output" != *'Docs secret scan passed'* ]] || fail 'misleading clean result'
  elif [[ "$output" != *'Docs secret scan passed'* ]]; then
    fail 'missing clean result'
  fi
  ((passed += 1))
  printf 'PASS: %s\n' "$label"
}

secret() {
  printf 'synthetic value: %s\n' "$fixture" > "$1"
}

new_repo principal
before="$(git rev-parse HEAD)"
secret docs/earlier.md
commit
printf 'clean final edit\n' >> docs/clean.md
commit
head="$(git rev-parse HEAD)"
scan 'multi-commit push finds earlier documentation change' 1 push "$before" "$head" 'docs/earlier.md:1'
if [[ "${1:-}" == --principal ]]; then
  exit 0
fi

# Leave the secret unchanged across an otherwise clean documentation push.
printf 'another clean edit\n' >> docs/clean.md
commit
scan 'clean single-commit push scans only its change' 0 push "$head" "$(git rev-parse HEAD)" ''
clean_before="$(git rev-parse HEAD)"
printf 'still clean\n' >> docs/clean.md
commit
printf 'new clean file\n' > docs/second.md
commit
clean_head="$(git rev-parse HEAD)"
scan 'clean multi-commit push scans only its changes' 0 push "$clean_before" "$clean_head" ''

scan 'missing push base falls back' 1 push '' "$clean_head" 'docs/earlier.md:1'
scan 'missing push head falls back' 1 push "$clean_before" '' 'docs/earlier.md:1'
scan 'zero push base falls back' 1 push "$zero" "$clean_head" 'docs/earlier.md:1'
scan 'zero push head falls back' 1 push "$clean_before" "$zero" 'docs/earlier.md:1'
scan 'unavailable push base falls back' 1 push "$unavailable" "$clean_head" 'docs/earlier.md:1'
scan 'unavailable push head falls back' 1 push "$clean_before" "$unavailable" 'docs/earlier.md:1'
scan 'malformed push input is not printed' 1 push "$fixture" "$clean_head" 'docs/earlier.md:1'
scan 'checkout mismatch falls back' 1 push "$before" "$head" 'docs/earlier.md:1'
scan 'failed diff discards partial results' 1 push "$clean_before" "$clean_head" 'docs/earlier.md:1' diff
scan 'failed full enumeration fails closed' 1 workflow_dispatch '' '' '' ls-files
[[ "$output" == *'Unable to enumerate tracked documentation'* ]] || fail 'missing enumeration failure diagnostic'
scan 'manual scan finds unchanged tracked documentation' 1 workflow_dispatch '' '' 'docs/earlier.md:1'
secret docs/untracked.md
scan 'full scan ignores untracked files' 1 workflow_dispatch '' '' 'docs/earlier.md:1'
[[ "$output" != *'docs/untracked.md'* ]] || fail 'untracked file was scanned'
mkdir -p .github/workflows
printf 'workflow content\n' > .github/workflows/only.yml
git add -- .github/workflows/only.yml
git -c commit.gpgsign=false commit -qm workflow
scan 'workflow-only push falls back' 1 push "$clean_head" "$(git rev-parse HEAD)" 'docs/earlier.md:1'
rm -- docs/untracked.md

new_repo divergent
secret docs/unchanged.md
commit
split="$(git rev-parse HEAD)"
git switch -qc other
printf 'side-branch edit\n' > docs/side.md
commit
other="$(git rev-parse HEAD)"
git switch -q main
printf 'main-branch edit\n' > docs/main.md
commit
scan 'divergent push endpoints fall back' 1 push "$other" "$(git rev-parse HEAD)" 'docs/unchanged.md:1'

# The base branch cleans an inherited suspicious file. A two-endpoint diff
# would select it on the PR branch; the merge-base range must not.
printf 'cleaned on base only\n' > docs/unchanged.md
commit
pr_base="$(git rev-parse HEAD)"
git switch -q other
scan 'pull request keeps three-dot comparison' 0 pull_request "$pr_base" "$other" ''
secret docs/pr.md
commit
scan 'pull request reports its own change' 1 pull_request "$pr_base" "$(git rev-parse HEAD)" 'docs/pr.md:1'
git merge-base --is-ancestor "$split" HEAD

new_repo changelog
before="$(git rev-parse HEAD)"
secret CHANGE_LOG.md
commit
scan 'push scans the changelog' 1 push "$before" "$(git rev-parse HEAD)" 'CHANGE_LOG.md:1'

new_repo paths
before="$(git rev-parse HEAD)"
odd=$'docs/- space [quoted]\tand\nnewline.md'
secret "$odd"
commit
printf -v escaped '%q' "$odd"
scan 'NUL-safe unusual filename and one-line report' 1 push "$before" "$(git rev-parse HEAD)" "$escaped:1"
[[ "$(grep -c '^\[Potential secret found\]' <<< "$output")" == 1 ]] || fail 'wrong finding count'

new_repo exception
mkdir -p -- "$(dirname -- "$exception")"
cp -- "$root/$exception" "$exception"
commit
scan 'original exception passes with exact bytes and path' 0 workflow_dispatch '' '' ''
secret docs/unrelated.md
commit
scan 'original exception does not suppress unrelated match' 1 workflow_dispatch '' '' 'docs/unrelated.md:1'
[[ "$output" == *'found 1 suspicious matches'* && "$output" != *"$exception"* ]] || fail 'incorrect exception scope'
printf '\nmodification\n' >> "$exception"
commit
scan 'modified exception is rejected' 1 workflow_dispatch '' '' "$exception:893"
grep -Fxq -- "[Potential secret found] $exception:895" <<< "$output" || fail 'second exception line missing'
[[ "$output" == *'found 3 suspicious matches'* ]] || fail 'wrong finding count for modified exception'
cp -- "$root/$exception" docs/relocated.patch
git rm -q -- "$exception"
commit
scan 'relocated exact bytes are rejected' 1 workflow_dispatch '' '' 'docs/relocated.patch:893'
grep -Fxq -- '[Potential secret found] docs/relocated.patch:895' <<< "$output" || fail 'second relocated line missing'
[[ "$output" == *'found 3 suspicious matches'* ]] || fail 'wrong finding count for relocated exception'

printf 'Docs secret scan regression: %d cases passed.\n' "$passed"
