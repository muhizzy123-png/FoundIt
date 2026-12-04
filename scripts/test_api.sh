#!/usr/bin/env bash
# End-to-end API test against the deployed Function URL (CRUD + owner-token authorization).
#
#   bash scripts/test_api.sh https://<function-url-id>.lambda-url.us-east-1.on.aws
#   bash scripts/test_api.sh            # looks the URL up with the AWS CLI (profile "default")
#
# Optional moderation test (needs the same value the Lambda was deployed with).
# ADMIN_KEY or TEST_ADMIN_KEY is picked up from the shell or from the git-ignored .env file:
#   TEST_ADMIN_KEY=<ADMIN_KEY> bash scripts/test_api.sh
#
# Creates throw-away items and deletes them again. Exits non-zero if any check fails.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Reads ADMIN_KEY (and a few other settings) from the git-ignored .env file if it exists.
# shellcheck source=scripts/load_env.sh
source "$ROOT/scripts/load_env.sh"
# The admin test reuses ADMIN_KEY from .env unless TEST_ADMIN_KEY is given explicitly.
TEST_ADMIN_KEY="${TEST_ADMIN_KEY:-${ADMIN_KEY:-}}"

BASE="${1:-}"
if [[ -z "$BASE" ]]; then
  BASE="$(aws --profile "${LAMBDA_PROFILE:-default}" --region "${AWS_REGION:-us-east-1}" \
    lambda get-function-url-config --function-name "${FUNCTION_NAME:-LostFoundHandler}" \
    --query FunctionUrl --output text)" || { echo "usage: $0 <function-url>" >&2; exit 2; }
fi
BASE="${BASE%/}"

PY=""
for candidate in python python3 py; do
  if command -v "$candidate" >/dev/null 2>&1; then PY="$candidate"; break; fi
done
[[ -n "$PY" ]] || { echo "python not found (used to read JSON)" >&2; exit 2; }

pass=0; fail=0
CODE=""; BODY=""; HDR=""

# req METHOD PATH [JSON_BODY]  -> sets CODE and BODY. Set HDR="Name: value" for one extra header.
req() {
  local method="$1" path="$2" data="${3:-}" out
  local args=(-s -m 20 -w '\n%{http_code}' -X "$method")
  if [[ -n "$HDR" ]]; then args+=(-H "$HDR"); fi
  if [[ -n "$data" ]]; then args+=(-H 'Content-Type: application/json' -d "$data"); fi
  out="$(curl "${args[@]}" "$BASE$path")"
  CODE="${out##*$'\n'}"
  BODY="${out%$'\n'*}"
  HDR=""
}

json_get() {  # json_get '<json>' key
  "$PY" -c 'import json,sys; print(json.loads(sys.argv[1]).get(sys.argv[2], ""))' "$1" "$2" 2>/dev/null
}

ok()  { printf 'PASS  %-50s %s\n' "$1" "$2"; pass=$((pass + 1)); }
bad() { printf 'FAIL  %-50s %s\n' "$1" "$2"; fail=$((fail + 1)); }

check() {  # check "label" expected_code
  if [[ "$CODE" == "$2" ]]; then ok "$1" "HTTP $CODE"
  else bad "$1" "expected $2, got $CODE: $BODY"; fi
}

check_field() {  # check_field "label" '<json>' key expected
  local actual; actual="$(json_get "$2" "$3")"
  if [[ "$actual" == "$4" ]]; then ok "$1" "$3=$actual"
  else bad "$1" "$3 expected $4, got $actual"; fi
}

check_absent() {  # check_absent "label" '<text>' needle   (the text must NOT contain needle)
  if grep -qi "$3" <<<"$2"; then bad "$1" "response contains '$3'"; else ok "$1" "no '$3'"; fi
}

echo "Testing $BASE"
echo

# --- health ---------------------------------------------------------------------------------------
req GET /health;                                                  check "GET /health" 200

# --- create + token issuance ------------------------------------------------------------------------
req POST /items '{"title":"Dompet hitam","type":"lost","location":"Gedung C","contact":"08123456789","description":"Ada KTM"}'
check "POST /items (valid)" 201
ID="$(json_get "$BODY" itemId)"; TOKEN="$(json_get "$BODY" ownerToken)"
check_field "created item starts as open" "$BODY" status open
[[ -n "$ID" && -n "$TOKEN" ]] || { echo "no itemId/ownerToken returned, stopping"; exit 1; }
check_absent "create response hides the token hash" "$BODY" ownerTokenHash
check_absent "create response hides expiresAt" "$BODY" expiresAt

req POST /items '{"title":"Kunci motor","type":"found","location":"Parkiran","contact":"0812"}'
ID2="$(json_get "$BODY" itemId)"; TOKEN2="$(json_get "$BODY" ownerToken)"
if [[ -n "$TOKEN2" && "$TOKEN2" != "$TOKEN" ]]; then ok "each item gets its own token" "ok"
else bad "each item gets its own token" "second token missing or identical"; fi

# --- validation -------------------------------------------------------------------------------------
req POST /items '{"type":"lost","location":"Gedung C","contact":"08123456789"}'
check "POST /items (missing title)" 400
req POST /items '{"title":"X","type":"stolen","location":"A","contact":"B"}'
check "POST /items (bad type)" 400
req POST /items '{"title":"X","type":"lost","location":"A","contact":"B","ownerToken":"x"}'
check "POST /items (client-supplied token)" 400
req POST /items 'not json';                                       check "POST /items (invalid JSON)" 400

# --- reads are public and never expose secrets ----------------------------------------------------------
req GET /items;                                                   check "GET /items" 200
check_absent "list hides tokens" "$BODY" ownerToken
req GET '/items?status=open';                                     check "GET /items?status=open" 200
req GET '/items?status=bogus';                                    check "GET /items?status=bogus" 400
req GET "/items/$ID";                                             check "GET /items/{id}" 200
check_absent "get hides tokens" "$BODY" ownerToken
check_absent "get hides expiresAt" "$BODY" expiresAt

# --- update requires the owner token -----------------------------------------------------------------
req PUT "/items/$ID" '{"status":"claimed"}';                      check "PUT without token" 401
HDR="X-Owner-Token: wrong-token" req PUT "/items/$ID" '{"status":"claimed"}'
check "PUT with a wrong token" 403
HDR="X-Owner-Token: $TOKEN2" req PUT "/items/$ID" '{"status":"claimed"}'
check "PUT with another item's token" 403
req GET "/items/$ID";                                             check_field "item untouched after rejected updates" "$BODY" status open

HDR="X-Owner-Token: $TOKEN" req PUT "/items/$ID" '{"status":"claimed"}'
check "PUT with the owner token" 200
check_field "status is now claimed" "$BODY" status claimed
check_absent "update response hides the token hash" "$BODY" ownerTokenHash
HDR="X-Owner-Token: $TOKEN" req PUT "/items/$ID" '{"status":"bogus"}'
check "PUT with owner token (bad status)" 400
HDR="X-Owner-Token: $TOKEN" req PUT "/items/$ID" '{"ownerTokenHash":"x"}'
check "PUT cannot set ownerTokenHash" 400
HDR="X-Owner-Token: $TOKEN" req PUT "/items/$ID" '{"itemId":"x"}'
check "PUT cannot set itemId" 400
req GET "/items/$ID";                                             check_field "update persisted" "$BODY" status claimed

# --- delete requires the owner token -----------------------------------------------------------------
req DELETE "/items/$ID";                                          check "DELETE without token" 401
HDR="X-Owner-Token: wrong-token" req DELETE "/items/$ID";         check "DELETE with a wrong token" 403
HDR="X-Owner-Token: $TOKEN2" req DELETE "/items/$ID";             check "DELETE with another item's token" 403
req GET "/items/$ID";                                             check "item survives rejected deletes" 200
HDR="X-Owner-Token: $TOKEN" req DELETE "/items/$ID";              check "DELETE with the owner token" 200
req GET "/items/$ID";                                             check "GET /items/{id} after delete" 404
HDR="X-Owner-Token: $TOKEN" req DELETE "/items/$ID";              check "DELETE again" 404
req GET /items/not-a-uuid;                                        check "GET /items/not-a-uuid" 404

req GET /moderator;                                               check "GET /moderator without a key" 401
HDR="X-Admin-Key: wrong-admin-key" req GET /moderator;            check "GET /moderator with a wrong key" 403

# --- optional: moderation with the admin key ---------------------------------------------------------------
if [[ -n "${TEST_ADMIN_KEY:-}" ]]; then
  HDR="X-Admin-Key: $TEST_ADMIN_KEY" req GET /moderator;          check "GET /moderator with the admin key" 200
  HDR="X-Admin-Key: wrong-admin-key" req DELETE "/items/$ID2";    check "DELETE with a wrong admin key" 401
  HDR="X-Admin-Key: $TEST_ADMIN_KEY" req DELETE "/items/$ID2";    check "DELETE with the admin key" 200
else
  HDR="X-Owner-Token: $TOKEN2" req DELETE "/items/$ID2";          check "cleanup: DELETE second item" 200
  echo "SKIP  admin key tests (set TEST_ADMIN_KEY to run them)"
fi

# --- routing -----------------------------------------------------------------------------------------------
req GET /nope;                                                    check "GET /nope" 404
req PATCH /items;                                                 check "PATCH /items" 405

echo
echo "passed: $pass  failed: $fail"
(( fail == 0 ))
