#!/usr/bin/env bash
# Secrets policy (README "Secrets (1Password)"). Fails when:
#   1. a tracked file mentions the retired encrypted-env tool, its key
#      variables or its key file;
#   2. an env file (.env or .env.*, other than *.example) is tracked;
#   3. an op/<env>.env line is anything but NAME=op://NasApps/nas-apps-<env>/NAME
#      (no literal values, no duplicates);
#   4. a workflow or action reads a GitHub secret other than GITHUB_TOKEN and
#      OP_SERVICE_ACCOUNT_TOKEN, including `secrets:` passthrough;
#   5. code turns 1Password output masking off (--no-masking);
#   6. a tracked YAML or template file (*.yml, *.yaml, *.tpl) gives a secret key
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

self=(':!scripts/secrets-policy-check.sh' ':!scripts/secrets-policy-check-test.sh')

# --- 1. retired tooling ------------------------------------------------------

# -o prints only the matched term (never the rest of the line, which may hold a key).
# .gitignore may name the key file: ignoring it keeps it out of git.
retired_hit() { fail "retired env tooling referenced: $1"; }
tracked_grep -n -o -I -i -E 'dotenvx|DOTENV_[A-Z_]*KEY|\.env\.keys' -- . "${self[@]}" ':!.gitignore'
each_line "$hits" retired_hit

# --- 2. tracked env files ----------------------------------------------------

tracked_env() { fail "tracked env or key file: $1"; }
files=$(git ls-files | grep -E '(^|/)\.env(\.[^/]*)?$' | grep -v -E '\.example$' || true)
each_line "$files" tracked_env

# --- 3. reference files ------------------------------------------------------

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

# --- 4. GitHub secrets -------------------------------------------------------

gh_dirs=(.github/workflows .github/actions)
secret_use() { # "file:line:${{ expr }}" -> fails on any secret but the two allowed
  local hit=$1 loc expr use
  loc=${hit%%:\$\{\{*}
  expr=${hit#"$loc":}
  while IFS= read -r use; do
    [[ -n $use ]] || continue
    use=${use#"${use%%[sS]*}"}
    case ${use,,} in
    secrets.github_token | secrets.op_service_account_token) ;;
    *) fail "workflow reads a GitHub secret other than OP_SERVICE_ACCOUNT_TOKEN: $loc $use" ;;
    esac
  done < <(grep -o -i -E '(^|[^.A-Za-z0-9_-])secrets(\.[A-Za-z0-9_]+|\[[^]]*\])?' <<<"$expr" || true)
}
tracked_grep -n -o -E '\$\{\{[^}]*\}\}' -- "${gh_dirs[@]}"
each_line "$hits" secret_use
passthrough() { fail "workflow passes GitHub secrets to a called workflow: ${1%%:*}:$(cut -d: -f2 <<<"$1")"; }
tracked_grep -n -i -E '^[[:space:]]*secrets[[:space:]]*:' -- "${gh_dirs[@]}"
each_line "$hits" passthrough

# --- 5. output masking -------------------------------------------------------

unmasked() { fail "1Password output masking turned off: $1"; }
tracked_grep -n -o -I -e '--no-masking' -- . ':!*.md' "${self[@]}"
each_line "$hits" unmasked

# --- 6. literal secrets in config files -------------------------------------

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
  # shellcheck disable=SC2016  # '${' is a literal ${VAR} reference, not an expansion
  case $value in
  '' | '{{ op://'*'}}' | '{{op://'*'}}' | op://* | '${'*'}' | '<'*'>' | '|' | '>') return 0 ;;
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
