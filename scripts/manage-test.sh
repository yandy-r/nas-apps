#!/usr/bin/env bash
# Tests for how manage.sh picks and checks the env file (ENV_TOOL, --env-file) and
# for the compose commands it runs, including from paths with spaces.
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

# Stub docker: logs each call to STUB_LOG as [arg][arg]..., and prints one name for
# the two compose queries whose output manage.sh reads
cat >"${tmp}/bin/docker" <<'EOF'
#!/usr/bin/env bash
{ printf '[%s]' "$@"; echo; } >>"${STUB_LOG:-/dev/null}"
if [[ -n "${STUB_FAIL:-}" ]]; then
  for arg in "$@"; do
    if [[ "${arg}" == "${STUB_FAIL}" ]]; then
      echo "[op] stub marker" >&2
      echo "stub docker error: ${STUB_FAIL} blew up" >&2
      exit "${STUB_FAIL_CODE:-42}"
    fi
  done
fi
if [[ -n "${STUB_SLEEP:-}" ]]; then
  for arg in "$@"; do
    if [[ "${arg}" == "${STUB_SLEEP}" ]]; then
      trap 'printf "stub interrupted %s\n" "${STUB_SLEEP}" >>"${STUB_LOG:-/dev/null}"; exit 130' INT
      printf 'stub sleeping %s\n' "${STUB_SLEEP}" >>"${STUB_LOG:-/dev/null}"
      for _ in $(seq 1 30); do sleep 1; done
    fi
  done
fi
[[ " $* " == *" config --images "* ]] && echo stub-image
if [[ " $* " == *" --status running "* ]]; then
  if [[ "${STUB_PS_WARN:-0}" == 1 ]]; then
    echo 'time="2026-12-26T00:00:00Z" level=warning msg="obsolete"' >&2
    echo 'WARN[0000] The "FOO" variable is not set.' >&2
  fi
  [[ "${STUB_NO_RUNNING:-0}" != 1 ]] && echo stub-container
fi
[[ "$1" == stats ]] && printf 'CONTAINER   CPU %%\nstub-container   0.50%%\n'
exit 0
EOF
# Stub op: "whoami" fails when STUB_SIGNED_OUT=1; "run" runs the command after --
cat >"${tmp}/bin/op" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == run ]]; then
  [[ -f "${2#--env-file=}" && "$3" == -- ]] || exit 1
  exec "${@:4}"
fi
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
run ENV_TOOL=none deploy --dry-run --env-file=
check "--env-file= is rejected" 3 "Unknown option: --env-file=" "Would execute"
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

# Paths with spaces: every command passes them to docker as one argument
spaced="${tmp}/a b/it's here"
mkdir -p "${spaced}"
cp -r "${repo}" "${spaced}/repo"
cp "${repo}/docker-compose.yml" "${spaced}/other file.yml"
repo="${spaced}/repo"

# Like run, but out is the compose calls after validation, one per line, without the
# common "compose -f FILE -p PROJECT" start. A call with another start is kept whole.
run_logged() { # run_logged <compose file> <run args...>
  local file="$1"
  shift
  : >"${tmp}/log"
  run STUB_LOG="${tmp}/log" COMPOSE_PROJECT_NAME=proj "$@"
  [[ ${rc} -eq 0 ]] || return 0
  out="$(grep '^\[compose\]' "${tmp}/log" | grep -vxF -e '[compose][version]' -e "[compose][-f][${file}][config]" || true)"
  out="${out//"[compose][-f][${file}][-p][proj]"/}"
}
check_calls() { # check_calls <name> <expected call>...
  local name="$1" want
  shift
  want="$(printf '%s\n' "$@")"
  [[ "${out}" == "${want}" ]] || rc="${rc} (calls differ)"
  if [[ "${rc}" == 0 ]]; then
    passed=$((passed + 1))
    printf 'ok   %s\n' "${name}"
  else
    failed=$((failed + 1))
    printf 'FAIL %s\n     rc=%s out=%s\n' "${name}" "${rc}" "${out}"
  fi
}

ps_call='[ps][--all][--format][table {{.Name}}\t{{.Status}}\t{{.Ports}}]'
up_call='[up][-d][--remove-orphans]'
for tool in op none; do
  t="ENV_TOOL=${tool}"
  default="${repo}/docker-compose.yml"
  run_logged "${default}" "${t}" REMOVE_ORPHANS=true RECREATE_CONTAINERS=auto PULL_BEFORE_START=true deploy
  check_calls "${tool}: deploy from a path with spaces" '[pull]' "${up_call}" "${ps_call}"
  run_logged "${default}" "${t}" pull
  check_calls "${tool}: pull from a path with spaces" '[pull]'
  run_logged "${default}" "${t}" stop --yes -t 5
  check_calls "${tool}: stop from a path with spaces" '[stop][--timeout][5]' "${ps_call}"
  run_logged "${default}" "${t}" REMOVE_ORPHANS=true RECREATE_CONTAINERS=always PULL_BEFORE_START=true rebuild --yes -t 5
  check_calls "${tool}: rebuild from a path with spaces" \
    '[pull]' '[stop][--timeout][5]' "${up_call}[--force-recreate]" "${ps_call}"
  run_logged "${default}" "${t}" delete --yes --force
  check_calls "${tool}: delete from a path with spaces" '[kill]' '[rm][-s][-f][-v]'
  run_logged "${default}" "${t}" prune --yes --force
  check_calls "${tool}: prune from a path with spaces" '[kill]' '[rm][-s][-f]' '[config][--images]'
  run_logged "${default}" "${t}" status --stats
  check_calls "${tool}: status from a path with spaces" "${ps_call}" '[ps][--format][{{.Name}}][--status][running]'
  run_logged "${spaced}/other file.yml" "${t}" pull --compose "${spaced}/other file.yml"
  check_calls "${tool}: --compose with spaces" '[pull]'
done

# Service lists: commas, spaces and empty entries separate names
run_logged "${repo}/docker-compose.yml" ENV_TOOL=none pull --services 'one, two,,three'
check_calls "--services passes each name as one argument" '[pull][one][two][three]'

# Only separators select nothing: refuse instead of targeting every service
run ENV_TOOL=none pull --services ','
check "--services with only separators exits 3" 3 "requires at least one service name" "Would execute"
run ENV_TOOL=none pull --service ',,,'
check "--service with only separators exits 3" 3 "requires at least one service name" "Would execute"

# The dry run prints a command that can be pasted into a shell
run ENV_TOOL=none COMPOSE_PROJECT_NAME=proj pull --dry-run --service one
check "dry run quotes a path with spaces" 0 \
  "Would execute: docker compose -f $(printf '%q' "${repo}/docker-compose.yml") -p proj pull one"

# Failed compose commands show Docker's error without --verbose, with the real exit code
run STUB_FAIL=stop STUB_FAIL_CODE=42 ENV_TOOL=none stop --yes
check "failed stop shows Docker's error" 1 "stub docker error: stop blew up"
run STUB_FAIL=stop STUB_FAIL_CODE=42 ENV_TOOL=none stop --yes
check "failed stop is not hidden at debug level" 1 "Service stop failed"
run STUB_FAIL=kill STUB_FAIL_CODE=42 ENV_TOOL=none delete --yes --force
check "failed kill shows Docker's error" 1 "stub docker error: kill blew up"
run STUB_FAIL=rm STUB_FAIL_CODE=42 ENV_TOOL=none delete --yes
check "failed rm shows Docker's error" 1 "stub docker error: rm blew up"
run STUB_FAIL=pull STUB_FAIL_CODE=42 ENV_TOOL=none pull
check "failed pull shows Docker's error and exit code" 1 "Failed to pull images (exit code: 42)"
run STUB_FAIL=pull STUB_FAIL_CODE=42 ENV_TOOL=none pull
check "failed pull streams Docker's error" 1 "stub docker error: pull blew up"
run STUB_FAIL=up STUB_FAIL_CODE=42 ENV_TOOL=none PULL_BEFORE_START=false deploy
check "failed up shows Docker's error and exit code" 1 "Failed to start services (exit code: 42)"
run STUB_FAIL=up STUB_FAIL_CODE=42 ENV_TOOL=none PULL_BEFORE_START=false deploy
check "failed up streams Docker's error" 1 "stub docker error: up blew up"
# The pull/start timeouts still fire under timeout --foreground
run STUB_SLEEP=pull STUB_LOG="${tmp}/log" PULL_TIMEOUT=1 ENV_TOOL=none pull
check "pull still times out" 1 "Image pull timed out after 1 seconds"
run STUB_SLEEP=up STUB_LOG="${tmp}/log" START_TIMEOUT=1 PULL_BEFORE_START=false ENV_TOOL=none deploy
check "up still times out" 1 "Service startup timed out after 1 seconds"

# Ctrl-C (SIGINT to manage.sh's process group, as a terminal sends it) reaches
# the stub docker during pull and up, and manage.sh exits 130 promptly instead
# of running the stub's 30s sleep to the end. Background shells inherit SIGINT
# ignored, so env --default-signal restores the terminal disposition first.
run_interrupted() { # run_interrupted <sleep-arg> <manage.sh args...>; sets rc, out
  local sleep_arg="$1"
  shift
  : >"${tmp}/log"
  # shellcheck disable=SC2016 # $$, $1 and $@ below are for the inner bash
  setsid env --default-signal=INT,TERM \
    PATH="${tmp}/bin:${PATH}" STUB_LOG="${tmp}/log" STUB_SLEEP="${sleep_arg}" ENV_TOOL=none \
    bash -c 'printf %s "$$" >"$1"; shift; exec bash "$@"' _ "${tmp}/pid" "${repo}/manage.sh" "$@" \
    >"${tmp}/out" 2>&1 &
  local bg=$!
  for _ in $(seq 1 50); do grep -q "stub sleeping ${sleep_arg}" "${tmp}/log" && break; sleep 0.2; done
  kill -INT -- "-$(cat "${tmp}/pid")"
  for _ in $(seq 1 50); do kill -0 "${bg}" 2>/dev/null || break; sleep 0.2; done
  if kill -0 "${bg}" 2>/dev/null; then
    kill -KILL -- "-$(cat "${tmp}/pid")" 2>/dev/null
    rc=999 # still running after 10s: Ctrl-C did not interrupt it
  else
    rc=0
    wait "${bg}" || rc=$?
  fi
  out="$(cat "${tmp}/out" "${tmp}/log")"
}
run_interrupted pull pull
check "Ctrl-C interrupts a running pull" 130 "stub interrupted pull"
check "interrupted pull reports Interrupted" 130 "Interrupted"
run_interrupted up deploy
check "Ctrl-C interrupts a running up" 130 "stub interrupted up"
check "interrupted up reports Interrupted" 130 "Interrupted"

run_all() { # run_all <run args...>; sets rc, out = every stub docker call
  : >"${tmp}/log"
  run STUB_LOG="${tmp}/log" "$@"
  out="$(cat "${tmp}/log")"
}

# Explicit pull always pulls; only deploy/rebuild honour the skip settings
run_logged "${repo}/docker-compose.yml" ENV_TOOL=none PULL_BEFORE_START=false pull
check_calls "pull ignores PULL_BEFORE_START=false" '[pull]'
run_logged "${repo}/docker-compose.yml" ENV_TOOL=none pull --skip-pull
check_calls "pull ignores --skip-pull" '[pull]'
run_logged "${repo}/docker-compose.yml" ENV_TOOL=none PULL_BEFORE_START=false deploy --yes
check_calls "deploy skips pull when PULL_BEFORE_START=false" "${up_call}" "${ps_call}"
run_logged "${repo}/docker-compose.yml" ENV_TOOL=none deploy --yes --skip-pull
check_calls "deploy skips pull with --skip-pull" "${up_call}" "${ps_call}"
run_logged "${repo}/docker-compose.yml" ENV_TOOL=none PULL_BEFORE_START=false rebuild --yes -t 5
check_calls "rebuild skips pull when PULL_BEFORE_START=false" \
  '[stop][--timeout][5]' "${up_call}" "${ps_call}"
run_logged "${repo}/docker-compose.yml" ENV_TOOL=none rebuild --yes -t 5 --skip-pull
check_calls "rebuild skips pull with --skip-pull" \
  '[stop][--timeout][5]' "${up_call}" "${ps_call}"
run ENV_TOOL=none PULL_BEFORE_START=false deploy --yes
check "skipped deploy pull logs the skip" 0 "Skipping image pull (disabled by configuration or flag)"

# Rebuild pulls before stopping: a failed pull must leave the running
# stack untouched — no stop, no up reaches docker.
run_all STUB_FAIL=pull STUB_FAIL_CODE=42 ENV_TOOL=none rebuild --yes
check "failed rebuild pull never stops containers" 1 "[pull]" "[stop]"
check "failed rebuild pull never starts containers" 1 "[pull]" "[up]"
run STUB_FAIL=pull STUB_FAIL_CODE=42 ENV_TOOL=none rebuild --yes
check "failed rebuild pull reports the pull failure" 1 "Image pull failed"

# Deploy and delete prune images and networks only, via the real command list.
run_all ENV_TOOL=none deploy --yes
check "deploy prunes images" 0 "[image][prune][-f]" "[volume]"
check "deploy prunes networks, never volumes" 0 "[network][prune][-f]" "[volume]"
run_all ENV_TOOL=none delete --yes
check "delete never prunes volumes" 0 "[image][prune][-f]" "[volume]"

# show_resource_usage uses log_info and surfaces Docker errors (YAN-3695)
run ENV_TOOL=none status --stats
check "status --stats logs stats via log_info" 0 "INFO:   stub-container   0.50%"
run LOG_LEVEL=WARN ENV_TOOL=none status --stats
check "status --stats respects LOG_LEVEL for stats output" 0 "Resource Usage" "stub-container   0.50%"
run STUB_NO_RUNNING=1 ENV_TOOL=none status --stats
check "status --stats logs empty state via log_info" 0 "INFO:   No running containers found"
run STUB_NO_RUNNING=1 LOG_LEVEL=WARN ENV_TOOL=none status --stats
check "status --stats respects LOG_LEVEL for empty state" 0 "Resource Usage" "No running containers found"
run STUB_FAIL=running STUB_FAIL_CODE=42 ENV_TOOL=none status --stats
check "failed ps in status --stats shows Docker's error and does not say no containers" 1 \
  "ERROR:   stub docker error: running blew up" "No running containers found"
run STUB_FAIL=running STUB_FAIL_CODE=42 ENV_TOOL=none status --stats
check "failed ps in status --stats reports exit code" 1 \
  "Failed to list running containers (exit code: 42)"
run STUB_FAIL=running STUB_FAIL_CODE=42 LOG_LEVEL=ERROR ENV_TOOL=none status --stats
check "failed ps in status --stats shows error at LOG_LEVEL=ERROR" 1 \
  "ERROR:   stub docker error: running blew up"
run STUB_FAIL=stats STUB_FAIL_CODE=42 ENV_TOOL=none status --stats
check "failed docker stats shows Docker's error" 1 \
  "ERROR:   stub docker error: stats blew up"
run STUB_FAIL=stats STUB_FAIL_CODE=42 ENV_TOOL=none status --stats
check "failed docker stats reports exit code" 1 \
  "Failed to get container resource usage (exit code: 42)"
run STUB_FAIL=stats STUB_FAIL_CODE=42 LOG_LEVEL=ERROR ENV_TOOL=none status --stats
check "failed docker stats shows error at LOG_LEVEL=ERROR" 1 \
  "ERROR:   stub docker error: stats blew up"
run STUB_PS_WARN=1 ENV_TOOL=none status --stats
check "status --stats surfaces compose ps warnings and filters noise" 0 \
  'WARN:   WARN[0000] The "FOO" variable is not set.' "level=warning"
run_all STUB_PS_WARN=1 ENV_TOOL=none status --stats
check "status --stats passes only container names to docker stats" 0 \
  "[stats][--no-stream][--format][table {{.Container}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}\t{{.NetIO}}\t{{.BlockIO}}][stub-container]" \
  "WARN[0000]"

# Status, prune and image-removal failures surface Docker's error (YAN-3827)
run STUB_FAIL=--all STUB_FAIL_CODE=42 ENV_TOOL=none status
check "failed status ps shows Docker's error" 1 \
  "ERROR:   stub docker error: --all blew up"
run STUB_FAIL=--all STUB_FAIL_CODE=42 ENV_TOOL=none status
check "failed status ps reports exit code" 1 \
  "Failed to show service status (exit code: 42)"
run STUB_FAIL=--all STUB_FAIL_CODE=42 LOG_LEVEL=ERROR ENV_TOOL=none status
check "failed status ps shows error at LOG_LEVEL=ERROR" 1 \
  "ERROR:   stub docker error: --all blew up"
run STUB_FAIL=prune STUB_FAIL_CODE=42 ENV_TOOL=none deploy --yes
check "failed prune shows Docker's error" 0 \
  "ERROR:   stub docker error: prune blew up"
run STUB_FAIL=prune STUB_FAIL_CODE=42 ENV_TOOL=none deploy --yes
check "failed prune reports exit code" 0 \
  "Failed to prune images (exit code: 42)"
run STUB_FAIL=prune STUB_FAIL_CODE=42 LOG_LEVEL=ERROR ENV_TOOL=none deploy --yes
check "failed prune shows error at LOG_LEVEL=ERROR" 0 \
  "ERROR:   stub docker error: prune blew up"
run STUB_FAIL=rmi STUB_FAIL_CODE=42 ENV_TOOL=none prune --yes --force
check "failed rmi shows Docker's error" 0 \
  "ERROR:   stub docker error: rmi blew up" "still used by a container"
run STUB_FAIL=rmi STUB_FAIL_CODE=42 ENV_TOOL=none prune --yes --force
check "failed rmi reports exit code" 0 \
  "Failed to remove image: stub-image (exit code: 42)"
run STUB_FAIL=rmi STUB_FAIL_CODE=42 LOG_LEVEL=ERROR ENV_TOOL=none prune --yes --force
check "failed rmi shows error at LOG_LEVEL=ERROR" 0 \
  "ERROR:   stub docker error: rmi blew up"

# A failing status table after a successful up must not abort deploy or skip prune
run STUB_FAIL=--all STUB_FAIL_CODE=42 ENV_TOOL=none deploy --yes
check "deploy with failed status ps shows Docker's error" 0 \
  "ERROR:   stub docker error: --all blew up"
run STUB_FAIL=--all STUB_FAIL_CODE=42 ENV_TOOL=none deploy --yes
check "deploy with failed status ps reports the status failure" 0 \
  "Failed to show service status"
run_all STUB_FAIL=--all STUB_FAIL_CODE=42 ENV_TOOL=none deploy --yes
check "deploy with failed status ps still prunes images" 0 "[image][prune][-f]"
check "deploy with failed status ps still prunes networks" 0 "[network][prune][-f]"

printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
[[ ${failed} -eq 0 ]]
