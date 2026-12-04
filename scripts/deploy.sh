#!/usr/bin/env bash
# Idempotent deploy for FoundIt (AWS Learner Lab).
#
#   bash scripts/deploy.sh
#
# Steps (safe to re-run):
#   1. Check both AWS profiles work.
#   2. Create the DynamoDB table LostFoundItems if missing   (IAM user profile).
#   3. Zip lambda/handler.py and create/update the Lambda     (Learner Lab profile, LabRole).
#   4. Create the public Function URL + its two permissions   (Learner Lab profile).
#   5. Print the Function URL and call GET /health.
#
# Why two profiles: in this lab the voclabs role (default) can deploy Lambda but not
# create DynamoDB tables; the IAM user (iam) can create tables but not Lambda functions.
#
# Override with env vars if your profile names differ:
#   LAMBDA_PROFILE=default  DDB_PROFILE=iam  bash scripts/deploy.sh
#
# Settings can also live in a git-ignored .env file in the repo root (see config/env.example):
#   ADMIN_KEY=<16+ characters>   enables moderation via the X-Admin-Key header
# A variable set in the shell wins over the same key in .env.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# Reads ADMIN_KEY (and a few other settings) from the git-ignored .env file if it exists.
# shellcheck source=scripts/load_env.sh
source "$ROOT/scripts/load_env.sh"

# A flaky connection can drop single AWS calls ("Connection was closed before we received a valid
# response"). Let the CLI retry more before giving up; the script itself is safe to re-run too.
export AWS_MAX_ATTEMPTS="${AWS_MAX_ATTEMPTS:-6}"
export AWS_RETRY_MODE="${AWS_RETRY_MODE:-standard}"

REGION="${AWS_REGION:-us-east-1}"
LAMBDA_PROFILE="${LAMBDA_PROFILE:-default}"
DDB_PROFILE="${DDB_PROFILE:-iam}"
TABLE="${TABLE_NAME:-LostFoundItems}"
FUNCTION="${FUNCTION_NAME:-LostFoundHandler}"
ROLE_NAME="LabRole"          # Learner Lab: IAM roles cannot be created, LabRole is used
RUNTIME="python3.12"

step() { printf '\n==> %s\n' "$*"; }
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# Short timeouts per attempt, so a dead connection is retried quickly instead of hanging for minutes.
AWS_TIMEOUTS=(--cli-connect-timeout 10 --cli-read-timeout 60)
NET_ERRORS="Connection was closed|Could not connect|timed out|Connection reset|EndpointConnectionError|SSL validation"

# aws_retry <profile> <aws args...>: like "aws", but a call that fails only because the connection
# dropped is repeated (up to 10 times). Any other error, or success, is returned right away with the
# same stdout, stderr and exit code a plain "aws" call would give.
aws_retry() {
  local profile="$1"; shift
  local errf out rc attempt
  errf="$(mktemp)"
  for attempt in 1 2 3 4 5 6 7 8 9 10; do
    rc=0
    out="$(aws "${AWS_TIMEOUTS[@]}" --profile "$profile" --region "$REGION" "$@" 2>"$errf")" || rc=$?
    if (( rc != 0 )) && grep -Eqi "$NET_ERRORS" "$errf" && (( attempt < 10 )); then
      sleep 2
      continue
    fi
    break
  done
  cat "$errf" >&2
  rm -f "$errf"
  [[ -n "$out" ]] && printf '%s
' "$out"
  return "$rc"
}
lam() { aws_retry "$LAMBDA_PROFILE" "$@"; }
ddb() { aws_retry "$DDB_PROFILE" "$@"; }

# exists <profile-function> <aws args...>: succeeds if the resource exists, fails if AWS says it does
# not (ResourceNotFoundException), and aborts on any other error (e.g. a dropped connection), so a
# network hiccup is never mistaken for "does not exist yet".
exists() {
  local out
  if out="$("$@" 2>&1)"; then return 0; fi
  if grep -q "ResourceNotFoundException" <<<"$out"; then return 1; fi
  fail "AWS call failed, not a missing resource: ${out}"
}

# --- python is only used to build the zip (no zip tool needed in Git Bash) --------------------
PY=""
for candidate in python python3 py; do
  if command -v "$candidate" >/dev/null 2>&1; then PY="$candidate"; break; fi
done
[[ -n "$PY" ]] || fail "python not found (needed to zip lambda/handler.py)"
[[ -f lambda/handler.py ]] || fail "lambda/handler.py not found (run from the repo)"

# --- optional moderation key ---------------------------------------------------------------------
# A request with header X-Admin-Key equal to ADMIN_KEY may edit or delete any item (see README).
# Allowed characters: letters, digits, - and _ (16+ characters). Keep the value out of the repo.
# NOTE: each deploy replaces the Lambda environment, so deploying without ADMIN_KEY set
#       turns moderation off.
ADMIN_KEY="${ADMIN_KEY:-}"
if [[ -n "$ADMIN_KEY" && ! "$ADMIN_KEY" =~ ^[A-Za-z0-9_-]{16,}$ ]]; then
  fail "ADMIN_KEY must be 16+ characters of letters, digits, - or _"
fi
# Reports expire TTL_DAYS days after the last activity (default 90; 0 = never). See handler.py.
TTL_DAYS="${TTL_DAYS:-90}"
[[ "$TTL_DAYS" =~ ^[0-9]+$ ]] || fail "TTL_DAYS must be a whole number of days (0 = never expire)"
ENV_ARG="Variables={TABLE_NAME=$TABLE,TTL_DAYS=$TTL_DAYS}"
if [[ -n "$ADMIN_KEY" ]]; then
  ENV_ARG="Variables={TABLE_NAME=$TABLE,TTL_DAYS=$TTL_DAYS,ADMIN_KEY=$ADMIN_KEY}"
fi

# CORS for browser clients, answered by the Function URL itself (the handler adds no CORS headers).
# Tighten AllowOrigins to the frontend's origin once it is hosted.
CORS_ARG="AllowOrigins=*,AllowMethods=GET,POST,PUT,DELETE,AllowHeaders=content-type,x-owner-token,x-admin-key,MaxAge=3600"

# --- 1. credentials ---------------------------------------------------------------------------
# A rejected key and an unreachable AWS look alike in the CLI output, so tell them apart: network
# errors are retried and reported as such, only a real auth error blames the credentials.
check_profile() {  # check_profile <profile> <fix hint>
  local profile="$1" hint="$2" out attempt
  for attempt in 1 2 3 4; do
    if out="$(aws "${AWS_TIMEOUTS[@]}" --profile "$profile" --region "$REGION" sts get-caller-identity         --query Arn --output text 2>&1)"; then
      echo "profile $profile: ok"
      return 0
    fi
    if grep -Eqi "Connection was closed|Could not connect|timed out|Connection reset|EndpointConnectionError|SSL" <<<"$out"; then
      echo "profile $profile: no connection to AWS (attempt $attempt/4), retrying..."
      sleep 3
      continue
    fi
    fail "profile '$profile' rejected: $hint ($out)"
  done
  fail "cannot reach AWS from this network (profile '$profile' is not the problem). Try another network or hotspot, turn off VPN, then rerun. Last error: $out"
}

step "Checking credentials"
check_profile "$LAMBDA_PROFILE" "Start Lab and paste fresh CLI credentials"
check_profile "$DDB_PROFILE" "check its access key (aws configure --profile $DDB_PROFILE)"

# --- 2. DynamoDB table -------------------------------------------------------------------------
step "DynamoDB table $TABLE"
if exists ddb dynamodb describe-table --table-name "$TABLE"; then
  echo "table exists"
else
  ddb dynamodb create-table \
    --table-name "$TABLE" \
    --attribute-definitions AttributeName=itemId,AttributeType=S \
    --key-schema AttributeName=itemId,KeyType=HASH \
    --billing-mode PAY_PER_REQUEST >/dev/null
  ddb dynamodb wait table-exists --table-name "$TABLE"
  echo "table created"
fi

# DynamoDB deletes items whose expiresAt (epoch seconds) has passed. Not fatal if the profile may not.
ttl_state="$(ddb dynamodb describe-time-to-live --table-name "$TABLE"   --query TimeToLiveDescription.TimeToLiveStatus --output text 2>/dev/null || echo UNKNOWN)"
case "$ttl_state" in
  ENABLED|ENABLING) echo "table TTL on expiresAt: enabled" ;;
  *)
    if ddb dynamodb update-time-to-live --table-name "$TABLE"         --time-to-live-specification "Enabled=true,AttributeName=expiresAt" >/dev/null 2>&1; then
      echo "table TTL on expiresAt: enabled"
    else
      echo "warning: could not enable TTL on $TABLE (the API still hides expired items)"
    fi
    ;;
esac

# --- 3. Lambda ---------------------------------------------------------------------------------
step "Lambda $FUNCTION"
ROLE_ARN="$(lam iam get-role --role-name "$ROLE_NAME" --query Role.Arn --output text)"
rm -f fn.zip
( cd lambda && "$PY" -m zipfile -c ../fn.zip handler.py )

if exists lam lambda get-function --function-name "$FUNCTION"; then
  lam lambda update-function-code --function-name "$FUNCTION" --zip-file fileb://fn.zip >/dev/null
  lam lambda wait function-updated --function-name "$FUNCTION"
  lam lambda update-function-configuration --function-name "$FUNCTION" \
    --environment "$ENV_ARG" >/dev/null
  lam lambda wait function-updated --function-name "$FUNCTION"
  echo "function updated"
else
  lam lambda create-function \
    --function-name "$FUNCTION" \
    --runtime "$RUNTIME" \
    --handler handler.lambda_handler \
    --role "$ROLE_ARN" \
    --timeout 10 \
    --environment "$ENV_ARG" \
    --zip-file fileb://fn.zip >/dev/null
  lam lambda wait function-active-v2 --function-name "$FUNCTION" 2>/dev/null \
    || lam lambda wait function-active --function-name "$FUNCTION"
  echo "function created"
fi
rm -f fn.zip

# --- 4. Function URL (public, AuthType NONE) ----------------------------------------------------
step "Function URL"
if ! exists lam lambda get-function-url-config --function-name "$FUNCTION"; then
  lam lambda create-function-url-config --function-name "$FUNCTION" --auth-type NONE \
    --cors "$CORS_ARG" >/dev/null
  echo "function url created"
else
  lam lambda update-function-url-config --function-name "$FUNCTION" --auth-type NONE \
    --cors "$CORS_ARG" >/dev/null
  echo "function url exists (CORS updated)"
fi
if [[ -z "$ADMIN_KEY" ]]; then
  echo "note: ADMIN_KEY not set, moderation (X-Admin-Key) is disabled"
fi

# The two permissions that make the URL callable without credentials.
# A repeat run returns ResourceConflictException, which is fine.
add_permission() {
  local out
  if out="$(lam lambda add-permission --function-name "$FUNCTION" "$@" 2>&1)"; then
    echo "permission added: $2"
  elif grep -q "ResourceConflictException" <<<"$out"; then
    echo "permission exists: $2"
  else
    fail "add-permission failed: $out"
  fi
}
add_permission --statement-id FunctionURLAllowPublicAccess \
  --action lambda:InvokeFunctionUrl --principal "*" --function-url-auth-type NONE
add_permission --statement-id FunctionURLAllowPublicInvoke \
  --action lambda:InvokeFunction --principal "*" --invoked-via-function-url

URL="$(lam lambda get-function-url-config --function-name "$FUNCTION" --query FunctionUrl --output text)"
URL="${URL%/}"

# Point the frontend (frontend/.env.local, git-ignored) at the deployed API.
if [[ -d frontend ]]; then
  printf 'VITE_API_URL=%s\n' "$URL" > frontend/.env.local
  echo "wrote frontend/.env.local"
fi

# --- 5. health check ----------------------------------------------------------------------------
step "Health check"
echo "Function URL: $URL"
ok=0
for attempt in 1 2 3 4 5 6; do
  body="$(curl -s -m 15 "$URL/health" || true)"
  if grep -q '"status": *"ok"' <<<"$body"; then ok=1; break; fi
  echo "attempt $attempt: $body"
  sleep 5
done
if (( ok )); then
  echo "OK: $body"
else
  fail "health check did not return ok (a new Function URL can take a few seconds; rerun the script)"
fi
