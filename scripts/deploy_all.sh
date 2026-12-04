#!/usr/bin/env bash
# One command for a fresh (or freshly reset) lab account: backend first, then the frontend.
#
#   bash scripts/deploy_all.sh
#
# Same as running "bash scripts/deploy.sh" and then "bash scripts/deploy_frontend.sh". The order
# matters because the frontend is built against the Function URL that deploy.sh creates. If the
# backend step fails the frontend step is skipped. Both scripts are idempotent, so after a failure
# (for example a dropped connection) just run this again.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

bash "$DIR/deploy.sh"
bash "$DIR/deploy_frontend.sh"
