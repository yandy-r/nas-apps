#!/usr/bin/env bash
# Stop the stack with secrets from 1Password (op/local.env).
# sudo -E keeps the variables injected by op run.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

./scripts/with-secrets.sh -- sudo -E docker compose down --remove-orphans
