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
#   - no refs                    -> fail (exit 3); nothing is written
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
#             file or template without op:// refs, 4 env file or template
#             missing or unreadable; otherwise CMD's exit code.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly REPO_ROOT

# Standalone on purpose: the loader wraps commands whose output callers parse
# (e.g. compose config --format json), so it writes only errors, to stderr, and
# leaves the caller's environment (LOG_LEVEL included) untouched.
die() { # die <exit-code> <line>...
  printf 'with-secrets: %s\n' "${@:2}" >&2
  exit "$1"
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
    [[ $# -ge 2 ]] || die 3 "--env-file needs a path"
    env_file="$2"
    shift 2
    ;;
  --env-file=*)
    env_file="${1#*=}"
    shift
    ;;
  --inject | --out)
    [[ $# -ge 2 ]] || die 3 "$1 needs a path"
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
    exit 0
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
    die 2 "$1 has op:// references but the 1Password CLI (${op_bin}) is not installed." \
      "Install it: https://developer.1password.com/docs/cli/get-started/"
  fi
  if ! "${op_bin}" whoami >/dev/null 2>&1; then
    die 1 "$1 has op:// references but the 1Password CLI is not signed in." \
      "Turn on the 1Password desktop app integration, sign in with the CLI," \
      "or export OP_SERVICE_ACCOUNT_TOKEN, then retry."
  fi
}

if [[ -n "${inject_template}" || -n "${inject_out}" ]]; then
  [[ -n "${inject_template}" && -n "${inject_out}" ]] ||
    die 3 "--inject and --out go together (see --help)"
  [[ $# -eq 0 ]] || die 3 "--inject does not run a command"
  if [[ ! -f "${inject_template}" || ! -r "${inject_template}" ]]; then
    die 4 "template not found or unreadable: ${inject_template}"
  fi
  out_dir="$(dirname "${inject_out}")"
  [[ -d "${out_dir}" ]] || die 4 "output directory does not exist: ${out_dir}"
  out_abs="$(cd "${out_dir}" && pwd -P)/$(basename "${inject_out}")"
  repo_abs="$(cd "${REPO_ROOT}" && pwd -P)"
  # The rendered file holds real values: never let it land where git would track it.
  if [[ "${out_abs}" == "${repo_abs}/"* ]] &&
    ! git -C "${repo_abs}" check-ignore -q --no-index -- "${out_abs}" 2>/dev/null; then
    die 3 "refusing to write rendered secrets inside the repo: ${inject_out} is not git-ignored"
  fi
  # Enclosed ({{ op://... }}) or unenclosed (op://vault/item/field) references.
  if grep -Eq '\{\{[[:space:]]*op://|op://[^/[:space:]]+/[^/[:space:]]+/[^[:space:]]+' "${inject_template}"; then
    require_op "${inject_template}"
    [[ "${check_only}" == true ]] && exit 0
    exec "${op_bin}" inject --in-file="${inject_template}" --out-file="${inject_out}" --file-mode=0600 --force
  fi
  # No references: fail closed rather than copy the template as-is.
  die 3 "${inject_template} has no op:// references; refusing to render it." \
    "Add {{ op://... }} references, or copy the file yourself if it holds no secrets."
fi

if [[ "${check_only}" == false && $# -eq 0 ]]; then
  die 3 "no command given (see --help)"
fi

if [[ ! -f "${env_file}" || ! -r "${env_file}" ]]; then
  die 4 "env file not found or unreadable: ${env_file}"
fi

# A reference line: [export ]NAME=["']op://...
ref_pattern='^[[:space:]]*(export[[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=[[:space:]]*["'\'']?op://'

if grep -Eq "${ref_pattern}" "${env_file}"; then
  require_op "${env_file}"
  [[ "${check_only}" == true ]] && exit 0
  exec "${op_bin}" run --env-file="${env_file}" -- "$@"
fi

# No references: plain KEY=VALUE env files are not supported. Use op:// refs, or
# ENV_TOOL=none in manage.sh for plain docker compose.
die 3 "${env_file} has no op:// references; plain env files are not supported." \
  "Add NAME=op://... references, or run manage.sh with ENV_TOOL=none."

