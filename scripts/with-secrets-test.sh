#!/usr/bin/env bash
# Tests for scripts/with-secrets.sh. Uses a stub op CLI; never calls the real one.
# Usage: scripts/with-secrets-test.sh
# shellcheck disable=SC2016  # single-quoted $VARS are meant to expand in child shells
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
loader="${here}/with-secrets.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

passed=0
failed=0
ok() { passed=$((passed + 1)); printf 'ok   %s\n' "$1"; }
not_ok() { failed=$((failed + 1)); printf 'FAIL %s\n' "$1"; [[ -z "${2:-}" ]] || printf '     %s\n' "$2"; }

# Stub op: records its args; "whoami" fails when STUB_SIGNED_OUT=1; "run" then
# runs the command after "--" (without resolving any references).
stub="${tmp}/op-stub"
cat >"${stub}" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == "whoami" ]]; then
  [[ "${STUB_SIGNED_OUT:-0}" == 1 ]] && exit 1
  exit 0
fi
printf '%s\n' "$@" >"${STUB_LOG}"
if [[ "$1" == "run" ]]; then
  while [[ $# -gt 0 && "$1" != "--" ]]; do shift; done
  shift
  exec "$@"
fi
exit 0
EOF
chmod +x "${stub}"
export STUB_LOG="${tmp}/op-args"

refs="${tmp}/refs.env"
printf '# comment\nTS_AUTHKEY=op://Vault/item/TS_AUTHKEY\nTZ="op://Vault/item/TZ"\n' >"${refs}"
plain="${tmp}/plain.env"
printf '# comment\n\nPLAIN_A=alpha\n' >"${plain}"

run() { # run <name-of-output-var-prefix> args... ; sets rc, out
  rc=0
  out="$("$@" 2>&1)" || rc=$?
}

# 1. refs + op signed in -> exec op run --env-file=<file> -- cmd
rm -f "${STUB_LOG}"
run env WITH_SECRETS_OP="${stub}" "${loader}" --env-file "${refs}" -- echo hi
expected="$(printf 'run\n--env-file=%s\n--\necho\nhi' "${refs}")"
if [[ ${rc} -eq 0 && -f "${STUB_LOG}" && "$(cat "${STUB_LOG}")" == "${expected}" ]]; then
  ok "refs + signed in runs op run --env-file"
else
  not_ok "refs + signed in runs op run --env-file" "rc=${rc} args=$(tr '\n' ' ' <"${STUB_LOG}" 2>/dev/null || true)"
fi

# 2. refs + op missing -> exit 2, clear message, command not run
run env WITH_SECRETS_OP=no-such-op-binary "${loader}" --env-file "${refs}" -- touch "${tmp}/ran"
if [[ ${rc} -eq 2 && "${out}" == *"not installed"* && ! -e "${tmp}/ran" ]]; then
  ok "refs + op missing fails fast (exit 2)"
else
  not_ok "refs + op missing fails fast (exit 2)" "rc=${rc} out=${out}"
fi

# 3. refs + op signed out -> exit 1, clear message, command not run
rm -f "${STUB_LOG}"
run env STUB_SIGNED_OUT=1 WITH_SECRETS_OP="${stub}" "${loader}" --env-file "${refs}" -- touch "${tmp}/ran"
if [[ ${rc} -eq 1 && "${out}" == *"not signed in"* && ! -e "${tmp}/ran" && ! -f "${STUB_LOG}" ]]; then
  ok "refs + op signed out fails fast (exit 1)"
else
  not_ok "refs + op signed out fails fast (exit 1)" "rc=${rc} out=${out}"
fi

# 4. no refs -> exit 3, command not run, op never called (plain env files are retired)
rm -f "${STUB_LOG}"
run env WITH_SECRETS_OP="${stub}" "${loader}" --env-file "${plain}" -- touch "${tmp}/ran"
if [[ ${rc} -eq 3 && "${out}" == *"no op:// references"* && "${out}" == *"ENV_TOOL=none"* &&
  ! -e "${tmp}/ran" && ! -f "${STUB_LOG}" ]]; then
  ok "no refs fails (plain env files are not supported)"
else
  not_ok "no refs fails (plain env files are not supported)" "rc=${rc} out=${out}"
fi

# 5. the command's exit code comes back through op run
run env WITH_SECRETS_OP="${stub}" "${loader}" --env-file "${refs}" -- bash -c 'exit 7'
if [[ ${rc} -eq 7 ]]; then ok "propagates the command's exit code"; else not_ok "propagates the command's exit code" "rc=${rc}"; fi

# 6. missing env file -> exit 4
run "${loader}" --env-file "${tmp}/missing.env" -- true
if [[ ${rc} -eq 4 && "${out}" == *"not found"* ]]; then ok "missing env file exits 4"; else not_ok "missing env file exits 4" "rc=${rc} out=${out}"; fi

# 7. no command -> exit 3
run env WITH_SECRETS_OP="${stub}" "${loader}" --env-file "${refs}"
if [[ ${rc} -eq 3 ]]; then ok "no command exits 3"; else not_ok "no command exits 3" "rc=${rc}"; fi

# 8. --check: ok when signed in, 2 when op missing, 3 with no refs, op run never called
rm -f "${STUB_LOG}"
run env WITH_SECRETS_OP="${stub}" "${loader}" --check --env-file "${refs}"
c1=${rc}
run env WITH_SECRETS_OP=no-such-op-binary "${loader}" --check --env-file "${refs}"
c2=${rc}
run env WITH_SECRETS_OP="${stub}" "${loader}" --check --env-file "${plain}"
c3=${rc}
if [[ ${c1} -eq 0 && ${c2} -eq 2 && ${c3} -eq 3 && ! -f "${STUB_LOG}" ]]; then
  ok "--check reports without running anything"
else
  not_ok "--check reports without running anything" "signed-in=${c1} missing=${c2} plain=${c3}"
fi

# 9. --help prints header without removed options or script body
run "${loader}" --help
if [[ ${rc} -eq 0 && "${out}" == *"Usage:"* && "${out}" == *"op/local.env"* &&
  "${out}" != *"SECRETS_ENV_FILE"* && "${out}" != *"set -euo pipefail"* ]]; then
  ok "--help prints clean usage"
else
  not_ok "--help prints clean usage" "rc=${rc} out=${out}"
fi

# 10. SECRETS_ENV_FILE is ignored (default op/local.env is used) and --env-file= is rejected
fake_repo="${tmp}/repo"
mkdir -p "${fake_repo}/scripts" "${fake_repo}/op"
cp "${loader}" "${fake_repo}/scripts/with-secrets.sh"
cp "${refs}" "${fake_repo}/op/local.env"
rm -f "${STUB_LOG}"
run env SECRETS_ENV_FILE="${plain}" WITH_SECRETS_OP="${stub}" "${fake_repo}/scripts/with-secrets.sh" -- true
if [[ ${rc} -eq 0 && "$(sed -n 2p "${STUB_LOG}" 2>/dev/null)" == "--env-file=${fake_repo}/op/local.env" ]]; then
  ok "SECRETS_ENV_FILE is ignored"
else
  not_ok "SECRETS_ENV_FILE is ignored" "rc=${rc} out=${out}"
fi

rm -f "${STUB_LOG}"
run env WITH_SECRETS_OP="${stub}" "${fake_repo}/scripts/with-secrets.sh" --check --env-file="${plain}"
if [[ ${rc} -eq 3 && "${out}" == *"unknown option: --env-file="* && ! -f "${STUB_LOG}" ]]; then
  ok "--env-file= is rejected with exit 3"
else
  not_ok "--env-file= is rejected with exit 3" "rc=${rc} out=${out}"
fi

printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
[[ ${failed} -eq 0 ]]
