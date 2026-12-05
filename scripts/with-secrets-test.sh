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

# 4b. named LOG_LEVEL values (as exported by config.sh / manage.sh) work
lvl_ok=true
for lvl in DEBUG INFO WARN ERROR bogus 0; do
  run env LOG_LEVEL="${lvl}" WITH_SECRETS_OP="${stub}" "${loader}" --env-file "${refs}" -- printf alpha
  [[ ${rc} -eq 0 && "${out}" == alpha ]] || { lvl_ok=false; break; }
done
if [[ ${lvl_ok} == true ]]; then ok "named LOG_LEVEL values do not break the loader"; else not_ok "named LOG_LEVEL values do not break the loader" "LOG_LEVEL=${lvl} rc=${rc} out=${out}"; fi

# 4c. loader adds nothing to the command's output (stdout or stderr), even at DEBUG,
#     and passes the caller's LOG_LEVEL through
run env LOG_LEVEL=DEBUG WITH_SECRETS_OP="${stub}" "${loader}" --env-file "${refs}" -- bash -c 'printf "{\"a\":1}|%s" "$LOG_LEVEL"'
if [[ ${rc} -eq 0 && "${out}" == '{"a":1}|DEBUG' ]]; then
  ok "loader output stays clean for parsed commands"
else
  not_ok "loader output stays clean for parsed commands" "rc=${rc} out=${out}"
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

# 9. SECRETS_ENV_FILE sets the default env file
rm -f "${STUB_LOG}"
run env SECRETS_ENV_FILE="${refs}" WITH_SECRETS_OP="${stub}" "${loader}" -- true
if [[ ${rc} -eq 0 && "$(sed -n 2p "${STUB_LOG}" 2>/dev/null)" == "--env-file=${refs}" ]]; then
  ok "SECRETS_ENV_FILE sets default file"
else
  not_ok "SECRETS_ENV_FILE sets default file" "rc=${rc} out=${out}"
fi

# 10. the tracked op/local.env template is all references
run env WITH_SECRETS_OP="${stub}" "${loader}" --check --env-file "${here}/../op/local.env"
if [[ ${rc} -eq 0 ]] && ! grep -Ev '^(#|$|[A-Z][A-Z0-9_]*=op://)' "${here}/../op/local.env" >/dev/null; then
  ok "op/local.env holds only op:// references"
else
  not_ok "op/local.env holds only op:// references" "rc=${rc}"
fi

# --- inject mode --------------------------------------------------------------

tpl="${tmp}/conf.yml.tpl"
printf 'url: http://plex:32400\ntoken: {{ op://Vault/item/PLEX_TOKEN }}\n' >"${tpl}"
plain_tpl="${tmp}/plain.yml.tpl"
printf 'port: 3030\n' >"${plain_tpl}"

# 11. refs + signed in -> exec op inject with file mode 0600
rm -f "${STUB_LOG}"
run env WITH_SECRETS_OP="${stub}" "${loader}" --inject "${tpl}" --out "${tmp}/conf.yml"
expected="$(printf 'inject\n--in-file=%s\n--out-file=%s\n--file-mode=0600\n--force' "${tpl}" "${tmp}/conf.yml")"
if [[ ${rc} -eq 0 && -f "${STUB_LOG}" && "$(cat "${STUB_LOG}")" == "${expected}" ]]; then
  ok "--inject with refs runs op inject (mode 0600)"
else
  not_ok "--inject with refs runs op inject (mode 0600)" "rc=${rc} args=$(tr '\n' ' ' <"${STUB_LOG}" 2>/dev/null || true)"
fi

# 12. refs + op missing / signed out -> exit 2 / 1, nothing written
run env WITH_SECRETS_OP=no-such-op-binary "${loader}" --inject "${tpl}" --out "${tmp}/miss.yml"
i_missing=${rc}
rm -f "${STUB_LOG}"
run env STUB_SIGNED_OUT=1 WITH_SECRETS_OP="${stub}" "${loader}" --inject "${tpl}" --out "${tmp}/miss.yml"
i_out=${rc}
if [[ ${i_missing} -eq 2 && ${i_out} -eq 1 && ! -e "${tmp}/miss.yml" && ! -f "${STUB_LOG}" ]]; then
  ok "--inject fails fast when op is missing or signed out"
else
  not_ok "--inject fails fast when op is missing or signed out" "missing=${i_missing} signed-out=${i_out}"
fi

# 12b. unenclosed refs (op://vault/item/field) also go through op inject
unenc="${tmp}/unenclosed.yml.tpl"
printf 'password: op://Vault/item/PASSWORD\n' >"${unenc}"
rm -f "${STUB_LOG}"
run env WITH_SECRETS_OP="${stub}" "${loader}" --inject "${unenc}" --out "${tmp}/unenc.yml"
if [[ ${rc} -eq 0 && "$(head -1 "${STUB_LOG}" 2>/dev/null)" == inject && ! -e "${tmp}/unenc.yml" ]]; then
  ok "--inject treats unenclosed op:// refs as refs"
else
  not_ok "--inject treats unenclosed op:// refs as refs" "rc=${rc}"
fi

# 13. no refs -> plain copy with mode 0600, op never called
run env WITH_SECRETS_OP=no-such-op-binary "${loader}" --inject "${plain_tpl}" --out "${tmp}/plain.yml"
mode="$(stat -c %a "${tmp}/plain.yml" 2>/dev/null || stat -f %Lp "${tmp}/plain.yml" 2>/dev/null || true)"
if [[ ${rc} -eq 0 && "$(cat "${tmp}/plain.yml" 2>/dev/null)" == 'port: 3030' && "${mode}" == 600 ]]; then
  ok "--inject without refs copies the template (mode 0600)"
else
  not_ok "--inject without refs copies the template (mode 0600)" "rc=${rc} mode=${mode}"
fi

# 14. refuses a non-ignored output path inside the repo
inrepo="${here}/../with-secrets-test-render.yml"
run env WITH_SECRETS_OP="${stub}" "${loader}" --inject "${plain_tpl}" --out "${inrepo}"
if [[ ${rc} -eq 3 && "${out}" == *"not git-ignored"* && ! -e "${inrepo}" ]]; then
  ok "--inject refuses to write inside the repo unless git-ignored"
else
  not_ok "--inject refuses to write inside the repo unless git-ignored" "rc=${rc} out=${out}"
fi
rm -f "${inrepo}"

# 15. a git-ignored path inside the repo is allowed
ignored="${here}/../with-secrets-test.rendered.yml"
run env WITH_SECRETS_OP="${stub}" "${loader}" --inject "${plain_tpl}" --out "${ignored}"
if [[ ${rc} -eq 0 && -f "${ignored}" ]]; then
  ok "--inject writes to a git-ignored path inside the repo"
else
  not_ok "--inject writes to a git-ignored path inside the repo" "rc=${rc} out=${out}"
fi
rm -f "${ignored}"

# 16. argument errors: --inject without --out (3), missing template (4), extra command (3)
run "${loader}" --inject "${tpl}"
a1=${rc}
run "${loader}" --inject "${tmp}/missing.tpl" --out "${tmp}/x.yml"
a2=${rc}
run "${loader}" --inject "${tpl}" --out "${tmp}/x.yml" -- echo hi
a3=${rc}
if [[ ${a1} -eq 3 && ${a2} -eq 4 && ${a3} -eq 3 ]]; then
  ok "--inject argument errors"
else
  not_ok "--inject argument errors" "no-out=${a1} missing=${a2} extra-cmd=${a3}"
fi

# 17. --inject --check runs checks only
rm -f "${STUB_LOG}"
run env WITH_SECRETS_OP="${stub}" "${loader}" --inject "${tpl}" --out "${tmp}/chk.yml" --check
if [[ ${rc} -eq 0 && ! -f "${STUB_LOG}" && ! -e "${tmp}/chk.yml" ]]; then
  ok "--inject --check writes nothing"
else
  not_ok "--inject --check writes nothing" "rc=${rc}"
fi

# 18. the tracked autoscan template takes every secret from 1Password
autoscan="${here}/../op/autoscan.yml.tpl"
bad="$(grep -nE '(token|password):' "${autoscan}" | grep -vE '(token|password): \{\{ op://NasApps/nas-apps-local/[A-Z][A-Z0-9_]* \}\}$' | cut -d: -f1 || true)"
run env WITH_SECRETS_OP="${stub}" "${loader}" --check --inject "${autoscan}" --out "${tmp}/autoscan.yml"
# Every {{ ... }} tag (comments included: op inject reads them) must be a complete ref.
badtag="$(grep -noE '\{\{[^}]*\}\}' "${autoscan}" | grep -vE ':\{\{ op://NasApps/nas-apps-local/[A-Z][A-Z0-9_]* \}\}$' | cut -d: -f1 || true)"
if [[ ${rc} -eq 0 && -z "${bad}" && -z "${badtag}" ]] && grep -q '{{ op://' "${autoscan}"; then
  ok "op/autoscan.yml.tpl secrets are op:// references"
else
  not_ok "op/autoscan.yml.tpl secrets are op:// references" "rc=${rc} lines=${bad} tags=${badtag}"
fi

printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
[[ ${failed} -eq 0 ]]
