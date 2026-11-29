#!/usr/bin/env bash
# Tests for scripts/secrets-policy-check.sh against throwaway git repos.
# Usage: scripts/secrets-policy-check-test.sh
# shellcheck disable=SC2016  # workflow fixtures contain literal ${{ }} expressions
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
check="${here}/secrets-policy-check.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

passed=0
failed=0
ok() { passed=$((passed + 1)); printf 'ok   %s\n' "$1"; }
not_ok() { failed=$((failed + 1)); printf 'FAIL %s\n' "$1"; [[ -z "${2:-}" ]] || printf '     %s\n' "$2"; }

fixture() { # -> path of a new clean repo that passes the policy
  local d
  d="$(mktemp -d "${tmp}/repo.XXXXXX")"
  mkdir -p "${d}/op"
  git -C "${d}" init -q
  printf '# refs\nTZ=op://NasApps/nas-apps-local/TZ\n' >"${d}/op/local.env"
  printf 'hello\n' >"${d}/README.md"
  git -C "${d}" add -A
  printf '%s' "${d}"
}

expect() { # expect <name> <want-rc> <want-substring> <repo>
  local rc=0 out
  out="$(bash "${check}" "$4" 2>&1)" || rc=$?
  if [[ ${rc} -eq $2 && "${out}" == *"$3"* ]]; then ok "$1"; else not_ok "$1" "rc=${rc} out=${out}"; fi
}

r="$(fixture)"
expect "clean repo passes" 0 "secrets policy: ok" "${r}"

r="$(fixture)"
retired="dotenv""x"
printf 'run %s here\n' "${retired}" >>"${r}/README.md"
git -C "${r}" add -A
expect "retired tool mention fails" 1 "retired env tooling" "${r}"

r="$(fixture)"
printf 'DOTENV_PUBLIC''_KEY_LOCAL=abc\n' >"${r}/notes.txt"
git -C "${r}" add -A
expect "retired key variable fails" 1 "retired env tooling" "${r}"

r="$(fixture)"
printf 'DOTENV_PRIVATE''_KEY_LOCAL=demo-private-key-value\n' >"${r}/leak.txt"
git -C "${r}" add -A
rc=0
out="$(bash "${check}" "${r}" 2>&1)" || rc=$?
if [[ ${rc} -eq 1 && "${out}" == *"leak.txt:1:DOTENV_PRIVATE_KEY"* && "${out}" != *demo-private-key-value* ]]; then
  ok "retired key hit is reported without its value"
else
  not_ok "retired key hit is reported without its value" "rc=${rc}"
fi

r="$(fixture)"
printf 'A=1\n' >"${r}/.env.local"
git -C "${r}" add -f .env.local
expect "tracked .env.local fails" 1 "tracked env or key file: .env.local" "${r}"

r="$(fixture)"
printf 'A=1\n' >"${r}/.env.example"
git -C "${r}" add -f .env.example
expect "tracked .env.example is allowed" 0 "secrets policy: ok" "${r}"

r="$(fixture)"
printf 'TS_AUTHKEY=supersecretvalue\n' >>"${r}/op/local.env"
git -C "${r}" add -A
rc=0
out="$(bash "${check}" "${r}" 2>&1)" || rc=$?
if [[ ${rc} -eq 1 && "${out}" == *"TS_AUTHKEY is not an op://NasApps reference"* && "${out}" != *supersecretvalue* ]]; then
  ok "literal value fails without printing it"
else
  not_ok "literal value fails without printing it" "rc=${rc}"
fi

r="$(fixture)"
printf 'TZ=op://NasApps/nas-apps-prod/TZ\n' >"${r}/op/dev.env"
git -C "${r}" add -A
expect "wrong item for environment fails" 1 "must reference item nas-apps-dev" "${r}"

r="$(fixture)"
printf 'TZ=op://NasApps/nas-apps-local/TZ\n' >>"${r}/op/local.env"
git -C "${r}" add -A
expect "duplicate name fails" 1 "TZ is listed twice" "${r}"

r="$(fixture)"
rm "${r}/op/local.env"
git -C "${r}" add -A
expect "missing op/local.env fails" 1 "op/local.env is missing" "${r}"

r="$(fixture)"
mkdir -p "${r}/.github/workflows"
printf 'jobs:\n  a:\n    steps:\n      - run: echo\n        env:\n          T: ${{ secrets.OP_SERVICE_ACCOUNT_TOKEN }}\n          G: ${{ secrets.GITHUB_TOKEN }}\n' >"${r}/.github/workflows/ci.yml"
git -C "${r}" add -A
expect "allowed workflow secrets pass" 0 "secrets policy: ok" "${r}"

r="$(fixture)"
mkdir -p "${r}/.github/workflows"
printf 'jobs:\n  a:\n    steps:\n      - run: echo\n        env:\n          T: ${{ secrets.TS_AUTHKEY }}\n' >"${r}/.github/workflows/ci.yml"
git -C "${r}" add -A
expect "other workflow secret fails" 1 "secrets.TS_AUTHKEY" "${r}"

r="$(fixture)"
printf 'op run --no-masking -- x\n' >"${r}/run.sh"
git -C "${r}" add -A
expect "--no-masking fails" 1 "masking turned off" "${r}"

r="$(fixture)"
printf '.env\n.env.keys\n' >"${r}/.gitignore"
git -C "${r}" add -A
expect ".gitignore may name the key file" 0 "secrets policy: ok" "${r}"

r="$(fixture)"
printf 'targets:\n  plex:\n    - url: http://plex:32400\n      token: demo-literal-plex-token\n' >"${r}/autoscan.yml"
git -C "${r}" add -A
rc=0
out="$(bash "${check}" "${r}" 2>&1)" || rc=$?
if [[ ${rc} -eq 1 && "${out}" == *"literal secret value in config: autoscan.yml:4 token"* && "${out}" != *demo-literal-plex-token* ]]; then
  ok "literal YAML token fails without printing it"
else
  not_ok "literal YAML token fails without printing it" "rc=${rc}"
fi

r="$(fixture)"
printf '# authentication:\n#   username: autoscan\n#   password: demo-commented-password\n' >"${r}/conf.yml.tpl"
git -C "${r}" add -A
rc=0
out="$(bash "${check}" "${r}" 2>&1)" || rc=$?
if [[ ${rc} -eq 1 && "${out}" == *"conf.yml.tpl:3 password"* && "${out}" != *demo-commented-password* ]]; then
  ok "commented literal password fails without printing it"
else
  not_ok "commented literal password fails without printing it" "rc=${rc}"
fi

r="$(fixture)"
printf 'services:\n  a:\n    environment:\n      - TS_AUTHKEY=demo-literal-authkey\n' >"${r}/docker-compose.yml"
git -C "${r}" add -A
expect "literal compose env secret fails" 1 "docker-compose.yml:4 authkey" "${r}"

r="$(fixture)"
cat >"${r}/ok.yml" <<'YML'
token: {{ op://NasApps/nas-apps-local/AUTOSCAN_PLEX_TOKEN }}
# password: {{ op://NasApps/nas-apps-local/AUTOSCAN_WEBHOOK_PASSWORD }}
api_key: "${API_KEY}"
APP_KEY: ${SPEEDTEST_APP_KEY}
secret: <your secret here>
password:
jobs:
  secrets-policy:
    name: Secrets policy
      - TS_AUTHKEY=${TS_AUTHKEY}
YML
git -C "${r}" add -A
expect "references, variables and placeholders pass" 0 "secrets policy: ok" "${r}"

expect "this repository passes" 0 "secrets policy: ok" "${here}/.."

printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
[[ ${failed} -eq 0 ]]
