#!/usr/bin/env bash
# Stand in for Jira Automation: POST one of the payloads/ files at a Harness
# custom webhook trigger, then report whether an execution was actually created.
#
# That second part is the point. A custom webhook answers HTTP 200 with
# {"status":"SUCCESS"} as soon as the EVENT is accepted - which is not the same
# as a pipeline having started. A trigger whose inputYaml references a variable
# the pipeline no longer has returns exactly that 200 and then runs nothing
# (INVALID_RUNTIME_INPUT_YAML). So this script follows up on the
# eventCorrelationId and prints the real outcome.
#
# Usage:
#   # happy path: 4.1.3 payload at the 4.1.3 trigger
#   scripts/fire-webhook.sh payloads/jira-4.1.3-prod-CS-26.json
#
#   # any other release: name its trigger (one trigger per release)
#   TRIGGER=release_4_1_7_deploy scripts/fire-webhook.sh payloads/jira-4.1.7-dev.json
#
# TRIGGER defaults to release_4_1_3_deploy, so the payload and the trigger must
# agree: each per-release trigger has payloadConditions pinning the version, so
# firing a 4.1.7 payload at the 4.1.3 URL is REJECTED rather than mis-deployed.
# That refusal is a feature - see README, "Self-verifying routing".
#
# Custom webhooks on this account need no API key, so no credential is required
# to fire one. The follow-up status lookup is also unauthenticated.
set -euo pipefail

ACCOUNT="${ACCOUNT:-AM8HCbDiTXGQNrTIhNl7qQ}"
ORG="${ORG:-default}"
PROJECT="${PROJECT:-Sruthi}"
PIPELINE="${PIPELINE:-jira_routed_deploy_demo}"
TRIGGER="${TRIGGER:-release_4_1_3_deploy}"
BASE="${BASE:-https://app.harness.io}"

PAYLOAD="${1:-}"
if [ -z "${PAYLOAD}" ] || [ ! -f "${PAYLOAD}" ]; then
  echo "usage: $0 <payload.json>" >&2
  echo "payloads available:" >&2
  ls -1 "$(dirname "$0")/../payloads" 2>/dev/null | sed 's/^/  payloads\//' >&2
  exit 2
fi

URL="${BASE}/gateway/pipeline/api/webhook/custom/v2"
URL="${URL}?accountIdentifier=${ACCOUNT}&orgIdentifier=${ORG}"
URL="${URL}&projectIdentifier=${PROJECT}&pipelineIdentifier=${PIPELINE}"
URL="${URL}&triggerIdentifier=${TRIGGER}"

echo "payload : ${PAYLOAD}"
echo "target  : ${PIPELINE} / ${TRIGGER}"
echo

RESP="$(curl -sS -X POST -H 'content-type: application/json' \
          --url "${URL}" --data @"${PAYLOAD}")"
echo "${RESP}"
echo

CORR="$(printf '%s' "${RESP}" \
  | python3 -c 'import json,sys; print(json.load(sys.stdin).get("data",{}).get("eventCorrelationId",""))' \
  2>/dev/null || true)"

if [ -z "${CORR}" ]; then
  echo "No eventCorrelationId in the response - the webhook itself was rejected."
  exit 1
fi

echo "eventCorrelationId: ${CORR}"
echo "waiting for the trigger to be processed..."
sleep 5

DETAILS="$(curl -sS \
  "${BASE}/gateway/pipeline/api/webhook/triggerExecutionDetailsV2/${CORR}?accountIdentifier=${ACCOUNT}")"

printf '%s' "${DETAILS}" | python3 -c '
import json, sys
d = json.load(sys.stdin).get("data", {})
status = d.get("status")
exec_id = d.get("pipelineExecutionId")
print()
print("trigger status      :", status)
print("pipeline execution  :", exec_id)
msg = d.get("message") or d.get("errorMessage")
if msg:
    print("message             :", msg)
print()
if status == "TARGET_EXECUTION_REQUESTED" and exec_id:
    print("OK: an execution was created.")
else:
    # The failure mode worth catching: 200 SUCCESS on the webhook, no run.
    print("NOT RUN: the event was accepted but no execution was created.")
    sys.exit(1)
'
