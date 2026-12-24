#!/usr/bin/env bash
# Tests for how manage.sh picks and checks the env file (ENV_TOOL, --env-file).
# Runs a copy of the repo scripts with stub docker and op CLIs; never calls the real ones.
# Usage: scripts/manage-test.sh
set -euo pipefail
unset LOG_LEVEL ENV_TOOL COMPOSE_PROJECT_NAME

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

passed=0
failed=0
check() { # check <name> <expected-rc> <text in output> [<text not in output>]
  if [[ ${rc} -eq $2 && "${out}" == *"$3"* && (-z "${4:-}" || "${out}" != *"$4"*) ]]; then
    passed=$((passed + 1))
    printf 'ok   %s\n' "$1"
  else
    failed=$((failed + 1))
    printf 'FAIL %s\n     rc=%s out=%s\n' "$1" "${rc}" "${out}"
  fi
}

mkdir -p "${tmp}/bin" "${tmp}/repo/scripts" "${tmp}/repo/op"
repo="${tmp}/repo"
cp "${root}/manage.sh" "${repo}/"
cp "${root}/scripts/"{utils,config,with-secrets}.sh "${repo}/scripts/"
printf 'services: {}\n' >"${repo}/docker-compose.yml"

printf '#!/usr/bin/env bash\nexit 0\n' >"${tmp}/bin/docker"
# Stub op: "whoami" fails when STUB_SIGNED_OUT=1
cat >"${tmp}/bin/op" <<'EOF'
#!/usr/bin/env bash
[[ "$1" != "whoami" || "${STUB_SIGNED_OUT:-0}" != 1 ]]
EOF
chmod +x "${tmp}/bin/docker" "${tmp}/bin/op"

refs="${tmp}/refs.env"
printf 'DUMMY=op://Vault/item/DUMMY\n' >"${refs}"
plain="${tmp}/plain.env"
printf 'DUMMY=dummy\n' >"${plain}"

run() { # run [VAR=value...] <manage.sh args...> ; sets rc, out
  local vars=()
  while [[ "$1" == *=* && "$1" != -* ]]; do
    vars+=("$1")
    shift
  done
  rc=0
  out="$(env PATH="${tmp}/bin:${PATH}" WITH_SECRETS_OP="${tmp}/bin/op" "${vars[@]}" \
    bash "${repo}/manage.sh" "$@" 2>&1)" || rc=$?
}

# ENV_TOOL=none: --env-file is refused before anything runs (op/local.env does not exist yet)
run ENV_TOOL=none deploy --dry-run --env-file "${plain}"
check "none refuses --env-file PATH" 3 "--env-file cannot be used with ENV_TOOL=none" "Would execute"
run ENV_TOOL=none deploy --dry-run --env-file="${plain}"
check "none refuses --env-file=PATH" 3 "--env-file cannot be used with ENV_TOOL=none" "Would execute"
run ENV_TOOL=none deploy --dry-run --env-file=
check "none refuses an empty --env-file=" 3 "--env-file requires a value" "Would execute"
run ENV_TOOL=none prod deploy --dry-run
check "none refuses an environment argument" 3 "Unknown option: deploy" "Would execute"

# ENV_TOOL=none: no env file is needed, and none is reported
run ENV_TOOL=none deploy --dry-run
check "none runs without an env file" 0 "Would execute: docker compose -f" "nvironment file"

# ENV_TOOL=op: the loader's own message and exit code come through
run deploy --dry-run
check "op without the default env file exits 4" 4 "env file not found or unreadable: ${repo}/op/local.env"
run deploy --dry-run --env-file "${plain}"
check "op with an env file without refs exits 3" 3 "has no op:// references"
run WITH_SECRETS_OP=no-such-op-binary deploy --dry-run --env-file "${refs}"
check "op missing exits 2" 2 "is not installed"
run STUB_SIGNED_OUT=1 deploy --dry-run --env-file "${refs}"
check "op signed out exits 1" 1 "is not signed in"

# ENV_TOOL=op: the chosen file reaches the loader
run deploy --dry-run --env-file "${refs}"
check "op passes --env-file to the loader" 0 "with-secrets.sh --env-file $(printf '%q' "${refs}") -- docker compose"
cp "${refs}" "${repo}/op/local.env"
run deploy --dry-run
check "op defaults to op/local.env" 0 "with-secrets.sh --env-file $(printf '%q' "${repo}/op/local.env") -- docker compose"

run ENV_TOOL=bogus deploy --dry-run
check "an invalid ENV_TOOL exits 3" 3 "Invalid ENV_TOOL setting: bogus"

printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
[[ ${failed} -eq 0 ]]
