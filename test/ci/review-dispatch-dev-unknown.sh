#!/usr/bin/env bash
# The dev walk's "unknown verdict" episodes (12-03: discord-ai-terminal 029621a72). A merge-only round the wrapper
# cancelled on 11-13 had its verdict read as unknown 19 days later, and since the "unknown since" marker was only ever
# cleared by a readable verdict, one unreadable read at 18:19Z plus another at 21:28Z became "unreadable for 188 min"
# and an infra alert. Runs the real dev_unrepaired_load: a merge-only commit is never unknown (and never blocks); any
# readable answer (verdict, no verdict, still deciding) ends an unknown episode; a real commit still alerts.
set -euo pipefail
source "$(dirname "$0")/lib/no-real-t3.sh"
command_not_found_handle() { echo "FAIL: command not found: $1 (a helper the test did not extract or stub)" >&2; kill -TERM $$ 2>/dev/null; exit 127; }
cd "$(dirname "$0")/../.."
D=scripts/ci/review-dispatch.sh
fail() { echo "FAIL: $*" >&2; exit 1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
SRC=$T/src STATE=$T/state MAIN=main DEV=dev DEV_WALK_MAX=50 DEV_FULL_LISTING_MIN=60 DEV_VERDICTS=$T/state/verdicts
DEV_UNKNOWN_NOTICE_SEC=0 DRY=""
mkdir -p "$STATE/sent"
eval "$(sed -n '/^dev_unrepaired_load() {/,/^}/p; /^dev_merge_only() {/,/^}/p; /^dev_unknown_verdict() {/,/^}/p' "$D")"
declare -F dev_unrepaired_load dev_merge_only dev_unknown_verdict >/dev/null || fail "setup: helpers not extracted"
review_verdict_load() { return 0; }
declare -A RC=()                                   # sha → what dev_commit_verdict answers
dev_commit_verdict() { dcv="blocked 1 1 0 0"; return "${RC[$1]:-1}"; }
repaired() { return 1; }
infra_alert() { echo "alert $1" >> "$T/calls"; }
g() { git -C "$SRC" -c user.name=t -c user.email=t@t "$@"; }
git init -q --bare "$T/remote.git"; git init -q -b main "$SRC"; g remote add origin "$T/remote.git"
echo a > "$SRC/a"; g add a; g commit -q -m base; g push -q origin HEAD:refs/heads/main
echo h > "$SRC/h"; g add h; g commit -q -m hotfix; g push -q origin HEAD:refs/heads/main
MO=$(g commit-tree "$(g rev-parse 'main^{tree}')" -p "$(g rev-parse main)" -p "$(g rev-parse main~1)" -m "merge main into dev")
g checkout -q --detach "$MO"; echo r > "$SRC/r"; g add r; g commit -q -m "real dev work"; R=$(g rev-parse HEAD)
g push -q -f origin "$R:refs/heads/dev"; g fetch -q origin
dev_merge_only "$MO" || fail "setup: $MO is not merge-only"
walk() { rm -f "$T/calls"; dev_unrepaired_done=""; dev_full_listing=0; dev_unrepaired_load; }

# 1. a merge-only commit whose verdict is unreadable: no alert, a stale episode marker is removed
RC[$MO]=2 RC[$R]=1; echo 1 > "$STATE/sent/$MO.verdict-unknown-since"
walk
if grep -q "alert $MO" "$T/calls" 2>/dev/null; then fail "a merge-only commit raised a verdict-unknown alert"; fi
test ! -e "$STATE/sent/$MO.verdict-unknown-since" || fail "a merge-only commit kept its unknown-since marker"
echo 'merge-only: never unknown'

# 2. a real commit unreadable → its episode starts and (notice after 0 s) alerts
RC[$R]=2; walk
grep -q "alert $R" "$T/calls" || fail "a real commit's unreadable verdict no longer alerts"
test -s "$STATE/sent/$R.verdict-unknown-since" || fail "a real commit's unknown episode was not recorded"
echo 'real commit: unknown alerts'

# 3. the episode ends on a decided verdict (0) or "no verdict" from the complete listing (1); still deciding (3) — a pending
#    run can mask an older unreadable one — and a bounded window's "no verdict" keep it (review of d4ec3d1e5 #1)
for rc in 1 0; do
  rm -f "$DEV_VERDICTS/.full"; echo 1 > "$STATE/sent/$R.verdict-unknown-since"; RC[$R]=$rc; walk
  test "$dev_full_listing" = 1 || fail "setup: the complete listing was not read"
  test ! -e "$STATE/sent/$R.verdict-unknown-since" || fail "answer $rc kept a stale unknown-since marker"
done
rm -f "$DEV_VERDICTS/.full"; echo 1 > "$STATE/sent/$R.verdict-unknown-since"; RC[$R]=3; walk
test -s "$STATE/sent/$R.verdict-unknown-since" || fail "a pending run (still deciding) ended the unknown episode"
mkdir -p "$DEV_VERDICTS"; touch "$DEV_VERDICTS/.full"; echo 1 > "$STATE/sent/$R.verdict-unknown-since"; RC[$R]=1; walk
test "$dev_full_listing" = 0 || fail "setup: the bounded window was not used"
test -s "$STATE/sent/$R.verdict-unknown-since" || fail "a bounded window's 'no verdict' ended the unknown episode"
rm -f "$STATE/sent/$R.verdict-unknown-since" "$DEV_VERDICTS/.full"
echo 'only a decided verdict or confirmed absence ends the unknown episode'

# 4. a real blocked commit is still unrepaired; a merge-only blocked one never is
RC[$MO]=0 RC[$R]=0; walk
grep -q "^$R " <<<"$dev_unrepaired" || fail "a real blocked commit is no longer unrepaired"
if grep -q "^$MO " <<<"$dev_unrepaired"; then fail "a merge-only commit was listed as unrepaired"; fi
echo 'dev unknown checks passed'

# Exercise the real reader: a failed or bounded listing cannot confirm absence.
eval "$(sed -n '/^dev_commit_verdict() {/,/^}/p' "$D")"
review_list() { return 1; }
review_verdict_load() { return 1; }
echo 1 > "$STATE/sent/$R.verdict-unknown-since"
rm -f "$DEV_VERDICTS/.full"
walk
test -s "$STATE/sent/$R.verdict-unknown-since" || fail "failed listings cleared the episode"
review_list() { return 0; }
walk
test -s "$STATE/sent/$R.verdict-unknown-since" || fail "bounded listing absence cleared the episode"
review_verdict_load() { review_verdict_runs=""; return 0; }
walk
test ! -e "$STATE/sent/$R.verdict-unknown-since" || fail "complete listing absence kept the episode"
echo 'listing uncertainty preserves the episode; confirmed absence clears it'

# The devfix fast path asks the same reader: an inconclusive listing (4) is "the next run", never "no blocked verdict"
# (which marks the devfix stuck for good)
grep -qF 'case "$rc" in 2|3|4) return 0 ;; esac' "$D" || fail "dev_devfix_to_dev does not wait out an inconclusive listing"
echo 'devfix fast path waits out an inconclusive listing'
