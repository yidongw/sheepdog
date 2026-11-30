#!/usr/bin/env bash
# The repair detector must agree with the real gates for YAML directory strings and Git's configurable abbreviations.
set -euo pipefail
source "$(dirname "$0")/lib/no-real-t3.sh"
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
eval "$(sed -n '/^verification_dir() {/,/^}/p; /^record_thread() {/,/^}/p; /^thread_id_valid() {/,/^}/p; /^trailer_thread() {/,/^}/p; /^fixer_receipt_thread() {/,/^}/p; /^thread_of() /p; /^dev_gate_record_pushed() {/,/^}/p; /^dev_gate_failed() {/,/^}/p' "$ROOT/scripts/ci/review-dispatch.sh")"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
MAIN=main DEV=dev
failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
g() { git -C "$SRC" -c core.hooksPath=/dev/null -c user.name=test -c user.email=test@example.invalid "$@"; }
log() { :; }
wake_fixer() { :; }
fixer_ended() { echo completed; }
or_supervisor() { echo fixture; }
notify_threads() { notices=$((notices + 1)); }
trailers=$'Loop: test\nThread: mcp:00000000-0000-0000-0000-000000000000'
checked=$'Verify:\n- [x] fixture evidence'
check_notice() {
  local want=$1
  notices=0
  dev_gate_failed "$sha" "$findings" fixture fixture
  [ "$notices" = "$want" ] || fail "$name: expected $want failed-fixer notices, got $notices"
}
run_gates() {
  (cd "$SRC" && SHEEPDOG_VERIFICATION_DIR="$trusted/$directory" bash "$ROOT/scripts/ci/commit-gates.sh" "$base" "$sha")
}
check_case() { # <name> <YAML scalar (empty = omitted)> <decoded directory> <core.abbrev>
  local name=$1 scalar=$2 directory=$3 abbrev=$4 before=$failures base sha findings short rc trusted
  SRC=$T/$name/repo STATE=$T/$name/state trusted=$T/$name/trusted
  mkdir -p "$STATE/sent" "$trusted/$directory"
  git init -q -b main "$SRC"
  g config core.abbrev "$abbrev"
  mkdir -p "$SRC/.github/workflows"
  printf 'jobs:\n  review:\n    uses: owner/repo/.github/workflows/review.yml@main\n    with:\n      main-branch: main\n' > "$SRC/.github/workflows/review.yml"
  if [ -n "$scalar" ]; then printf '      verification-dir: %s\n' "$scalar" >> "$SRC/.github/workflows/review.yml"; fi
  g add .; g commit -q -m base -m "$trailers" -m "$checked"; base=$(g rev-parse HEAD)
  g checkout -q -b dev
  g commit -q --allow-empty -m 'published without verification' -m "$trailers"; sha=$(g rev-parse HEAD)
  short=$(g rev-parse --short "$sha")
  [ "${#short}" = "$abbrev" ] || { echo "fixture abbreviation collision" >&2; exit 1; }
  rc=0; findings=$(run_gates) || rc=$?
  [ "$rc" = 3 ] || { echo "fixture: gates should refuse missing Verify, got $rc: $findings" >&2; exit 1; }
  grep -qF "ERROR: commit $short missing trailer(s):  Verify:" <<<"$findings" || exit 1
  # The detector receives the same gate ERROR section the dispatcher extracts from the real log.
  findings=$(grep '^\[gates .*ERROR' <<<"$findings")
  g update-ref refs/remotes/origin/main main
  touch "$STATE/sent/$sha.fixer-gate"
  if dev_gate_record_pushed "$findings"; then fail "$name: missing record accepted"; fi
  check_notice 1

  # Publish the SHA-bound record on main, with a separate trusted checkout for the actual gate invocation.
  g checkout -q main
  mkdir -p "$SRC/$directory"
  printf 'Commit: %s\n%s\n' "$sha" "$checked" > "$SRC/$directory/$sha.txt"
  cp "$SRC/$directory/$sha.txt" "$trusted/$directory/$sha.txt"
  g add .; g commit -q -m 'trusted verification record' -m "$trailers" -m "$checked"
  g update-ref refs/remotes/origin/main main
  g checkout -q --detach "$sha"
  if ! run_gates > "$T/$name/gates.out"; then cat "$T/$name/gates.out" >&2; fail "$name: real gates rejected repaired commit"; fi
  if ! dev_gate_record_pushed "$findings"; then fail "$name: detector rejected the repair the real gates accept"; fi
  check_notice 0
  [ "$failures" != "$before" ] || echo "ok - $name: real gates and detector agree; no false failed-fixer notice"
}
mode=${1:-all}
case "$mode" in dirs|abbrev|all) ;; *) echo 'usage: gate-record.sh [dirs|abbrev|all]' >&2; exit 2 ;; esac
if [ "$mode" != abbrev ]; then
  check_case double '"proof records/commit-verification" # configured' 'proof records/commit-verification' 7
  check_case single "'proof records/commit-verification' # configured" 'proof records/commit-verification' 7
  check_case plain 'proof records/commit-verification # configured' 'proof records/commit-verification' 7
  check_case hash '"proof # records/commit-verification"' 'proof # records/commit-verification' 7
  check_case escaped '"proof\x20records/commit-verification"' 'proof records/commit-verification' 7
  check_case block $'|-\n        proof records/commit-verification' 'proof records/commit-verification' 7
  check_case default '' scripts/ci/commit-verification 7
fi
if [ "$mode" != dirs ]; then
  for abbrev in 4 5 6 7 40; do
    check_case "abbrev-$abbrev" '' scripts/ci/commit-verification "$abbrev"
  done
fi
# Thread: repairs (review of 632272ad7 #1 / #2): for each refused commit × record, gates, detector and author routing agree.
good=11111111-1111-1111-1111-111111111111
thread_case() { # <name> <commit trailers> <replacement record body> <gates accept: 0|3> <routed author> [initial record body]
  local name=$1 body=$2 rec=$3 want=$4 author=$5 initial=${6:-} base sha findings rc=0 got directory=scripts/ci/commit-verification trusted
  SRC=$T/t-$name/repo STATE=$T/t-$name/state trusted=$T/t-$name/trusted
  mkdir -p "$STATE/sent" "$trusted/$directory"; git init -q -b main "$SRC"
  g commit -q --allow-empty -m base -m "$trailers" -m "$checked"; base=$(g rev-parse HEAD)
  g checkout -q -b dev; g commit -q --allow-empty -m published -m "$body"; sha=$(g rev-parse HEAD)
  if [ -n "$initial" ]; then
    g checkout -q main; mkdir -p "$SRC/$directory"
    printf 'Commit: %s\n%s\n' "$sha" "$initial" > "$SRC/$directory/$sha.txt"; cp "$SRC/$directory/$sha.txt" "$trusted/$directory/"
    g add .; g commit -q -m 'initial record' -m "$trailers" -m "$checked"; g update-ref refs/remotes/origin/main main; g checkout -q --detach "$sha"
  fi
  findings=$(run_gates | grep '^\[gates .*ERROR' | grep -v 'add to each') || true
  if [ -n "$initial" ]; then
    # The initial record satisfies one requirement, so only the other reaches the detector's old diagnostic.
    if [[ "$initial" == Verify:* ]]; then
      grep -q 'Thread:' <<<"$findings" && ! grep -qE 'missing trailer\(s\): +Verify:' <<<"$findings" || fail "$name: expected only a Thread error"
    else
      grep -q 'missing trailer(s):  Verify:' <<<"$findings" && ! grep -q 'Verify: Thread:' <<<"$findings" || fail "$name: expected only a Verify error"
    fi
  fi
  g checkout -q main; mkdir -p "$SRC/$directory"
  printf 'Commit: %s\n%s\n' "${rec_sha:-$sha}" "$rec" > "$SRC/$directory/$sha.txt"; cp "$SRC/$directory/$sha.txt" "$trusted/$directory/"
  g add .; g commit -q -m record -m "$trailers" -m "$checked"; g update-ref refs/remotes/origin/main main; g checkout -q --detach "$sha"
  run_gates > "$T/t-$name/out" 2>&1 || rc=$?
  [ "$rc" = "$want" ] || { cat "$T/t-$name/out" >&2; fail "$name: gates $rc, expected $want"; }
  rc=0; dev_gate_record_pushed "$findings" || rc=3
  [ "$rc" = "$want" ] || fail "$name: detector $rc, gates $want"
  touch "$STATE/sent/$sha.fixer-gate"
  if [ "$want" = 0 ]; then check_notice 0; else check_notice 1; fi
  got=$(thread_of "$sha"); [ "$got" = "$author" ] || fail "$name: routed to '$got', expected '$author'"
  got=$(thread_of "${sha:0:12}"); [ "$got" = "$author" ] || fail "$name (short sha): routed to '$got'"
}
if [ "$mode" = all ]; then
  bad="t3-$good"
  thread_case invalid "$(printf 'Loop: test\nThread: %s\n%s' "$bad" "$checked")" "Thread: $good" 0 "$good"
  thread_case missing "$(printf 'Loop: test\n%s' "$checked")" "Thread: mcp:$good" 0 "mcp:$good"
  thread_case both "$(printf 'Loop: test\nsubject')" "$(printf 'Thread: %s\n%s' "$good" "$checked")" 0 "$good"
  thread_case both-noverify "$(printf 'Loop: test\nsubject')" "Thread: $good" 3 "$good"
  thread_case verify-badthread "$trailers" "$(printf '%s\nThread: %s' "$checked" "$bad")" 3 mcp:00000000-0000-0000-0000-000000000000
  thread_case record-invalid "$(printf 'Loop: test\nThread: %s\n%s' "$bad" "$checked")" "Thread: $bad" 3 "$bad"
  thread_case record-nothread "$(printf 'Loop: test\nThread: %s\n%s' "$bad" "$checked")" "$checked" 3 "$bad"
  rec_sha=$(printf '%040d' 0) thread_case other-sha "$(printf 'Loop: test\nThread: %s\n%s' "$bad" "$checked")" "Thread: $good" 3 "$bad"
  # Replacement records must preserve requirements hidden by the initial trusted record (44356ce21 #1).
  thread_case invalid-drops-verify "$(printf 'Loop: test\nThread: %s' "$bad")" "Thread: $good" 3 "$good" "$checked"
  thread_case missing-drops-verify 'Loop: test' "Thread: $good" 3 "$good" "$checked"
  thread_case invalid-keeps-verify "$(printf 'Loop: test\nThread: %s' "$bad")" "$(printf 'Thread: %s\n%s' "$good" "$checked")" 0 "$good" "$checked"
  thread_case verify-drops-thread 'Loop: test' "$checked" 3 '' "Thread: $good"
  thread_case verify-keeps-thread 'Loop: test' "$(printf 'Thread: %s\n%s' "$good" "$checked")" 0 "$good" "Thread: $good"
fi
[ "$failures" = 0 ] || { echo "$failures gate-record regression check(s) failed" >&2; exit 1; }
