#!/usr/bin/env bash
# Offline regressions for verdict provenance and operator recovery of immutable ambiguous legacy attempts.
set -euo pipefail
source "$(dirname "$0")/lib/no-real-t3.sh"
cd "$(dirname "$0")/../.."
ROOT=$PWD
fail() { echo "FAIL: $*" >&2; exit 1; }
source "$ROOT/test/ci/lib/review-first-fixture.sh"
# This is the trusted installed reader bundle. The candidate is T/src, including any counterfeit resolution ledger.
mkdir -p "$T/trusted/scripts/ci"
cp "$ROOT/scripts/ci/"*.sh "$T/trusted/scripts/ci/"
ROOT=$T/trusted
ledger=$ROOT/scripts/ci/review-resolutions.json
empty_ledger() { printf '{"schema":1,"resolutions":[]}\n' > "$ledger"; }
empty_ledger
modern() {
  local f=$T/api/$1.jobs
  [ "$2" = "$3" ] || f=$T/api/$1.a$2.jobs
  jq '.jobs[1].steps[0].name = "Review (blocking; verdict-v1; isolated reviewer)"' "$f" > "$T/j"; mv "$T/j" "$f"
}
structured() { # run attempt verdict
  att "$1" "$A" "$P" review "$2"
  jq --arg v "$3" '. + {verdict_schema:1, verdict:$v}' "$T/api/att.json" > "$T/structured.json"
  python3 -c 'import sys,zipfile; z=zipfile.ZipFile(sys.argv[1],"w"); z.write(sys.argv[2],"review-attestation.json"); z.close()' "$T/api/$(($1 * 100 + $2)).zip" "$T/structured.json"
}
ambiguous_run() {
  reset; listing 10 "review $A" 2 completed success
  attempt 10 1 2 crash; attempt 10 2 2 success; att 10 "$A" "$P" review 2
  cat >> "$T/api/101.log" <<'LOG'
2026-11-15T00:00:02.0Z Previous findings:
2026-11-15T00:00:02.0Z review-gate: reviewing dumped marker
2026-11-15T00:00:02.0Z review-gate: BLOCKED #1 regression [should]: dumped previous finding
LOG
}
resolve() {
  local digest
  digest=$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read().rstrip(b"\n")).hexdigest())' "$T/api/101.log")
  jq -n --arg h "$A" --arg digest "$digest" --arg v "$1" '{schema:1,resolutions:[{repo:"o/r",run_id:"10",run_attempt:"1",head:$h,job_id:"101",log_sha256:$digest,verdict:$v,reason:"Operator inspected the original review execution; the second marker belongs to its stderr dump."}]}' > "$ledger"
}
direct_verdict() {
  env_ bash -c '. "$1/scripts/ci/review-coverage.sh"; review_api() { gh api "repos/o/r/$1"; }
    rc=0; v=$(review_verdict 10 "$2") || rc=$?; echo "${v:-none} $rc"' _ "$ROOT" "$A" 2>/dev/null
}
case "${1:-all}" in all|provenance)
  ambiguous_run; modern 10 1 2; modern 10 2 2; structured 10 1 none; structured 10 2 pass
  expect "$A" any 'pass 10 2' 'an attested crash with a dumped marker must not strand its passing rerun'
  rp "$A" o/r "$P" || fail 'an attested crash still vetoed approval'
  structured 10 2 none
  expect "$A" any 'unknown 10 2' 'a successful step with a contradictory structured verdict'
  structured 10 2 pass
  jq '.kind = "tests-only-fix"' "$T/structured.json" > "$T/j"
  python3 -c 'import sys,zipfile; z=zipfile.ZipFile(sys.argv[1],"w"); z.write(sys.argv[2],"review-attestation.json"); z.close()' "$T/api/1002.zip" "$T/j"
  expect "$A" any 'unknown 10 2' 'a reviewed step with a contradictory tests-only kind'
  structured 10 2 pass
  # The same misleading log cannot mask an authenticated BLOCKED verdict, even without any readable log.
  structured 10 1 blocked
  expect "$A" any 'blocked 10 1' 'a structured block must not be erased by log ambiguity'
  rm "$T/api/101.log"
  expect "$A" any 'blocked 10 1' 'structured verdict provenance is independent of diagnostic logs'
  if rp "$A" o/r "$P"; then fail 'a later passing attempt cleared a structured block'; fi
  # Missing output/upload, invalid versions and contradictory step outcomes are unknown, never skipped past.
  for v in unknown pass; do
    structured 10 1 "$v"; expect "$A" any 'unknown 10 1' "failed step with verdict $v"
  done
  rm "$T/api/1001.zip"; : > "$T/api/10.arts"; att 10 "$A" "$P" review 2
  expect "$A" any 'unknown 10 1' 'a missing structured artifact cannot downgrade to legacy'
  structured 10 1 none
  jq '.verdict_schema = 2' "$T/structured.json" > "$T/j"
  python3 -c 'import sys,zipfile; z=zipfile.ZipFile(sys.argv[1],"w"); z.write(sys.argv[2],"review-attestation.json"); z.close()' "$T/api/1001.zip" "$T/j"
  expect "$A" any 'unknown 10 1' 'unsupported schema cannot be skipped'
  for field in run_id run_attempt head verdict_schema; do
    structured 10 1 none
    jq --arg f "$field" 'del(.[$f])' "$T/structured.json" > "$T/j"
    python3 -c 'import sys,zipfile; z=zipfile.ZipFile(sys.argv[1],"w"); z.write(sys.argv[2],"review-attestation.json"); z.close()' "$T/api/1001.zip" "$T/j"
    expect "$A" any 'unknown 10 1' "missing provenance field $field cannot downgrade a new step"
  done
  echo 'ok - trusted structured outcomes recover crashes and preserve first blocks without log inference'
  ;;&
all|upload)
  # A completed blocking step passed, but the subsequent attestation upload failed the job/run. With no range
  # proof this is no usable verdict, and cannot approve on its own or borrow proof from a later attempt.
  reset; listing 10 "review $A" 1 completed failure; attempt 10 1 1 success; modern 10 1 1
  jq '.jobs[1].conclusion = "failure"' "$T/api/10.jobs" > "$T/j"; mv "$T/j" "$T/api/10.jobs"
  expect "$A" any none 'a successful blocking step without an upload has no usable verdict'
  [ "$(direct_verdict)" = 'none 1' ] || fail 'direct reader did not skip a pass without range proof'
  if rp "$A" o/r "$P"; then fail 'a pass without range proof approved on its own'; fi
  # A fully attested rerun supplies its own proof and becomes the first usable verdict, including for main rechecks.
  for title in review recheck; do
    reset; listing 10 "$title $A" 2 completed success
    attempt 10 1 2 success; attempt 10 2 2 success; modern 10 1 2; modern 10 2 2; structured 10 2 pass
    jq '.jobs[1].conclusion = "failure"' "$T/api/10.a1.jobs" > "$T/j"; mv "$T/j" "$T/api/10.a1.jobs"
    expect "$A" any 'pass 10 2' 'a failed upload must not veto an attested rerun'
    rp "$A" o/r "$P" || fail 'a failed upload permanently prevented approval'
    if [ "$title" = recheck ]; then
      expect "$A" recheck 'pass 10 2' 'main completion skips the unattested success'
      REVIEW_PASSED_MODE=recheck rp "$A" o/r "$P" || fail 'main completion remained blocked by a failed upload'
    fi
    # Expired proof is also absent. Available but unreadable proof stays unknown rather than skipping a verdict.
    structured 10 1 pass
    jq 'if .id == 1001 then .expired = true else . end' "$T/api/10.arts" > "$T/j"; mv "$T/j" "$T/api/10.arts"
    expect "$A" any 'pass 10 2' 'an expired successful artifact is no range proof'
    jq 'del(.expired)' "$T/api/10.arts" > "$T/j"; mv "$T/j" "$T/api/10.arts"
    : > "$T/api/1001.nozip"
    expect "$A" any 'unknown 10 1' 'unreadable successful evidence still fails closed'
    if rp "$A" o/r "$P"; then fail 'unreadable evidence permitted approval'; fi
    rm "$T/api/1001.nozip"
    # A failed step with the same missing upload may conceal a genuine block and must still fail closed.
    attempt 10 1 2 failure; modern 10 1 2
    rm "$T/api/1001.zip"; jq 'select(.id != 1001)' "$T/api/10.arts" > "$T/j"; mv "$T/j" "$T/api/10.arts"
    expect "$A" any 'unknown 10 1' 'losing a failed step artifact cannot erase a block'
    if rp "$A" o/r "$P"; then fail 'a missing failed artifact allowed the rerun to approve'; fi
    structured 10 1 blocked
    expect "$A" any 'blocked 10 1' 'a structured block still precedes the rerun'
    if rp "$A" o/r "$P"; then fail 'a later attested pass erased a block'; fi
  done
  echo 'ok - a successful step with failed upload permits an attested rerun; failed steps and unreadable proof fail closed'
  ;;&
all|recovery)
  ambiguous_run
  expect "$A" any 'unknown 10 1' 'legacy ambiguity needs explicit adjudication'
  resolve none
  # A candidate-supplied record cannot resolve an ambiguity, even if its binding fields are exact.
  mkdir -p "$T/src/scripts/ci"; cp "$ledger" "$T/src/scripts/ci/review-resolutions.json"; empty_ledger
  expect "$A" any 'unknown 10 1' 'candidate resolution ledger is untrusted'
  resolve none
  expect "$A" any 'pass 10 2' 'a trusted historical crash resolution permits the attested rerun'
  rp "$A" o/r "$P" || fail 'legacy crash resolution did not recover approval'
  resolve blocked
  expect "$A" any 'blocked 10 1' 'a resolved genuine block remains first'
  if rp "$A" o/r "$P"; then fail 'passing rerun cleared a resolved historical block'; fi
  for field in repo run_id run_attempt head job_id log_sha256 verdict reason; do
    resolve none
    jq --arg f "$field" '.resolutions[0][$f] = ""' "$ledger" > "$T/j"; mv "$T/j" "$ledger"
    expect "$A" any 'unknown 10 1' "resolution mismatched $field"
  done
  resolve none; jq '.resolutions += .resolutions' "$ledger" > "$T/j"; mv "$T/j" "$ledger"
  expect "$A" any 'unknown 10 1' 'duplicate or conflicting adjudications fail closed'
  resolve none
  printf '2026-11-15T00:00:03.0Z changed evidence\n' >> "$T/api/101.log"
  expect "$A" any 'unknown 10 1' 'changed log invalidates the resolution'
  # Resolutions only adjudicate ambiguous evidence; they cannot waive an already established block.
  attempt 10 1 2 failure; resolve none
  expect "$A" any 'blocked 10 1' 'a recovery entry cannot waive an unambiguous legacy block'
  echo 'ok - scoped trusted legacy adjudication restores liveness without treating a rerun as exoneration'
  ;;&
all|direct)
  reset; listing 10 "review $A" 1 completed failure; attempt 10 1 1 crash; modern 10 1 1; structured 10 1 none
  printf '%s\n' 'review-gate: reviewing dump' 'review-gate: BLOCKED #1 dump' >> "$T/api/101.log"
  [ "$(direct_verdict)" = 'none 1' ] || fail 'direct coverage reader treated an authenticated crash as ambiguous'
  structured 10 1 blocked
  [ "$(direct_verdict)" = 'blocked 0' ] || fail 'direct coverage reader lost an authenticated block'
  rm "$T/api/101.log"
  [ "$(direct_verdict)" = 'blocked 0' ] || fail 'direct coverage reader still requires diagnostic logs'
  echo 'ok - direct coverage helper uses the same structured proof as the canonical verdict reader'
  ;;&
esac
