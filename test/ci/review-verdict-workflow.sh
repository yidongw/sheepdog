#!/usr/bin/env bash
# Execute the actual workflow attestation steps around a failed gate, not a reconstruction of their jq commands.
set -euo pipefail
source "$(dirname "$0")/lib/no-real-t3.sh"
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
python3 - "$ROOT/.github/workflows/review.yml" "$T" <<'PY'
import pathlib, sys, yaml
steps = yaml.safe_load(open(sys.argv[1]))['jobs']['review']['steps']
start = next(s for s in steps if s.get('id') == 'attest')
blocking = next(s for s in steps if s.get('name', '').startswith('Review (blocking'))
finish = next((s for s in steps if s.get('name') == 'Attestation (completed verdict)'), None)
assert finish is not None, 'missing trusted verdict finalization'
assert blocking.get('id') == 'blocking'
assert 'verdict-v1;' in blocking['name'], 'step identity must require structured provenance even after artifact loss'
assert finish['env']['VERDICT'] == '${{ steps.blocking.outputs.verdict }}'
assert "!cancelled()" in finish['if'] and "steps.attest.outcome == 'success'" in finish['if']
upload = next(s for s in steps if 'upload-artifact' in s.get('uses', ''))
assert steps.index(blocking) < steps.index(finish) < steps.index(upload)
assert "steps.attest.outcome == 'success'" in upload['if']
for name, step in [('start', start), ('finish', finish)]:
    pathlib.Path(sys.argv[2], name + '.sh').write_text(step['run'])
PY
mkdir "$T/candidate"; git init -q "$T/candidate"
git -C "$T/candidate" -c user.name=t -c user.email=t@t commit -q --allow-empty -m head
head=$(git -C "$T/candidate" rev-parse HEAD)
(cd "$T/candidate" && REVIEW_BASE=$(printf '%040d' 1) REVIEW_MAIN=$(printf '%040d' 2) KIND=review GITHUB_RUN_ID=10 GITHUB_RUN_ATTEMPT=1 bash "$T/start.sh") >/dev/null
jq -e --arg h "$head" '.head == $h and .run_id == "10" and .run_attempt == "1" and .verdict_schema == 1 and .verdict == "unknown"' "$T/attest/review-attestation.json" >/dev/null
for v in none blocked pass ''; do
  (cd "$T" && VERDICT=$v bash "$T/finish.sh")
  jq -e --arg v "${v:-unknown}" '.verdict == $v and .verdict_schema == 1' "$T/attest/review-attestation.json" >/dev/null
done
echo 'ok - workflow declares provenance before review and finalizes only from gate file outputs, including failures'
