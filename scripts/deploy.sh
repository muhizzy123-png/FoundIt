#!/usr/bin/env bash
# Idempotent deploy for FoundIt (AWS Learner Lab): backend and frontend in one script.
#
#   bash scripts/deploy.sh             backend, then frontend (fresh or reset lab account)
#   bash scripts/deploy.sh backend     only the backend (DynamoDB, Lambda, Function URL)
#   bash scripts/deploy.sh frontend    only the frontend (build, S3, CloudFront)
#   bash scripts/deploy.sh cleanup     DELETE everything this script created (asks first)
#   bash scripts/deploy.sh cleanup --dry-run   only list what cleanup would delete
#
# Backend (needs both AWS profiles):
#   1. Create the DynamoDB table LostFoundItems if missing and turn on its TTL (IAM user profile).
#   2. Zip lambda/handler.py and create/update the Lambda       (Learner Lab profile, LabRole).
#   3. Create the public Function URL, its CORS and its two permissions.
#   4. Write frontend/.env.local, print the Function URL and call GET /health.
# Frontend (needs the Learner Lab profile and Node.js):
#   5. Build frontend/ against the Function URL and upload it to a private S3 bucket.
#   6. Put CloudFront (HTTPS) in front of the bucket; only that distribution may read it.
#   7. Wait until CloudFront is deployed, then restrict the API's CORS to the new site.
#
# Why two profiles: in this lab the voclabs role (default) can deploy Lambda but not
# create DynamoDB tables; the IAM user (iam) can create tables but not Lambda functions.
#
# Override with env vars if your profile names differ:
#   LAMBDA_PROFILE=default  DDB_PROFILE=iam  bash scripts/deploy.sh
#
# Settings can also live in a git-ignored .env file in the repo root (see config/env.example):
#   ADMIN_KEY=<16+ characters>   enables moderation via the X-Admin-Key header
#   TTL_DAYS=90                  reports expire this many days after the last activity (0 = never)
# A variable set in the shell wins over the same key in .env.
#
# Every step is safe to re-run, so after a failure (for example a dropped connection) just run
# the script again.
set -euo pipefail

MODE="${1:-all}"
FLAG="${2:-}"
# FOUNDIT_LIB=1 source scripts/deploy.sh   loads the helper functions only (used by test_resilience.sh)
if [[ -n "${FOUNDIT_LIB:-}" ]]; then MODE=lib; FLAG=""; fi
case "$MODE" in
  all|backend|frontend|lib) ;;
  cleanup)
    case "$FLAG" in ""|--yes|--dry-run) ;; *) echo "usage: bash scripts/deploy.sh cleanup [--yes|--dry-run]" >&2; exit 2 ;; esac ;;
  *) echo "usage: bash scripts/deploy.sh [all|backend|frontend|cleanup]" >&2; exit 2 ;;
esac

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# Reads ADMIN_KEY (and a few other settings) from the git-ignored .env file if it exists.
# shellcheck source=scripts/load_env.sh
source "$ROOT/scripts/load_env.sh"

REGION="${AWS_REGION:-us-east-1}"
LAMBDA_PROFILE="${LAMBDA_PROFILE:-default}"
DDB_PROFILE="${DDB_PROFILE:-iam}"
TABLE="${TABLE_NAME:-LostFoundItems}"
FUNCTION="${FUNCTION_NAME:-LostFoundHandler}"
ROLE_NAME="LabRole"          # Learner Lab: IAM roles cannot be created, LabRole is used
RUNTIME="python3.12"
CF_COMMENT="FoundIt frontend"                           # how the distribution is found again
OAC_NAME="foundit-oac"
CACHE_POLICY_ID="658327ea-f89d-4fab-a63d-7e88639e58f6"  # AWS managed policy "CachingOptimized"
WAIT_MINUTES="${WAIT_MINUTES:-20}"                      # how long to wait for CloudFront
PYBIN=""
for c in python python3 py; do if command -v "$c" >/dev/null 2>&1; then PYBIN="$c"; break; fi; done

# --- helpers --------------------------------------------------------------------------------------

# A flaky connection can drop single AWS calls ("Connection was closed before we received a valid
# response"). Let the CLI retry more before giving up.
export AWS_MAX_ATTEMPTS="${AWS_MAX_ATTEMPTS:-6}"
export AWS_RETRY_MODE="${AWS_RETRY_MODE:-standard}"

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
  if [[ -n "$out" ]]; then printf '%s\n' "$out"; fi
  return "$rc"
}
lam() { aws_retry "$LAMBDA_PROFILE" "$@"; }
ddb() { aws_retry "$DDB_PROFILE" "$@"; }

# exists <function> <aws args...>: succeeds if the resource exists, fails if AWS says it does not
# (ResourceNotFoundException), and aborts on any other error (e.g. a dropped connection), so a
# network hiccup is never mistaken for "does not exist yet".
exists() {
  local out
  if out="$("$@" 2>&1)"; then return 0; fi
  if grep -q "ResourceNotFoundException" <<<"$out"; then return 1; fi
  fail "AWS call failed, not a missing resource: ${out}"
}

# check_profile <profile> <fix hint>: a rejected key and an unreachable AWS look alike in the CLI
# output, so tell them apart. Network errors are retried and reported as such; only a real auth
# error blames the credentials.
check_profile() {
  local profile="$1" hint="$2" out attempt
  for attempt in 1 2 3 4; do
    if out="$(aws "${AWS_TIMEOUTS[@]}" --profile "$profile" --region "$REGION" sts get-caller-identity --query Arn --output text 2>&1)"; then
      echo "profile $profile: ok"
      return 0
    fi
    if grep -Eqi "$NET_ERRORS|SSL" <<<"$out"; then
      echo "profile $profile: no connection to AWS (attempt $attempt/4), retrying..."
      sleep 3
      continue
    fi
    fail "profile '$profile' rejected: $hint ($out)"
  done
  fail "cannot reach AWS from this network (profile '$profile' is not the problem). Try another network or hotspot, turn off VPN, then rerun. Last error: $out"
}

# cors_arg: prints the --cors shorthand for the Function URL (browser clients; the handler adds no
# CORS headers itself). While a CloudFront distribution commented "FoundIt frontend" exists, only that
# site (plus the local dev server) may call the API; otherwise any origin may, which is also what a
# fresh lab account needs before the frontend is hosted.
cors_arg() {
  local domain origins="*"
  domain="$(lam cloudfront list-distributions \
    --query "DistributionList.Items[?Comment=='$CF_COMMENT'].DomainName | [0]" --output text 2>/dev/null || true)"
  if [[ -n "$domain" && "$domain" != "None" ]]; then
    origins="https://$domain,http://localhost:5173"
  fi
  echo "AllowOrigins=$origins,AllowMethods=GET,POST,PUT,DELETE,AllowHeaders=content-type,x-owner-token,x-admin-key,MaxAge=3600"
}

# ====================================================================================================
# Backend
# ====================================================================================================
deploy_backend() {
  # python is only used to build the zip (no zip tool needed in Git Bash)
  local PY="" candidate
  for candidate in python python3 py; do
    if command -v "$candidate" >/dev/null 2>&1; then PY="$candidate"; break; fi
  done
  [[ -n "$PY" ]] || fail "python not found (needed to zip lambda/handler.py)"
  [[ -f lambda/handler.py ]] || fail "lambda/handler.py not found (run from the repo)"

  # Optional moderation key: a request with header X-Admin-Key equal to ADMIN_KEY may edit or delete
  # any item (see README). Allowed characters: letters, digits, - and _ (16+ characters). Keep the
  # value out of the repo. Each deploy replaces the Lambda environment, so deploying without
  # ADMIN_KEY set turns moderation off.
  ADMIN_KEY="${ADMIN_KEY:-}"
  if [[ -n "$ADMIN_KEY" && ! "$ADMIN_KEY" =~ ^[A-Za-z0-9_-]{16,}$ ]]; then
    fail "ADMIN_KEY must be 16+ characters of letters, digits, - or _"
  fi
  # Reports expire TTL_DAYS days after the last activity (default 90; 0 = never). See handler.py.
  TTL_DAYS="${TTL_DAYS:-90}"
  [[ "$TTL_DAYS" =~ ^[0-9]+$ ]] || fail "TTL_DAYS must be a whole number of days (0 = never expire)"
  local env_arg="Variables={TABLE_NAME=$TABLE,TTL_DAYS=$TTL_DAYS}"
  if [[ -n "$ADMIN_KEY" ]]; then
    env_arg="Variables={TABLE_NAME=$TABLE,TTL_DAYS=$TTL_DAYS,ADMIN_KEY=$ADMIN_KEY}"
  fi

  step "Checking credentials"
  check_profile "$LAMBDA_PROFILE" "Start Lab and paste fresh CLI credentials"
  check_profile "$DDB_PROFILE" "check its access key (aws configure --profile $DDB_PROFILE)"

  # --- 1. DynamoDB table ---------------------------------------------------------------------------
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
  local ttl_state
  ttl_state="$(ddb dynamodb describe-time-to-live --table-name "$TABLE" \
    --query TimeToLiveDescription.TimeToLiveStatus --output text 2>/dev/null || echo UNKNOWN)"
  case "$ttl_state" in
    ENABLED|ENABLING) echo "table TTL on expiresAt: enabled" ;;
    *)
      if ddb dynamodb update-time-to-live --table-name "$TABLE" \
          --time-to-live-specification "Enabled=true,AttributeName=expiresAt" >/dev/null 2>&1; then
        echo "table TTL on expiresAt: enabled"
      else
        echo "warning: could not enable TTL on $TABLE (the API still hides expired items)"
      fi
      ;;
  esac

  # --- 2. Lambda -----------------------------------------------------------------------------------
  step "Lambda $FUNCTION"
  local role_arn
  role_arn="$(lam iam get-role --role-name "$ROLE_NAME" --query Role.Arn --output text)"
  rm -f fn.zip
  ( cd lambda && "$PY" -m zipfile -c ../fn.zip handler.py )

  if exists lam lambda get-function --function-name "$FUNCTION"; then
    lam lambda update-function-code --function-name "$FUNCTION" --zip-file fileb://fn.zip >/dev/null
    lam lambda wait function-updated --function-name "$FUNCTION"
    lam lambda update-function-configuration --function-name "$FUNCTION" \
      --environment "$env_arg" >/dev/null
    lam lambda wait function-updated --function-name "$FUNCTION"
    echo "function updated"
  else
    lam lambda create-function \
      --function-name "$FUNCTION" \
      --runtime "$RUNTIME" \
      --handler handler.lambda_handler \
      --role "$role_arn" \
      --timeout 10 \
      --environment "$env_arg" \
      --zip-file fileb://fn.zip >/dev/null
    lam lambda wait function-active-v2 --function-name "$FUNCTION" 2>/dev/null \
      || lam lambda wait function-active --function-name "$FUNCTION"
    echo "function created"
  fi
  rm -f fn.zip

  # --- 3. Function URL (public, AuthType NONE) -----------------------------------------------------
  step "Function URL"
  local cors
  cors="$(cors_arg)"
  case "$cors" in
    *AllowOrigins=\** ) echo "CORS: any origin (no hosted frontend yet)" ;;
    * ) echo "CORS: restricted to the hosted frontend" ;;
  esac
  if ! exists lam lambda get-function-url-config --function-name "$FUNCTION"; then
    lam lambda create-function-url-config --function-name "$FUNCTION" --auth-type NONE \
      --cors "$cors" >/dev/null
    echo "function url created"
  else
    lam lambda update-function-url-config --function-name "$FUNCTION" --auth-type NONE \
      --cors "$cors" >/dev/null
    echo "function url exists (CORS updated)"
  fi
  if [[ -z "$ADMIN_KEY" ]]; then
    echo "note: ADMIN_KEY not set, moderation (X-Admin-Key) is disabled"
  fi

  # The two permissions that make the URL callable without credentials.
  # A repeat run returns ResourceConflictException, which is fine.
  add_permission --statement-id FunctionURLAllowPublicAccess \
    --action lambda:InvokeFunctionUrl --principal "*" --function-url-auth-type NONE
  add_permission --statement-id FunctionURLAllowPublicInvoke \
    --action lambda:InvokeFunction --principal "*" --invoked-via-function-url

  local url
  url="$(lam lambda get-function-url-config --function-name "$FUNCTION" --query FunctionUrl --output text)"
  url="${url%/}"

  # Point the frontend (frontend/.env.local, git-ignored) at the deployed API.
  if [[ -d frontend ]]; then
    printf 'VITE_API_URL=%s\n' "$url" > frontend/.env.local
    echo "wrote frontend/.env.local"
  fi

  # --- 4. health check -----------------------------------------------------------------------------
  step "Health check"
  echo "Function URL: $url"
  local ok=0 body attempt
  for attempt in 1 2 3 4 5 6; do
    body="$(curl -s -m 15 "$url/health" || true)"
    if grep -q '"status": *"ok"' <<<"$body"; then ok=1; break; fi
    echo "attempt $attempt: $body"
    sleep 5
  done
  if (( ok )); then
    echo "OK: $body"
  else
    fail "health check did not return ok (a new Function URL can take a few seconds; rerun the script)"
  fi
}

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

# ====================================================================================================
# Frontend: private S3 bucket + CloudFront (HTTPS)
# ====================================================================================================
deploy_frontend() {
  command -v npm >/dev/null 2>&1 || fail "npm not found (install Node.js 20 or newer)"
  [[ -f frontend/package.json ]] || fail "frontend/package.json not found (run from the repo)"
  [[ "$WAIT_MINUTES" =~ ^[0-9]+$ ]] || fail "WAIT_MINUTES must be a whole number"

  step "Checking credentials"
  check_profile "$LAMBDA_PROFILE" "Start Lab and paste fresh CLI credentials"

  local account_id suffix bucket api_url
  account_id="$(lam sts get-caller-identity --query Account --output text)"
  # Bucket names are global. A hash of the account id keeps it unique without putting the id in the name.
  suffix="$(printf '%s' "$account_id" | sha256sum | cut -c1-10)"
  bucket="${FRONTEND_BUCKET:-foundit-web-$suffix}"

  # --- 5. build ------------------------------------------------------------------------------------
  step "Building the frontend"
  api_url="$(lam lambda get-function-url-config --function-name "$FUNCTION" --query FunctionUrl --output text 2>/dev/null || true)"
  if [[ -z "$api_url" || "$api_url" == "None" ]]; then
    fail "no Function URL for $FUNCTION: deploy the backend first (bash scripts/deploy.sh backend)"
  fi
  api_url="${api_url%/}"
  if [[ ! -d frontend/node_modules ]]; then
    ( cd frontend && npm install --no-audit --no-fund )
  fi
  # A variable in the environment wins over frontend/.env.local, so the build always targets this API.
  ( cd frontend && VITE_API_URL="$api_url" npm run build )
  [[ -f frontend/dist/index.html ]] || fail "build did not produce frontend/dist/index.html"

  step "S3 bucket (private)"
  if [[ "$(lam s3api list-buckets --query "length(Buckets[?Name=='$bucket'])" --output text)" == "0" ]]; then
    if [[ "$REGION" == "us-east-1" ]]; then
      lam s3api create-bucket --bucket "$bucket" >/dev/null
    else
      lam s3api create-bucket --bucket "$bucket" \
        --create-bucket-configuration "LocationConstraint=$REGION" >/dev/null
    fi
    echo "bucket created"
  else
    echo "bucket exists"
  fi
  lam s3api put-public-access-block --bucket "$bucket" --public-access-block-configuration \
    "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"
  echo "public access blocked"

  # Vite names its JS/CSS by content hash, so those can be cached for a year. index.html and the
  # favicon keep their names and must be revalidated.
  lam s3 sync frontend/dist "s3://$bucket" --delete --only-show-errors \
    --exclude "index.html" --exclude "favicon.svg" \
    --cache-control "public,max-age=31536000,immutable"
  local page
  for page in index.html favicon.svg; do
    if [[ -f "frontend/dist/$page" ]]; then
      lam s3 cp "frontend/dist/$page" "s3://$bucket/$page" --only-show-errors --cache-control "no-cache"
    fi
  done
  echo "uploaded frontend/dist"

  # --- 6. CloudFront -------------------------------------------------------------------------------
  step "CloudFront"
  local oac_id dist_id domain config policy
  oac_id="$(lam cloudfront list-origin-access-controls \
    --query "OriginAccessControlList.Items[?Name=='$OAC_NAME'].Id | [0]" --output text)"
  if [[ -z "$oac_id" || "$oac_id" == "None" ]]; then
    oac_id="$(lam cloudfront create-origin-access-control --query OriginAccessControl.Id --output text \
      --origin-access-control-config \
      "Name=$OAC_NAME,Description=FoundIt frontend bucket,SigningProtocol=sigv4,SigningBehavior=always,OriginAccessControlOriginType=s3")"
    echo "origin access control created"
  else
    echo "origin access control exists"
  fi

  dist_id="$(lam cloudfront list-distributions \
    --query "DistributionList.Items[?Comment=='$CF_COMMENT'].Id | [0]" --output text)"
  if [[ -z "$dist_id" || "$dist_id" == "None" ]]; then
    config="{
      \"CallerReference\": \"foundit-$(date +%s)\",
      \"Comment\": \"$CF_COMMENT\",
      \"Enabled\": true,
      \"DefaultRootObject\": \"index.html\",
      \"PriceClass\": \"PriceClass_100\",
      \"Origins\": {\"Quantity\": 1, \"Items\": [{
        \"Id\": \"foundit-s3\",
        \"DomainName\": \"$bucket.s3.$REGION.amazonaws.com\",
        \"OriginAccessControlId\": \"$oac_id\",
        \"S3OriginConfig\": {\"OriginAccessIdentity\": \"\"}
      }]},
      \"DefaultCacheBehavior\": {
        \"TargetOriginId\": \"foundit-s3\",
        \"ViewerProtocolPolicy\": \"redirect-to-https\",
        \"AllowedMethods\": {\"Quantity\": 2, \"Items\": [\"GET\", \"HEAD\"]},
        \"Compress\": true,
        \"CachePolicyId\": \"$CACHE_POLICY_ID\"
      }
    }"
    dist_id="$(lam cloudfront create-distribution --distribution-config "$config" \
      --query Distribution.Id --output text)"
    echo "distribution created"
  else
    echo "distribution exists"
    lam cloudfront create-invalidation --distribution-id "$dist_id" --paths "/*" >/dev/null
    echo "cache invalidated"
  fi
  domain="$(lam cloudfront get-distribution --id "$dist_id" --query Distribution.DomainName --output text)"

  step "Bucket policy"
  policy="{
    \"Version\": \"2012-10-17\",
    \"Statement\": [{
      \"Sid\": \"AllowFoundItCloudFrontRead\",
      \"Effect\": \"Allow\",
      \"Principal\": {\"Service\": \"cloudfront.amazonaws.com\"},
      \"Action\": \"s3:GetObject\",
      \"Resource\": \"arn:aws:s3:::$bucket/*\",
      \"Condition\": {\"StringEquals\": {\"AWS:SourceArn\": \"arn:aws:cloudfront::$account_id:distribution/$dist_id\"}}
    }]
  }"
  lam s3api put-bucket-policy --bucket "$bucket" --policy "$policy"
  echo "only the distribution can read the bucket"

  # --- 7. wait, then lock the API's CORS to this site ----------------------------------------------
  step "Waiting for CloudFront (usually 5-15 minutes, Ctrl+C is safe: just rerun later)"
  local deadline status=""
  deadline=$(( $(date +%s) + WAIT_MINUTES * 60 ))
  while :; do
    status="$(lam cloudfront get-distribution --id "$dist_id" --query Distribution.Status --output text)"
    [[ "$status" == "Deployed" ]] && break
    if (( $(date +%s) >= deadline )); then
      echo "still '$status' after $WAIT_MINUTES minutes: rerun this script later to finish"
      break
    fi
    echo "status: $status"
    sleep 20
  done

  step "API CORS"
  lam lambda update-function-url-config --function-name "$FUNCTION" --auth-type NONE \
    --cors "$(cors_arg)" >/dev/null
  echo "Function URL now only accepts browsers from https://$domain (and the local dev server)"

  step "Result"
  echo "Site: https://$domain"
  if [[ "$status" == "Deployed" ]]; then
    local code pre
    code="$(curl -s -m 20 -o /dev/null -w '%{http_code}' "https://$domain/" || true)"
    echo "GET / -> HTTP $code"
    pre="$(curl -s -m 20 -o /dev/null -w '%{http_code}' -X OPTIONS "$api_url/items" \
      -H "Origin: https://$domain" -H "Access-Control-Request-Method: POST" \
      -H "Access-Control-Request-Headers: content-type,x-owner-token" || true)"
    echo "CORS preflight from the site -> HTTP $pre"
  else
    echo "CloudFront is still deploying, so the site may not answer yet."
  fi
}

# ====================================================================================================
# Cleanup: delete everything this script created (run it AFTER the evidence and the demo video)
# ====================================================================================================
cleanup() {
  local dry=0 yes=0
  [[ "$FLAG" == "--dry-run" ]] && dry=1
  [[ "$FLAG" == "--yes" ]] && yes=1

  step "Checking credentials"
  check_profile "$LAMBDA_PROFILE" "Start Lab and paste fresh CLI credentials"
  check_profile "$DDB_PROFILE" "check its access key (aws configure --profile $DDB_PROFILE)"

  local account_id suffix bucket dist_id oac_id
  account_id="$(lam sts get-caller-identity --query Account --output text)"
  suffix="$(printf '%s' "$account_id" | sha256sum | cut -c1-10)"
  bucket="${FRONTEND_BUCKET:-foundit-web-$suffix}"
  dist_id="$(lam cloudfront list-distributions \
    --query "DistributionList.Items[?Comment=='$CF_COMMENT'].Id | [0]" --output text)"
  [[ "$dist_id" == "None" ]] && dist_id=""
  oac_id="$(lam cloudfront list-origin-access-controls \
    --query "OriginAccessControlList.Items[?Name=='$OAC_NAME'].Id | [0]" --output text)"
  [[ "$oac_id" == "None" ]] && oac_id=""

  local has_bucket=0 has_function=0 has_table=0 has_logs=0
  [[ "$(lam s3api list-buckets --query "length(Buckets[?Name=='$bucket'])" --output text)" != "0" ]] && has_bucket=1
  if exists lam lambda get-function --function-name "$FUNCTION"; then has_function=1; fi
  if exists ddb dynamodb describe-table --table-name "$TABLE"; then has_table=1; fi
  [[ "$(MSYS_NO_PATHCONV=1 lam logs describe-log-groups --log-group-name-prefix "/aws/lambda/$FUNCTION" \
    --query "length(logGroups)" --output text)" != "0" ]] && has_logs=1

  step "Found in this account"
  echo "CloudFront distribution : ${dist_id:-none}"
  echo "CloudFront origin access: ${oac_id:-none}"
  echo "S3 bucket               : $( ((has_bucket)) && echo "$bucket" || echo none)"
  echo "Lambda + Function URL   : $( ((has_function)) && echo "$FUNCTION" || echo none)"
  echo "DynamoDB table          : $( ((has_table)) && echo "$TABLE (all reports are deleted with it)" || echo none)"
  echo "CloudWatch log group    : $( ((has_logs)) && echo "/aws/lambda/$FUNCTION" || echo none)"

  if (( dry )); then
    echo
    echo "dry run: nothing was deleted."
    return 0
  fi
  if (( yes == 0 )); then
    echo
    read -r -p 'This permanently deletes the resources above. Type "hapus" to continue: ' answer
    [[ "$answer" == "hapus" ]] || fail "cancelled, nothing was deleted"
  fi

  # --- CloudFront: it must be disabled and fully deployed before it can be deleted ----------------
  if [[ -n "$dist_id" ]]; then
    step "CloudFront distribution"
    local cfg etag disabled
    cfg="$(lam cloudfront get-distribution-config --id "$dist_id")"
    etag="$(printf '%s' "$cfg" | "$PYBIN" -c 'import json,sys; print(json.load(sys.stdin)["ETag"])')"
    disabled="$(printf '%s' "$cfg" | "$PYBIN" -c 'import json,sys; d=json.load(sys.stdin)["DistributionConfig"]; d["Enabled"]=False; print(json.dumps(d))')"
    if [[ "$(printf '%s' "$cfg" | "$PYBIN" -c 'import json,sys; print(json.load(sys.stdin)["DistributionConfig"]["Enabled"])')" == "True" ]]; then
      lam cloudfront update-distribution --id "$dist_id" --if-match "$etag" --distribution-config "$disabled" >/dev/null
      echo "distribution disabled, waiting until it is deployed (5-15 minutes)..."
    fi
    local deadline=$(( $(date +%s) + 30 * 60 )) status
    while :; do
      status="$(lam cloudfront get-distribution --id "$dist_id" --query Distribution.Status --output text)"
      [[ "$status" == "Deployed" ]] && break
      (( $(date +%s) < deadline )) || fail "CloudFront is still '$status'; rerun cleanup later"
      echo "status: $status"
      sleep 20
    done
    etag="$(lam cloudfront get-distribution-config --id "$dist_id" --query ETag --output text)"
    lam cloudfront delete-distribution --id "$dist_id" --if-match "$etag"
    echo "distribution deleted"
  fi
  if [[ -n "$oac_id" ]]; then
    local oac_etag
    oac_etag="$(lam cloudfront get-origin-access-control --id "$oac_id" --query ETag --output text)"
    lam cloudfront delete-origin-access-control --id "$oac_id" --if-match "$oac_etag"
    echo "origin access control deleted"
  fi

  # --- S3 -----------------------------------------------------------------------------------------
  if (( has_bucket )); then
    step "S3 bucket"
    lam s3 rm "s3://$bucket" --recursive --only-show-errors
    lam s3api delete-bucket --bucket "$bucket"
    echo "bucket deleted"
  fi

  # --- Lambda, DynamoDB, logs ---------------------------------------------------------------------
  if (( has_function )); then
    step "Lambda"
    if exists lam lambda get-function-url-config --function-name "$FUNCTION"; then
      lam lambda delete-function-url-config --function-name "$FUNCTION"
      echo "function url deleted"
    fi
    lam lambda delete-function --function-name "$FUNCTION"
    echo "function deleted"
  fi
  if (( has_table )); then
    step "DynamoDB table"
    ddb dynamodb delete-table --table-name "$TABLE" >/dev/null
    ddb dynamodb wait table-not-exists --table-name "$TABLE"
    echo "table deleted"
  fi
  if (( has_logs )); then
    step "CloudWatch log group"
    MSYS_NO_PATHCONV=1 lam logs delete-log-group --log-group-name "/aws/lambda/$FUNCTION"
    echo "log group deleted"
  fi

  rm -f frontend/.env.local
  step "Done"
  echo "All FoundIt resources were deleted. Rebuild them any time with: bash scripts/deploy.sh"
}

# --- run ----------------------------------------------------------------------------------------------
if [[ "$MODE" == "all" || "$MODE" == "backend" ]]; then deploy_backend; fi
if [[ "$MODE" == "all" || "$MODE" == "frontend" ]]; then deploy_frontend; fi
if [[ "$MODE" == "cleanup" ]]; then cleanup; fi
