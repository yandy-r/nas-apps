#!/usr/bin/env bash
#
# with-secrets.sh - run a command with the stack's environment loaded.
#
# Scans an env template for 1Password references (op://...).
#   - refs present, op installed and signed in -> op run --env-file=FILE -- CMD
#   - refs present, op missing or signed out   -> fail fast (exit 2 / 1)
#   - no refs                                  -> fail (exit 3); plain env files are
#                                                 not supported (use ENV_TOOL=none)
# Inject mode (--inject) renders a config template instead of running CMD:
#   - op:// refs present          -> op inject -i TEMPLATE -o OUT (mode 0600)
#   - no refs                    -> copy TEMPLATE to OUT (mode 0600)
#   OUT may not be inside this repository unless git ignores it.
# Values are never printed.
#
# Usage:
#   scripts/with-secrets.sh [--env-file FILE] [--check] [--] command [args...]
#   scripts/with-secrets.sh --inject TEMPLATE --out FILE [--check]
#
# Options:
#   --env-file FILE   Env template (default: $SECRETS_ENV_FILE or op/local.env)
#   --inject TEMPLATE Render TEMPLATE (e.g. op/autoscan.yml.tpl) with op inject
#   --out FILE        Where --inject writes the rendered file
#   --check           Only run the checks above, then exit 0 if CMD could run
#   -h, --help        Show this help
#
# Environment:
#   SECRETS_ENV_FILE  Default env template
#   WITH_SECRETS_OP   1Password CLI binary to use (default: op; for tests)
#
# Exit codes: 0 ok, 1 op signed out, 2 op missing, 3 bad arguments or an env
#             file without op:// refs, 4 env file or template missing or
#             unreadable; otherwise CMD's exit code.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly REPO_ROOT

# The loader wraps commands whose output callers parse (e.g. compose config
# --format json), so it only ever reports errors (stderr). Keep the caller's
# LOG_LEVEL for the wrapped command and silence the library's info/debug lines.
caller_log_level_set="${LOG_LEVEL+set}"
caller_log_level="${LOG_LEVEL-}"
LOG_LEVEL=3
# shellcheck source=scripts/utils.sh
source "${REPO_ROOT}/scripts/utils.sh"
LOG_LEVEL="${LOG_LEVEL_ERROR}"
setup_error_handling

restore_caller_log_level() {
  if [[ -n "${caller_log_level_set}" ]]; then
    export LOG_LEVEL="${caller_log_level}"
  else
    unset LOG_LEVEL
  fi
}

usage() { sed -n '3,34p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

env_file="${SECRETS_ENV_FILE:-${REPO_ROOT}/op/local.env}"
op_bin="${WITH_SECRETS_OP:-op}"
check_only=false
inject_template=""
inject_out=""

while [[ $# -gt 0 ]]; do
  case "$1" in
  --env-file)
    [[ $# -ge 2 ]] || die "--env-file needs a path" "${EXIT_INVALID_ARGUMENT}"
    env_file="$2"
    shift 2
    ;;
  --env-file=*)
    env_file="${1#*=}"
    shift
    ;;
  --inject | --out)
    [[ $# -ge 2 ]] || die "$1 needs a path" "${EXIT_INVALID_ARGUMENT}"
    if [[ "$1" == --inject ]]; then inject_template="$2"; else inject_out="$2"; fi
    shift 2
    ;;
  --inject=* | --out=*)
    if [[ "$1" == --inject=* ]]; then inject_template="${1#*=}"; else inject_out="${1#*=}"; fi
    shift
    ;;
  --check)
    check_only=true
    shift
    ;;
  -h | --help)
    usage
    exit "${EXIT_SUCCESS}"
    ;;
  --)
    shift
    break
    ;;
  *)
    break
    ;;
  esac
done

# Fail fast when a file has op:// refs but op cannot resolve them.
require_op() { # require_op <file>
  if ! command -v "${op_bin}" >/dev/null 2>&1; then
    log_error "$1 has op:// references but the 1Password CLI (${op_bin}) is not installed."
    die "Install it: https://developer.1password.com/docs/cli/get-started/" "${EXIT_MISSING_DEPENDENCY}"
  fi
  if ! "${op_bin}" whoami >/dev/null 2>&1; then
    log_error "$1 has op:// references but the 1Password CLI is not signed in."
    log_error "Turn on the 1Password desktop app integration, sign in with the CLI,"
    die "or export OP_SERVICE_ACCOUNT_TOKEN, then retry." "${EXIT_GENERAL_ERROR}"
  fi
}

if [[ -n "${inject_template}" || -n "${inject_out}" ]]; then
  [[ -n "${inject_template}" && -n "${inject_out}" ]] ||
    die "--inject and --out go together (see --help)" "${EXIT_INVALID_ARGUMENT}"
  [[ $# -eq 0 ]] || die "--inject does not run a command" "${EXIT_INVALID_ARGUMENT}"
  if [[ ! -f "${inject_template}" || ! -r "${inject_template}" ]]; then
    die "template not found or unreadable: ${inject_template}" "${EXIT_FILE_NOT_FOUND}"
  fi
  out_dir="$(dirname "${inject_out}")"
  [[ -d "${out_dir}" ]] || die "output directory does not exist: ${out_dir}" "${EXIT_FILE_NOT_FOUND}"
  out_abs="$(cd "${out_dir}" && pwd -P)/$(basename "${inject_out}")"
  repo_abs="$(cd "${REPO_ROOT}" && pwd -P)"
  # The rendered file holds real values: never let it land where git would track it.
  if [[ "${out_abs}" == "${repo_abs}/"* ]] &&
    ! git -C "${repo_abs}" check-ignore -q --no-index -- "${out_abs}" 2>/dev/null; then
    die "refusing to write rendered secrets inside the repo: ${inject_out} is not git-ignored" "${EXIT_INVALID_ARGUMENT}"
  fi
  # Enclosed ({{ op://... }}) or unenclosed (op://vault/item/field) references.
  if grep -Eq '\{\{[[:space:]]*op://|op://[^/[:space:]]+/[^/[:space:]]+/[^[:space:]]+' "${inject_template}"; then
    require_op "${inject_template}"
    [[ "${check_only}" == true ]] && exit "${EXIT_SUCCESS}"
    exec "${op_bin}" inject --in-file="${inject_template}" --out-file="${inject_out}" --file-mode=0600 --force
  fi
  [[ "${check_only}" == true ]] && exit "${EXIT_SUCCESS}"
  (umask 077 && cp -- "${inject_template}" "${inject_out}")
  chmod 600 -- "${inject_out}"
  exit "${EXIT_SUCCESS}"
fi

if [[ "${check_only}" == false && $# -eq 0 ]]; then
  die "no command given (see --help)" "${EXIT_INVALID_ARGUMENT}"
fi

if [[ ! -f "${env_file}" || ! -r "${env_file}" ]]; then
  die "env file not found or unreadable: ${env_file}" "${EXIT_FILE_NOT_FOUND}"
fi

# A reference line: [export ]NAME=["']op://...
ref_pattern='^[[:space:]]*(export[[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=[[:space:]]*["'\'']?op://'

if grep -Eq "${ref_pattern}" "${env_file}"; then
  require_op "${env_file}"
  [[ "${check_only}" == true ]] && exit "${EXIT_SUCCESS}"
  restore_caller_log_level
  exec "${op_bin}" run --env-file="${env_file}" -- "$@"
fi

# No references: plain KEY=VALUE env files are not supported. Use op:// refs, or
# ENV_TOOL=none in manage.sh for plain docker compose.
log_error "${env_file} has no op:// references; plain env files are not supported."
die "Add NAME=op://... references, or run manage.sh with ENV_TOOL=none." "${EXIT_INVALID_ARGUMENT}"

