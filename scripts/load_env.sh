# Sourced by deploy.sh and test_api.sh:   source "$ROOT/scripts/load_env.sh"
#
# Loads KEY=VALUE lines from <repo>/.env (git-ignored) if the file exists.
#   - The file is parsed, never executed, so it cannot run commands.
#   - Only the keys listed in ALLOWED_ENV_KEYS are read; anything else is ignored.
#   - A variable already set in your shell wins over the same key in .env.
#   - Supported: comments (#), blank lines, optional "export ", quotes around the value, CRLF.
#
# Override the file location with ENV_FILE=/path/to/file.

ALLOWED_ENV_KEYS=" ADMIN_KEY TEST_ADMIN_KEY LAMBDA_PROFILE DDB_PROFILE AWS_REGION TABLE_NAME FUNCTION_NAME TTL_DAYS "

load_env() {
  local file="${ENV_FILE:-${ROOT:-.}/.env}" line key val loaded=""
  [[ -f "$file" ]] || return 0

  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    if [[ "$line" =~ ^[[:space:]]*(#|$) ]]; then continue; fi
    if [[ "$line" =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*=(.*)$ ]]; then
      key="${BASH_REMATCH[2]}"
      val="${BASH_REMATCH[3]}"
      val="${val#"${val%%[![:space:]]*}"}"      # trim leading spaces
      val="${val%"${val##*[![:space:]]}"}"      # trim trailing spaces
      if [[ "$val" == \"*\" || "$val" == \'*\' ]]; then val="${val:1:${#val}-2}"; fi
      if [[ "$ALLOWED_ENV_KEYS" != *" $key "* ]]; then continue; fi
      if [[ -n "${!key+x}" ]]; then continue; fi   # the shell wins
      export "$key=$val"
      loaded="$loaded $key"
    fi
  done < "$file"

  if [[ -n "$loaded" ]]; then
    echo "loaded from .env:$loaded"
  fi
  return 0
}

load_env
