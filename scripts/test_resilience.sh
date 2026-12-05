#!/usr/bin/env bash
# Persistence and failure/recovery tests for FoundIt, run against a LIVE deployment.
#
#   bash scripts/test_resilience.sh [FUNCTION_URL] [--yes]
#   bash scripts/test_resilience.sh 2>&1 | tee docs/evidence-resilience.txt     (save as evidence)
#
# FUNCTION_URL defaults to VITE_API_URL in frontend/.env.local (written by deploy.sh).
#
# A. Persistence   A report survives a redeploy of the Lambda (fresh execution environments),
#                  is stored in DynamoDB, and the plain owner token is NOT stored (only its hash).
# B. Failure       The Lambda is pointed at a table that does not exist. The API must answer with a
#                  clean 500 that leaks nothing, requests that never touch the database must still
#                  work, and the error must show up in CloudWatch Logs.
# C. Recovery      "deploy.sh backend" restores the service, and the data written earlier is intact.
#
# WARNING: scenario B makes the API fail for about a minute or two. A trap restores the deployment
# even if this script is interrupted. Nothing is printed that contains the URL, keys or account id.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# Helper functions only (aws_retry, lam, ddb, check_profile, step, fail ...), nothing is deployed.
FOUNDIT_LIB=1 source "$ROOT/scripts/deploy.sh"

URL=""
ASSUME_YES=0
for arg in "$@"; do
  case "$arg" in
    --yes) ASSUME_YES=1 ;;
    http*) URL="${arg%/}" ;;
    *) fail "usage: bash scripts/test_resilience.sh [FUNCTION_URL] [--yes]" ;;
  esac
done
if [[ -z "$URL" && -f frontend/.env.local ]]; then
  URL="$(sed -n 's/^VITE_API_URL=//p' frontend/.env.local | tr -d '\r')"
  URL="${URL%/}"
fi
[[ -n "$URL" ]] || fail "no Function URL: pass it as an argument or run deploy.sh first"

# --- tiny test harness (same look as test_api.sh) ----------------------------------------------------
PASS=0
FAILED=0
ok()  { printf 'PASS  %-58s %s\n' "$1" "${2:-}"; PASS=$((PASS + 1)); }
bad() { printf 'FAIL  %-58s %s\n' "$1" "${2:-}"; FAILED=$((FAILED + 1)); }
note() { printf '      %s\n' "$*"; }

CODE=""
BODY=""
# call METHOD PATH [JSON_BODY] [HEADER]: sets CODE and BODY (retries on dropped connections).
call() {
  local method="$1" path="$2" data="${3:-}" hdr="${4:-}" try out
  for try in 1 2 3; do
    local args=(-s -m 20 -X "$method" -w $'\n%{http_code}' "$URL$path")
    [[ -n "$data" ]] && args+=(-H "Content-Type: application/json" -d "$data")
    [[ -n "$hdr" ]] && args+=(-H "$hdr")
    out="$(curl "${args[@]}" 2>/dev/null || true)"
    CODE="${out##*$'\n'}"
    BODY="${out%$'\n'*}"
    [[ "$CODE" =~ ^[0-9]{3}$ ]] || CODE=000
    [[ "$CODE" != "000" ]] && return 0
    sleep 2
  done
}
json_get() { printf '%s' "$BODY" | "$PYBIN" -c 'import json,sys
try: print(json.load(sys.stdin).get(sys.argv[1], ""))
except Exception: print("")' "$1"; }
expect_code()   { if [[ "$CODE" == "$2" ]]; then ok "$1" "HTTP $CODE"; else bad "$1" "HTTP $CODE (expected $2)"; fi; }
expect_has()    { if grep -q -- "$3" <<<"$2"; then ok "$1" "contains '$3'"; else bad "$1" "missing '$3'"; fi; }
expect_lacks()  { if grep -qiE -- "$3" <<<"$2"; then bad "$1" "leaks something matching '$3'"; else ok "$1" "no internals in the body"; fi; }

wait_for_health() {  # wait_for_health <expected code>
  local want="$1" i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    call GET /health
    [[ "$CODE" == "$want" ]] && return 0
    sleep 4
  done
  return 1
}

# --- safety net: never leave the service broken ------------------------------------------------------
BROKEN=0
restore() {
  if (( BROKEN )); then
    echo
    echo "restoring the deployment (bash scripts/deploy.sh backend) ..."
    if bash "$ROOT/scripts/deploy.sh" backend >/dev/null 2>&1; then echo "restored"; else
      echo "WARNING: automatic restore failed, run: bash scripts/deploy.sh backend"
    fi
  fi
}
trap restore EXIT

set_table_env() {  # set_table_env <table name>: change TABLE_NAME, keep every other variable
  local merged
  merged="$(lam lambda get-function-configuration --function-name "$FUNCTION" \
    --query Environment.Variables --output json | "$PYBIN" -c 'import json,sys
v = json.load(sys.stdin); v["TABLE_NAME"] = sys.argv[1]; print(json.dumps({"Variables": v}))' "$1")"
  lam lambda update-function-configuration --function-name "$FUNCTION" --environment "$merged" >/dev/null
  lam lambda wait function-updated --function-name "$FUNCTION"
}
last_modified() { lam lambda get-function-configuration --function-name "$FUNCTION" --query LastModified --output text; }

# --- start ------------------------------------------------------------------------------------------
echo "FoundIt resilience tests against <FUNCTION_URL>"
echo "scenario B makes the API fail for about a minute or two; the deployment is restored afterwards."
if (( ASSUME_YES == 0 )); then
  read -r -p 'Continue? (y/N) ' answer
  [[ "$answer" == "y" || "$answer" == "Y" ]] || fail "cancelled, nothing was changed"
fi

step "Checking credentials"
check_profile "$LAMBDA_PROFILE" "Start Lab and paste fresh CLI credentials"
check_profile "$DDB_PROFILE" "check its access key (aws configure --profile $DDB_PROFILE)"

call GET /health
expect_code "service is healthy before the tests" 200
[[ "$CODE" == "200" ]] || fail "the deployment is not healthy: run bash scripts/deploy.sh first"

# ======================================================================================================
echo
echo "=== A. Persistence ==============================================================="
TITLE="Uji persistensi $(date +%H%M%S)"
call POST /items "{\"title\":\"$TITLE\",\"type\":\"found\",\"location\":\"Uji resilience\",\"contact\":\"Pos satpam\"}"
expect_code "A1 create a report" 201
ID="$(json_get itemId)"
TOKEN="$(json_get ownerToken)"
[[ -n "$ID" && -n "$TOKEN" ]] || fail "could not read itemId/ownerToken from the create response"

call GET "/items/$ID"
expect_code "A2 report is readable" 200

before="$(last_modified)"
note "redeploying the Lambda (new code upload and configuration, so new execution environments) ..."
if bash "$ROOT/scripts/deploy.sh" backend >/dev/null 2>&1; then
  ok "A3 Lambda redeployed with deploy.sh backend"
else
  bad "A3 Lambda redeployed with deploy.sh backend" "deploy.sh failed"
fi
after="$(last_modified)"
if [[ "$before" != "$after" ]]; then ok "A4 function LastModified changed" "a new version is live"; else bad "A4 function LastModified changed" "unchanged"; fi
wait_for_health 200 || true

call GET "/items/$ID"
expect_code "A5 report still exists after the redeploy" 200
if [[ "$(json_get title)" == "$TITLE" ]]; then ok "A6 data is identical after the redeploy" "title matches"; else bad "A6 data is identical after the redeploy" "title differs"; fi

call PUT "/items/$ID" '{"status":"claimed"}' "X-Owner-Token: $TOKEN"
expect_code "A7 owner token still works after the redeploy" 200

stored="$(ddb dynamodb get-item --table-name "$TABLE" --key "{\"itemId\":{\"S\":\"$ID\"}}" --output json)"
if grep -q "$ID" <<<"$stored"; then ok "A8 item is stored in DynamoDB" "found by itemId"; else bad "A8 item is stored in DynamoDB" "not found"; fi
expect_has "A9 only the token hash is stored" "$stored" "ownerTokenHash"
if grep -q -- "$TOKEN" <<<"$stored"; then bad "A10 plain owner token is not stored" "token found in DynamoDB"; else ok "A10 plain owner token is not stored" "absent from the item"; fi
expect_has "A11 expiry is set for the TTL feature" "$stored" "expiresAt"

# ======================================================================================================
echo
echo "=== B. Failure: the database becomes unavailable =================================="
start_ms=$(( ($(date +%s) - 5) * 1000 ))
note "pointing the Lambda at a table that does not exist ..."
set_table_env "${TABLE}_missing_for_test"
BROKEN=1
wait_for_health 500 || true

call GET /health
expect_code "B1 /health reports the failure" 500
expect_has "B2 /health says status error" "$BODY" "error"
expect_lacks "B3 /health leaks no internals" "$BODY" "traceback|arn:|ResourceNotFound|dynamodb|${TABLE}"

call GET /items
expect_code "B4 GET /items fails with a server error" 500
expect_has "B5 GET /items returns the generic message" "$BODY" "internal server error"
expect_lacks "B6 GET /items leaks no internals" "$BODY" "traceback|arn:|ResourceNotFound|dynamodb|${TABLE}"

call POST /items '{"title":"x","type":"lost","location":"y","contact":"z"}'
expect_code "B7 POST /items fails with a server error" 500

call POST /items '{"type":"lost"}'
expect_code "B8 invalid input is still rejected (no database needed)" 400
call GET /nope
expect_code "B9 unknown routes still answer" 404

found=0
for i in 1 2 3 4 5 6; do
  # The CLI pages through the results and prints one count per page (often "0" for pages without a
  # match), so add the numbers up.
  found="$( { MSYS_NO_PATHCONV=1 lam logs filter-log-events --log-group-name "/aws/lambda/$FUNCTION" \
    --filter-pattern 'unhandled' --start-time "$start_ms" --query 'length(events)' --output text 2>/dev/null || true; } \
    | awk '{ s += $1 } END { print s + 0 }')"
  [[ "$found" =~ ^[0-9]+$ ]] || found=0
  (( found > 0 )) && break
  sleep 5
done
if (( found > 0 )); then ok "B10 the error is recorded in CloudWatch Logs" "$found event(s)"; else bad "B10 the error is recorded in CloudWatch Logs" "no log event found"; fi

# ======================================================================================================
echo
echo "=== C. Recovery ==============================================================="
t0=$(date +%s)
note "restoring with deploy.sh backend ..."
if bash "$ROOT/scripts/deploy.sh" backend >/dev/null 2>&1; then
  BROKEN=0
  ok "C1 deploy.sh backend restores the service" "$(( $(date +%s) - t0 )) seconds"
else
  bad "C1 deploy.sh backend restores the service" "deploy.sh failed"
fi
wait_for_health 200 || true
call GET /health
expect_code "C2 /health is healthy again" 200

call GET "/items/$ID"
expect_code "C3 data written before the failure is intact" 200
if [[ "$(json_get status)" == "claimed" ]]; then ok "C4 the earlier update survived too" "status=claimed"; else bad "C4 the earlier update survived too" "status=$(json_get status)"; fi

call POST /items '{"title":"x","type":"lost","location":"y","contact":"z"}'
expect_code "C5 writes work again" 201
TMP_ID="$(json_get itemId)"; TMP_TOKEN="$(json_get ownerToken)"

# --- cleanup of the test data --------------------------------------------------------------------------
call DELETE "/items/$ID" "" "X-Owner-Token: $TOKEN"
expect_code "C6 cleanup: delete the persistence test report" 200
if [[ -n "$TMP_ID" ]]; then
  call DELETE "/items/$TMP_ID" "" "X-Owner-Token: $TMP_TOKEN"
  expect_code "C7 cleanup: delete the recovery test report" 200
fi

echo
echo "passed: $PASS  failed: $FAILED"
(( FAILED == 0 ))
