#!/usr/bin/env bash
# Secrets policy (README "Secrets (1Password)"). Fails when:
#   1. an env file (.env or .env.*, other than *.example) is tracked;
#   2. an op/<env>.env line is anything but NAME=op://NasApps/nas-apps-<env>/NAME
#      (no literal values, no duplicates);
#   3. a workflow or action reads a GitHub secret other than GITHUB_TOKEN and
#      OP_SERVICE_ACCOUNT_TOKEN, including `secrets:` passthrough;
#   4. a tracked YAML or template file (*.yml, *.yaml, *.tpl) gives a secret key
#      (token, password, secret, api/app/auth key), even in a comment, a value
#      other than {{ op://... }}, op://..., ${VAR} or a <placeholder>.
# Diagnostics never print values: only file, line, and variable or term names.
# Exits EXIT_GENERAL_ERROR (1) on a policy failure and EXIT_MISSING_DEPENDENCY (2)
# when a check cannot run.
# Usage: scripts/secrets-policy-check.sh [REPO_DIR]   (default: this repository)
set -euo pipefail
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/utils.sh
source "${script_dir}/utils.sh"
setup_error_handling

repo=${1:-$(cd "${script_dir}/.." && pwd)}
cd "$repo" || die "cannot enter repository: $repo" "${EXIT_FILE_NOT_FOUND}"

failures=0
fail() {
  log_error "FAIL $*"
  failures=$((failures + 1))
}

hits=""
tracked_grep() { # git grep args -> sets $hits; dies on a git error, not on "no match"
  local rc=0
  hits=$(git grep "$@") || rc=$?
  ((rc <= 1)) || die "git grep failed ($rc)" "${EXIT_MISSING_DEPENDENCY}"
}

each_line() { # text -> calls "$2" per non-empty line
  local line
  while IFS= read -r line; do
    [[ -z $line ]] || "$2" "$line"
  done <<<"$1"
}

# --- 1. tracked env files ----------------------------------------------------

tracked_env() { fail "tracked env file: $1"; }
files=$(git ls-files | grep -E '(^|/)\.env(\.[^/]*)?$' | grep -v -E '\.example$' || true)
each_line "$files" tracked_env

# --- 2. reference files ------------------------------------------------------

[[ -f op/local.env ]] || fail "op/local.env is missing"
while IFS= read -r file; do
  [[ -n $file ]] || continue
  env=${file#op/}
  env=${env%.env}
  item=nas-apps-$env
  declare -A seen=()
  lineno=0
  while IFS= read -r line || [[ -n $line ]]; do
    lineno=$((lineno + 1))
    [[ -z $line || $line == \#* ]] && continue
    if [[ $line =~ ^([A-Z][A-Z0-9_]*)=op://NasApps/([A-Za-z0-9_-]+)/([A-Z][A-Z0-9_]*)$ ]]; then
      name=${BASH_REMATCH[1]}
      [[ ${BASH_REMATCH[2]} == "$item" ]] || fail "$file:$lineno $name must reference item $item"
      [[ ${BASH_REMATCH[3]} == "$name" ]] || fail "$file:$lineno $name must reference field $name"
      [[ -z ${seen[$name]:-} ]] || fail "$file:$lineno $name is listed twice"
      seen[$name]=1
    elif [[ $line =~ ^([A-Za-z_][A-Za-z0-9_]*)= ]]; then
      # Print only the name: the value might be a pasted secret.
      fail "$file:$lineno ${BASH_REMATCH[1]} is not an op://NasApps reference"
    else
      fail "$file:$lineno is not a NAME=op:// reference (line not shown)"
    fi
  done <"$file"
  unset seen
done < <(git ls-files -- 'op/*.env'; git ls-files --others --exclude-standard -- 'op/*.env')

# --- 3. GitHub secrets -------------------------------------------------------

# Match each use independently, even after a brace in a format string. Exclude
# paths like scripts/secrets.sh and properties like steps.secrets.outputs.
secret_use() { # "file:line:match" -> allow only the two named secrets
  [[ ${1,,} =~ :[0-9]+:.?secrets\.(github_token|op_service_account_token)$ ]] && return 0
  # The first pattern matches a shell argument like "cp secrets.example.yml".
  [[ ${1,,} =~ :[0-9]+:[[:alnum:]_-]+[[:blank:]]+secrets\. ]] && return 0
  fail "disallowed workflow secret: $1"
}
tracked_grep -n -o -i -E \
  -e '[[:alnum:]_-]+[[:blank:]]+secrets\.[[:alnum:]_-]+\.[[:alnum:]_-]+' \
  -e '(^|[^/.A-Za-z0-9_-])secrets(\.[A-Za-z0-9_-]+|[[:space:]]*(\[|[.:),]|\}\}|[!=<>]=|&&|\|\|))' -- .github
each_line "$hits" secret_use

# --- 4. literal secrets in config files -------------------------------------

has_literal_default() { # Reduce safe Compose defaults from the inside out.
  local rest=$1 name='[a-z_][a-z0-9_]*'
  local reference="[$](\{${name}\}|${name})"
  # A required variable's message is only used on error. Empty defaults
  # and substitutions made up entirely of references are also safe.
  # Use a braced replacement so adjacent literals cannot extend the name.
  while [[ $rest =~ \$\{${name}:?([?][^{}]*|[-+](${reference})*)\} ]]; do
    rest=${rest//"${BASH_REMATCH[0]}"/\$\{_\}}
  done
  [[ $rest =~ \$\{${name}:?- ]]
}

secret_key='(token|password|passwd|secret|api[_-]?key|app[_-]?key|auth[_-]?key)[A-Za-z0-9_]*'
literal_secret() { # "file:line:text" -> fails when the secret key holds a literal value
  local hit=$1 loc text key value
  loc=$(cut -d: -f1-2 <<<"$hit")
  text=${hit#"$loc":}
  [[ ${text,,} =~ (^|[^a-z0-9])${secret_key}[\"\']?[[:space:]]*[:=][[:space:]]*(.*)$ ]] || return 0
  key=${BASH_REMATCH[2]}
  value=${BASH_REMATCH[3]}
  value=${value%%[[:space:]]#*}
  value=${value%"${value##*[![:space:]]}"}
  value=${value#[\"\']}
  value=${value%[\"\']}
  case $value in
  '' | '{{ op://'*'}}' | '{{op://'*'}}' | op://* | '<'*'>' | '|' | '>') return 0 ;;
  \$\{*\}) has_literal_default "$value" || return 0 ;;
  esac
  # Print only the location and key: the value is the secret.
  fail "literal secret value in config: $loc $key"
}
tracked_grep -n -I -i -E "(^|[^A-Za-z0-9])${secret_key}[\"']?[[:space:]]*[:=]" -- '*.yml' '*.yaml' '*.tpl'
each_line "$hits" literal_secret

if ((failures > 0)); then
  die "secrets policy: $failures problem(s); see README.md \"Secrets (1Password)\"" "${EXIT_GENERAL_ERROR}"
fi
log_success "secrets policy: ok"
