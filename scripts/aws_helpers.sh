# Shared helpers for deploy.sh and deploy_frontend.sh (sourced, not run).
# Expects REGION, LAMBDA_PROFILE and DDB_PROFILE to be set by the caller before the helpers are used.

# A flaky connection can drop single AWS calls ("Connection was closed before we received a valid
# response"). Let the CLI retry more before giving up; the scripts are safe to re-run too.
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
    --query "DistributionList.Items[?Comment=='FoundIt frontend'].DomainName | [0]" --output text 2>/dev/null || true)"
  if [[ -n "$domain" && "$domain" != "None" ]]; then
    origins="https://$domain,http://localhost:5173"
  fi
  echo "AllowOrigins=$origins,AllowMethods=GET,POST,PUT,DELETE,AllowHeaders=content-type,x-owner-token,x-admin-key,MaxAge=3600"
}
