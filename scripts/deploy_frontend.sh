#!/usr/bin/env bash
# Idempotent deploy of the FoundIt frontend (AWS Learner Lab): private S3 bucket + CloudFront (HTTPS).
#
#   bash scripts/deploy.sh            # backend first (creates the Function URL)
#   bash scripts/deploy_frontend.sh   # then this
#
# Steps (safe to re-run; a re-run uploads the new build and invalidates the CloudFront cache):
#   1. Read the Function URL of the deployed Lambda and build the frontend against it.
#   2. Create a private S3 bucket (all public access blocked) and upload frontend/dist.
#   3. Create a CloudFront origin access control + distribution in front of the bucket.
#   4. Allow only that distribution to read the bucket.
#   5. Wait until CloudFront is deployed, then restrict the API's CORS to the new site.
#
# The bucket stays private: only CloudFront can read it. The site is served over HTTPS at
# https://<id>.cloudfront.net. Needs Node.js (npm) and the Learner Lab profile (LAMBDA_PROFILE).
#
# Settings can live in the git-ignored .env file like in deploy.sh. Optional:
#   WAIT_MINUTES=20   how long to wait for CloudFront (it usually needs 5-15 minutes)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# shellcheck source=scripts/load_env.sh
source "$ROOT/scripts/load_env.sh"

REGION="${AWS_REGION:-us-east-1}"
LAMBDA_PROFILE="${LAMBDA_PROFILE:-default}"
DDB_PROFILE="${DDB_PROFILE:-iam}"
FUNCTION="${FUNCTION_NAME:-LostFoundHandler}"
WAIT_MINUTES="${WAIT_MINUTES:-20}"
COMMENT="FoundIt frontend"          # also how deploy.sh finds the distribution for CORS
OAC_NAME="foundit-oac"
CACHE_POLICY_ID="658327ea-f89d-4fab-a63d-7e88639e58f6"   # AWS managed policy "CachingOptimized"

# shellcheck source=scripts/aws_helpers.sh
source "$ROOT/scripts/aws_helpers.sh"

command -v npm >/dev/null 2>&1 || fail "npm not found (install Node.js 20 or newer)"
[[ -f frontend/package.json ]] || fail "frontend/package.json not found (run from the repo)"
[[ "$WAIT_MINUTES" =~ ^[0-9]+$ ]] || fail "WAIT_MINUTES must be a whole number"

step "Checking credentials"
check_profile "$LAMBDA_PROFILE" "Start Lab and paste fresh CLI credentials"

ACCOUNT_ID="$(lam sts get-caller-identity --query Account --output text)"
# Bucket names are global. A hash of the account id keeps it unique without putting the id in the name.
SUFFIX="$(printf '%s' "$ACCOUNT_ID" | sha256sum | cut -c1-10)"
BUCKET="${FRONTEND_BUCKET:-foundit-web-$SUFFIX}"

# --- 1. build ---------------------------------------------------------------------------------------
step "Building the frontend"
API_URL="$(lam lambda get-function-url-config --function-name "$FUNCTION" --query FunctionUrl --output text 2>/dev/null || true)"
if [[ -z "$API_URL" || "$API_URL" == "None" ]]; then
  fail "no Function URL for $FUNCTION: run 'bash scripts/deploy.sh' first"
fi
API_URL="${API_URL%/}"
if [[ ! -d frontend/node_modules ]]; then
  ( cd frontend && npm install --no-audit --no-fund )
fi
# A variable in the environment wins over frontend/.env.local, so the build always targets this API.
( cd frontend && VITE_API_URL="$API_URL" npm run build )
[[ -f frontend/dist/index.html ]] || fail "build did not produce frontend/dist/index.html"

# --- 2. bucket --------------------------------------------------------------------------------------
step "S3 bucket (private)"
if [[ "$(lam s3api list-buckets --query "length(Buckets[?Name=='$BUCKET'])" --output text)" == "0" ]]; then
  if [[ "$REGION" == "us-east-1" ]]; then
    lam s3api create-bucket --bucket "$BUCKET" >/dev/null
  else
    lam s3api create-bucket --bucket "$BUCKET" \
      --create-bucket-configuration "LocationConstraint=$REGION" >/dev/null
  fi
  echo "bucket created"
else
  echo "bucket exists"
fi
lam s3api put-public-access-block --bucket "$BUCKET" --public-access-block-configuration \
  "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"
echo "public access blocked"

# Vite names its JS/CSS by content hash, so those can be cached for a year. index.html and the
# favicon keep their names and must be revalidated.
lam s3 sync frontend/dist "s3://$BUCKET" --delete --only-show-errors \
  --exclude "index.html" --exclude "favicon.svg" \
  --cache-control "public,max-age=31536000,immutable"
for page in index.html favicon.svg; do
  [[ -f "frontend/dist/$page" ]] && lam s3 cp "frontend/dist/$page" "s3://$BUCKET/$page" --only-show-errors \
    --cache-control "no-cache"
done
echo "uploaded frontend/dist"

# --- 3. CloudFront ----------------------------------------------------------------------------------
step "CloudFront"
OAC_ID="$(lam cloudfront list-origin-access-controls \
  --query "OriginAccessControlList.Items[?Name=='$OAC_NAME'].Id | [0]" --output text)"
if [[ -z "$OAC_ID" || "$OAC_ID" == "None" ]]; then
  OAC_ID="$(lam cloudfront create-origin-access-control --query OriginAccessControl.Id --output text \
    --origin-access-control-config \
    "Name=$OAC_NAME,Description=FoundIt frontend bucket,SigningProtocol=sigv4,SigningBehavior=always,OriginAccessControlOriginType=s3")"
  echo "origin access control created"
else
  echo "origin access control exists"
fi

DIST_ID="$(lam cloudfront list-distributions \
  --query "DistributionList.Items[?Comment=='$COMMENT'].Id | [0]" --output text)"
if [[ -z "$DIST_ID" || "$DIST_ID" == "None" ]]; then
  CONFIG="{
    \"CallerReference\": \"foundit-$(date +%s)\",
    \"Comment\": \"$COMMENT\",
    \"Enabled\": true,
    \"DefaultRootObject\": \"index.html\",
    \"PriceClass\": \"PriceClass_100\",
    \"Origins\": {\"Quantity\": 1, \"Items\": [{
      \"Id\": \"foundit-s3\",
      \"DomainName\": \"$BUCKET.s3.$REGION.amazonaws.com\",
      \"OriginAccessControlId\": \"$OAC_ID\",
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
  DIST_ID="$(lam cloudfront create-distribution --distribution-config "$CONFIG" \
    --query Distribution.Id --output text)"
  echo "distribution created"
else
  echo "distribution exists"
  lam cloudfront create-invalidation --distribution-id "$DIST_ID" --paths "/*" >/dev/null
  echo "cache invalidated"
fi
DOMAIN="$(lam cloudfront get-distribution --id "$DIST_ID" --query Distribution.DomainName --output text)"

# --- 4. bucket policy: only this distribution may read ---------------------------------------------
step "Bucket policy"
POLICY="{
  \"Version\": \"2012-10-17\",
  \"Statement\": [{
    \"Sid\": \"AllowFoundItCloudFrontRead\",
    \"Effect\": \"Allow\",
    \"Principal\": {\"Service\": \"cloudfront.amazonaws.com\"},
    \"Action\": \"s3:GetObject\",
    \"Resource\": \"arn:aws:s3:::$BUCKET/*\",
    \"Condition\": {\"StringEquals\": {\"AWS:SourceArn\": \"arn:aws:cloudfront::$ACCOUNT_ID:distribution/$DIST_ID\"}}
  }]
}"
lam s3api put-bucket-policy --bucket "$BUCKET" --policy "$POLICY"
echo "only the distribution can read the bucket"

# --- 5. wait, then lock the API's CORS to this site ---------------------------------------------------
step "Waiting for CloudFront (usually 5-15 minutes, Ctrl+C is safe: just rerun later)"
deadline=$(( $(date +%s) + WAIT_MINUTES * 60 ))
status=""
while :; do
  status="$(lam cloudfront get-distribution --id "$DIST_ID" --query Distribution.Status --output text)"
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
echo "Function URL now only accepts browsers from https://$DOMAIN (and the local dev server)"

step "Result"
echo "Site: https://$DOMAIN"
if [[ "$status" == "Deployed" ]]; then
  code="$(curl -s -m 20 -o /dev/null -w '%{http_code}' "https://$DOMAIN/" || true)"
  echo "GET / -> HTTP $code"
  pre="$(curl -s -m 20 -o /dev/null -w '%{http_code}' -X OPTIONS "$API_URL/items" \
    -H "Origin: https://$DOMAIN" -H "Access-Control-Request-Method: POST" \
    -H "Access-Control-Request-Headers: content-type,x-owner-token" || true)"
  echo "CORS preflight from the site -> HTTP $pre"
else
  echo "CloudFront is still deploying, so the site may not answer yet."
fi
