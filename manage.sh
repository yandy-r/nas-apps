#!/usr/bin/env bash
#
# manage.sh - Manage the Docker Compose stack (pull, deploy, stop, rebuild,
# delete, prune, status). Run with --help for usage.
#
# License: MIT

set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly PROJECT_ROOT

# shellcheck source=scripts/utils.sh
source "${PROJECT_ROOT}/scripts/utils.sh"

readonly CONFIG_FILE="${PROJECT_ROOT}/scripts/config.sh"
[[ -f "${CONFIG_FILE}" ]] || die "Cannot find config.sh at ${CONFIG_FILE}" "${EXIT_FILE_NOT_FOUND}"
# shellcheck source=scripts/config.sh
source "${CONFIG_FILE}"

CUSTOM_COMPOSE_FILE=""
COMPOSE_FILE_PATH=""
ENVIRONMENT=""
CUSTOM_ENV_FILE=""
ENV_FILE_PATH=""
COMMAND=""

SELECTED_SERVICES=()
SERVICE_MODE="all" # all | selected

SKIP_PULL=false
SKIP_CONFIRMATION=false
FORCE_STOP=false
DRY_RUN_MODE=false
CUSTOM_TIMEOUT=""

SHOW_STATUS=false
SHOW_HEALTH=false
SHOW_STATS=false

show_usage() {
  cat <<EOF
Usage: ${SCRIPT_NAME} [ENVIRONMENT] <command> [OPTIONS]

ENVIRONMENT (optional; picks the env file):
    local | dev | staging | prod
                        op/<env>.env, else an untracked .env.<env> in the
                        project root. Default: op/local.env

COMMANDS:
    pull                Pull images
    deploy              Pull images (unless --skip-pull), start services, prune
                        unused resources
    stop                Stop services; containers are kept
    rebuild             Stop, pull and start services
    delete              Stop and remove containers and their anonymous volumes,
                        then prune unused resources (named volumes are kept)
    prune               Stop and remove containers, then delete their images
                        (images still used by another container are kept;
                        volumes are not touched)
    status              Show service status (add --health and/or --stats)

OPTIONS:
    --service NAME, --services N1,N2
                        Target these services (default: all)
    --env-file PATH     Env file (relative paths resolve from the current dir;
                        cannot be combined with ENVIRONMENT)
    --compose PATH      Compose file (default: docker-compose.yml in the
                        project root; relative paths resolve from the current dir)
    -v, --verbose       Debug output
    -d, --dry-run       Print the commands instead of running them
    -y, --yes           Skip confirmation prompts
    --skip-pull         deploy/rebuild: do not pull images
    -f, --force         stop/delete/prune: kill instead of a graceful stop
    -t, --timeout SEC   stop/rebuild/delete/prune: stop timeout (default: ${STOP_TIMEOUT}s)
    --status, --health, --stats
                        status: sections to show (default: --status)
    -h, --help          Show this help

SETTINGS (scripts/config.sh, override with env vars):
    LOG_LEVEL, PULL_BEFORE_START, PULL_TIMEOUT, START_TIMEOUT,
    RECREATE_CONTAINERS, REMOVE_ORPHANS, STOP_TIMEOUT, PRUNE_IMAGES,
    PRUNE_ALL_IMAGES, PRUNE_NETWORKS, PRUNE_VOLUMES (delete on all services
    only; runs 'docker volume prune'), ENV_TOOL (op | none),
    COMPOSE_PROJECT_NAME

EXAMPLES:
    ${SCRIPT_NAME} deploy
    ${SCRIPT_NAME} prod deploy --service uptime-kuma
    ${SCRIPT_NAME} rebuild --services uptime-kuma,speedtest-tracker --yes
    ${SCRIPT_NAME} stop --force --timeout 30
    ${SCRIPT_NAME} status --health --stats
    ${SCRIPT_NAME} deploy --dry-run --verbose

EXIT CODES:
    0 success, 1 error, 2 missing dependency, 3 invalid argument,
    4 file not found, 5 permission denied, 130 interrupted
EOF
}

# shellcheck disable=SC2317,SC2329 # Invoked indirectly by the EXIT trap in utils.sh.
cleanup_on_exit() {
  [[ "${CLEANUP_PERFORMED}" -eq 1 ]] && return 0
  CLEANUP_PERFORMED=1
  log_debug "Total execution time: $(($(date +%s) - SCRIPT_START_TIME)) seconds"
}

# Die unless an option that takes a value got one
require_value() {
  if [[ -z "${2:-}" ]] || [[ "${2}" == -* ]]; then
    die "Option $1 requires a value" "${EXIT_INVALID_ARGUMENT}"
  fi
}

parse_service_selection() {
  if [[ "$1" == "all" ]]; then
    SERVICE_MODE="all"
    SELECTED_SERVICES=()
  else
    SERVICE_MODE="selected"
    IFS=',' read -ra SELECTED_SERVICES <<<"$1"
  fi
  log_debug "Services: ${SELECTED_SERVICES[*]:-all}"
}

parse_arguments() {
  if [[ $# -gt 0 ]] && [[ "$1" =~ ^(local|dev|staging|prod)$ ]]; then
    ENVIRONMENT="$1"
    shift
  fi
  if [[ $# -gt 0 ]] && [[ "$1" != -* ]]; then
    COMMAND="$1"
    shift
  fi

  while [[ $# -gt 0 ]]; do
    case "$1" in
    -h | --help)
      show_usage
      exit "${EXIT_SUCCESS}"
      ;;
    -v | --verbose)
      export LOG_LEVEL="${LOG_LEVEL_DEBUG}"
      export VERBOSE=true
      ;;
    -d | --dry-run)
      DRY_RUN_MODE=true
      export DRY_RUN=true
      log_info "Dry run mode enabled - no changes will be made"
      ;;
    -y | --yes) SKIP_CONFIRMATION=true ;;
    -f | --force) FORCE_STOP=true ;;
    --skip-pull) SKIP_PULL=true ;;
    --status) SHOW_STATUS=true ;;
    --health) SHOW_HEALTH=true ;;
    --stats) SHOW_STATS=true ;;
    -t | --timeout)
      require_value "$1" "${2:-}"
      CUSTOM_TIMEOUT="$2"
      [[ "${CUSTOM_TIMEOUT}" =~ ^[0-9]+$ ]] ||
        die "Timeout must be a positive integer: ${CUSTOM_TIMEOUT}" "${EXIT_INVALID_ARGUMENT}"
      shift
      ;;
    --env-file=*) CUSTOM_ENV_FILE="${1#*=}" ;;
    --env-file)
      require_value "$1" "${2:-}"
      CUSTOM_ENV_FILE="$2"
      shift
      ;;
    --compose=*) CUSTOM_COMPOSE_FILE="${1#*=}" ;;
    --compose)
      require_value "$1" "${2:-}"
      CUSTOM_COMPOSE_FILE="$2"
      shift
      ;;
    --service | --services)
      require_value "$1" "${2:-}"
      parse_service_selection "$2"
      shift
      ;;
    *)
      die "Unknown option: $1 (see --help)" "${EXIT_INVALID_ARGUMENT}"
      ;;
    esac
    shift
  done

  if [[ -n "${ENVIRONMENT}" ]] && [[ -n "${CUSTOM_ENV_FILE}" ]]; then
    die "Cannot use both environment argument and --env-file option together" "${EXIT_INVALID_ARGUMENT}"
  fi
}

# Absolute form of a path given on the command line (relative to the current dir).
abs_path() {
  if [[ "$1" == /* ]]; then
    printf '%s' "$1"
  else
    printf '%s' "$(pwd)/$1"
  fi
}

resolve_compose_file() {
  if [[ -n "${CUSTOM_COMPOSE_FILE}" ]]; then
    COMPOSE_FILE_PATH="$(abs_path "${CUSTOM_COMPOSE_FILE}")"
  else
    COMPOSE_FILE_PATH="${PROJECT_ROOT}/docker-compose.yml"
  fi
}

# Priority: --env-file > environment argument > op/local.env
resolve_env_file() {
  if [[ -n "${CUSTOM_ENV_FILE}" ]]; then
    ENV_FILE_PATH="$(abs_path "${CUSTOM_ENV_FILE}")"
  elif [[ -n "${ENVIRONMENT}" ]]; then
    ENV_FILE_PATH="${PROJECT_ROOT}/op/${ENVIRONMENT}.env"
    if [[ ! -f "${ENV_FILE_PATH}" ]] && [[ -f "${PROJECT_ROOT}/.env.${ENVIRONMENT}" ]]; then
      ENV_FILE_PATH="${PROJECT_ROOT}/.env.${ENVIRONMENT}"
    fi
  else
    ENV_FILE_PATH="${PROJECT_ROOT}/op/local.env"
  fi
}

validate_prerequisites() {
  print_section "Validating Prerequisites"
  require_commands docker grep awk sed
  check_docker

  case "${ENV_TOOL}" in
  op)
    # with-secrets.sh needs op only when the env file has op:// references
    if [[ -f "${ENV_FILE_PATH}" ]]; then
      local check_rc=0
      "${PROJECT_ROOT}/scripts/with-secrets.sh" --check --env-file "${ENV_FILE_PATH}" || check_rc=$?
      if [[ ${check_rc} -eq 2 ]]; then
        die "1Password CLI (op) is required for ${ENV_FILE_PATH}" "${EXIT_MISSING_DEPENDENCY}"
      elif [[ ${check_rc} -ne 0 ]]; then
        die "Secrets loader check failed for ${ENV_FILE_PATH}" "${EXIT_GENERAL_ERROR}"
      fi
    fi
    ;;
  none) log_info "ENV_TOOL=none - using plain docker compose" ;;
  *) die "Invalid ENV_TOOL setting: ${ENV_TOOL} (valid: op, none)" "${EXIT_INVALID_ARGUMENT}" ;;
  esac

  validate_env_file "${ENV_FILE_PATH}"
  validate_compose_file "${COMPOSE_FILE_PATH}"
  log_success "Prerequisites and configuration validated"
}

build_compose_command() {
  local compose_cmd="docker compose"
  if [[ "${ENV_TOOL}" == op ]]; then
    compose_cmd="$(printf '%q' "${PROJECT_ROOT}/scripts/with-secrets.sh") --env-file $(printf '%q' "${ENV_FILE_PATH}") -- docker compose"
  fi
  compose_cmd="${compose_cmd} -f ${COMPOSE_FILE_PATH}"
  if [[ -n "${COMPOSE_PROJECT_NAME}" ]]; then
    compose_cmd="${compose_cmd} -p ${COMPOSE_PROJECT_NAME}"
  fi
  echo "${compose_cmd}"
}

get_service_args() {
  echo "${SELECTED_SERVICES[*]}"
}

# Drop secrets-loader and docker compose warning noise from piped output
strip_noise() {
  grep -Ev '^\[op\]|injecting env|^time=|level=warning|variable is not set|Defaulting to' || true
}

# Ask before a destructive command unless --yes or --dry-run; exit if declined
confirm_or_exit() {
  local verb="$1" default="$2" warning="${3:-}"

  if [[ "${SKIP_CONFIRMATION}" == true ]] || [[ "${DRY_RUN_MODE}" == true ]]; then
    return 0
  fi

  local target="all services"
  if [[ "${SERVICE_MODE}" != "all" ]]; then
    target="services: ${SELECTED_SERVICES[*]}"
  fi

  [[ -n "${warning}" ]] && log_warn "${warning}"
  if ! confirm "Do you want to ${verb} ${target}?" "${default}"; then
    log_info "Operation cancelled by user"
    exit "${EXIT_SUCCESS}"
  fi
}

# Run a compose subcommand, or print it under --dry-run. Output is shown at debug level.
run_compose() {
  local description="$1" cmd
  cmd="$(build_compose_command) $2"

  if [[ "${DRY_RUN_MODE}" == true ]]; then
    log_info "[DRY RUN] Would execute: ${cmd}"
    return 0
  fi

  log_info "${description}..."
  bash -c "${cmd}" 2>&1 | strip_noise | while IFS= read -r line; do
    log_debug "  ${line}"
  done
}

# Show the last lines of a failed command's output
print_error_output() {
  log_error "Docker output:"
  tail -20 "$1" | strip_noise | while IFS= read -r line; do
    if [[ -n "${line}" ]]; then log_error "  ${line}"; fi
  done
}

pull_images() {
  print_section "Pulling Images"

  if [[ "${SKIP_PULL}" == true ]] || [[ "${PULL_BEFORE_START}" != "true" ]]; then
    log_info "Skipping image pull (disabled by configuration or flag)"
    return 0
  fi

  local pull_cmd
  pull_cmd="$(build_compose_command) pull $(get_service_args)"

  if [[ "${DRY_RUN_MODE}" == true ]]; then
    log_info "[DRY RUN] Would execute: ${pull_cmd}"
    return 0
  fi

  log_info "Pulling images (timeout: ${PULL_TIMEOUT}s)..."
  log_debug "Command: ${pull_cmd}"

  local output_file exit_code=0
  output_file="$(mktemp)"
  # shellcheck disable=SC2064 # Expand now: a RETURN trap outlives this function's locals.
  trap "rm -f '${output_file}'" RETURN

  # Compose v2 already prefixes each line with the service name.
  timeout "${PULL_TIMEOUT}" bash -c "${pull_cmd}" 2>&1 | tee "${output_file}" | strip_noise || exit_code=$?

  if [[ ${exit_code} -eq 0 ]]; then
    log_success "Images pulled"
    return 0
  fi

  print_error_output "${output_file}"
  if [[ ${exit_code} -eq 124 ]]; then
    log_error "Image pull timed out after ${PULL_TIMEOUT} seconds (raise PULL_TIMEOUT or check the network)"
  else
    log_error "Failed to pull images (exit code: ${exit_code})"
  fi
  return 1
}

start_services() {
  print_section "Starting Services"

  local up_cmd
  up_cmd="$(build_compose_command) up -d"
  [[ "${REMOVE_ORPHANS}" == "true" ]] && up_cmd+=" --remove-orphans"
  case "${RECREATE_CONTAINERS}" in
  always) up_cmd+=" --force-recreate" ;;
  never) up_cmd+=" --no-recreate" ;;
  esac
  up_cmd+=" $(get_service_args)"

  if [[ "${DRY_RUN_MODE}" == true ]]; then
    log_info "[DRY RUN] Would execute: ${up_cmd}"
    return 0
  fi

  log_info "Starting services (timeout: ${START_TIMEOUT}s)..."
  log_debug "Command: ${up_cmd}"

  local output_file exit_code=0
  output_file="$(mktemp)"
  # shellcheck disable=SC2064 # Expand now: a RETURN trap outlives this function's locals.
  trap "rm -f '${output_file}'" RETURN

  timeout "${START_TIMEOUT}" bash -c "${up_cmd}" >"${output_file}" 2>&1 || exit_code=$?

  if [[ ${exit_code} -eq 0 ]]; then
    strip_noise <"${output_file}" | while IFS= read -r line; do
      if [[ -n "${line}" ]]; then log_info "  ${line}"; fi
    done
    log_success "Services started"
    return 0
  fi

  print_error_output "${output_file}"
  if [[ ${exit_code} -eq 124 ]]; then
    log_error "Service startup timed out after ${START_TIMEOUT} seconds (raise START_TIMEOUT)"
  else
    log_error "Failed to start services (exit code: ${exit_code})"
  fi
  log_warn "Existing containers are left as they are. Fix the configuration and retry."
  return 1
}

# Container table (name, status, ports) for the selected services
show_service_status() {
  print_section "Service Status"

  if [[ "${DRY_RUN_MODE}" == true ]]; then
    log_info "[DRY RUN] Would display service status"
    return 0
  fi

  bash -c "$(build_compose_command) ps --all --format 'table {{.Name}}\t{{.Status}}\t{{.Ports}}' $(get_service_args)" 2>&1 |
    strip_noise | while IFS= read -r line; do
    log_info "  ${line}"
  done
}

# Services to inspect: the selection, or every service in the compose file
status_services() {
  if [[ "${SERVICE_MODE}" == "all" ]]; then
    bash -c "$(build_compose_command) config --services" 2>&1 | strip_noise | grep -E '^[a-zA-Z0-9_-]+$' || true
  else
    printf '%s\n' "${SELECTED_SERVICES[@]}"
  fi
}

show_health_status() {
  print_section "Health Status"

  local compose_cmd service container_name health_status found=false services=()
  compose_cmd="$(build_compose_command)"
  mapfile -t services < <(status_services)

  for service in "${services[@]}"; do
    container_name="$(bash -c "${compose_cmd} ps --all --format '{{.Name}}' ${service}" 2>&1 | strip_noise | head -1)"
    [[ -n "${container_name}" ]] || continue
    health_status="$(docker inspect --format='{{if .State.Health}}{{.State.Health.Status}}{{end}}' "${container_name}" 2>/dev/null || true)"
    [[ -n "${health_status}" ]] || continue
    found=true
    case "${health_status}" in
    healthy) echo "  ✓ ${service}: ${health_status}" ;;
    unhealthy) echo "  ✗ ${service}: ${health_status}" ;;
    starting) echo "  ⋯ ${service}: ${health_status}" ;;
    *) echo "  · ${service}: ${health_status}" ;;
    esac
  done

  if [[ "${found}" == false ]]; then
    echo "  No services with health checks configured"
  fi
}

show_resource_usage() {
  print_section "Resource Usage"

  local containers=()
  mapfile -t containers < <(bash -c "$(build_compose_command) ps --format '{{.Name}}' --status running $(get_service_args)" 2>&1 | strip_noise | grep -E '^[a-zA-Z0-9_.-]+$' || true)

  if [[ ${#containers[@]} -eq 0 ]]; then
    echo "  No running containers found"
    return 0
  fi

  docker stats --no-stream \
    --format "table {{.Container}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}\t{{.NetIO}}\t{{.BlockIO}}" \
    "${containers[@]}" 2>/dev/null | while IFS= read -r line; do
    echo "  ${line}"
  done
}

prune_resources() {
  print_section "Cleaning Up Docker Resources"

  local kinds=()
  [[ "${PRUNE_IMAGES}" == "true" ]] && kinds+=(image)
  [[ "${PRUNE_NETWORKS}" == "true" ]] && kinds+=(network)
  if [[ "${PRUNE_VOLUMES}" == "true" ]] && [[ "${SERVICE_MODE}" == "all" ]]; then
    log_warn "Volume pruning is enabled - this will delete unused volume data!"
    if [[ "${SKIP_CONFIRMATION}" == true ]] || [[ "${DRY_RUN_MODE}" == true ]] ||
      confirm "Are you sure you want to prune volumes?" "n"; then
      kinds+=(volume)
    fi
  fi

  if [[ ${#kinds[@]} -eq 0 ]]; then
    log_info "Resource pruning disabled by configuration"
    return 0
  fi

  local kind
  for kind in "${kinds[@]}"; do
    local args=(-f)
    if [[ "${kind}" == image ]] && [[ "${PRUNE_ALL_IMAGES}" == "true" ]]; then
      log_warn "Pruning ALL unused images (not just dangling)"
      args+=(--all)
    fi

    if [[ "${DRY_RUN_MODE}" == true ]]; then
      log_info "[DRY RUN] Would execute: docker ${kind} prune ${args[*]}"
      continue
    fi

    log_info "Pruning unused Docker ${kind}s..."
    if docker "${kind}" prune "${args[@]}" 2>&1 | while IFS= read -r line; do
      log_debug "  ${line}"
    done; then
      log_success "Pruned unused ${kind}s"
    else
      log_warn "Failed to prune ${kind}s"
    fi
  done
}

stop_containers() {
  print_section "Stopping Containers"

  if [[ "${FORCE_STOP}" == true ]]; then
    log_warn "Force stop enabled - containers will be killed immediately"
    run_compose "Killing containers" "kill $(get_service_args)"
  else
    local timeout="${CUSTOM_TIMEOUT:-${STOP_TIMEOUT}}"
    run_compose "Stopping containers (timeout: ${timeout}s)" "stop --timeout ${timeout} $(get_service_args)"
  fi
}

# Remove stopped containers; pass -v to also drop their anonymous volumes
remove_containers() {
  print_section "Removing Containers"
  run_compose "Removing containers" "rm -s -f ${1:-} $(get_service_args)"
}

# docker rmi refuses an image that any container still uses, so images shared
# with other services are kept.
remove_service_images() {
  print_section "Removing Images"

  local images=()
  mapfile -t images < <(bash -c "$(build_compose_command) config --images $(get_service_args)" 2>/dev/null | sort -u)

  if [[ ${#images[@]} -eq 0 ]]; then
    log_warn "No images found for the selected services"
    return 0
  fi

  if [[ "${DRY_RUN_MODE}" == true ]]; then
    log_info "[DRY RUN] Would remove images: ${images[*]}"
    return 0
  fi

  local image failed=0
  for image in "${images[@]}"; do
    if docker rmi "${image}" 2>&1 | while IFS= read -r line; do
      log_debug "  ${line}"
    done; then
      log_success "Removed image: ${image}"
    else
      log_warn "Kept image ${image} (still used by a container, or already removed)"
      failed=1
    fi
  done

  return "${failed}"
}

cmd_pull() {
  pull_images || die "Image pull failed"
}

cmd_deploy() {
  pull_images || die "Image pull failed"
  start_services || die "Service startup failed"
  show_service_status
  prune_resources
}

cmd_stop() {
  confirm_or_exit "stop" "y"
  stop_containers || die "Service stop failed"
  show_service_status
}

cmd_rebuild() {
  confirm_or_exit "rebuild" "y"
  stop_containers || die "Failed to stop containers"
  pull_images || die "Image pull failed"
  start_services || die "Service startup failed"
  show_service_status
}

cmd_delete() {
  local warning="This will stop and remove containers (with their anonymous volumes) and prune unused resources"
  if [[ "${PRUNE_VOLUMES}" == "true" ]] && [[ "${SERVICE_MODE}" == "all" ]]; then
    warning+=", including unused volumes via docker volume prune (PRUNE_VOLUMES=true)"
  fi
  confirm_or_exit "delete" "n" "${warning}"
  stop_containers || die "Failed to stop containers"
  remove_containers -v || die "Failed to remove containers"
  prune_resources
}

cmd_prune() {
  confirm_or_exit "prune" "n" "This will permanently delete Docker images for the selected services"
  stop_containers || die "Failed to stop containers"
  remove_containers || log_warn "Failed to remove some containers (continuing)"
  remove_service_images || log_warn "Some images could not be removed (continuing)"
}

cmd_status() {
  if [[ "${DRY_RUN_MODE}" == true ]]; then
    log_info "[DRY RUN] Would display service status"
    return 0
  fi
  if [[ "${SHOW_STATUS}" == false ]] && [[ "${SHOW_HEALTH}" == false ]] && [[ "${SHOW_STATS}" == false ]]; then
    SHOW_STATUS=true
  fi
  [[ "${SHOW_STATUS}" == true ]] && show_service_status
  [[ "${SHOW_HEALTH}" == true ]] && show_health_status
  [[ "${SHOW_STATS}" == true ]] && show_resource_usage
  return 0
}

main() {
  parse_arguments "$@"

  if [[ -z "${COMMAND}" ]]; then
    show_usage
    exit "${EXIT_SUCCESS}"
  fi

  if [[ ! "${COMMAND}" =~ ^(pull|deploy|stop|rebuild|delete|prune|status)$ ]]; then
    die "Unknown command: ${COMMAND} (see --help)" "${EXIT_INVALID_ARGUMENT}"
  fi

  resolve_compose_file
  resolve_env_file

  log_info "Command: ${COMMAND}"
  log_info "Started at: $(get_timestamp)"
  log_info "Environment tool: ${ENV_TOOL}"
  log_info "Compose file: ${COMPOSE_FILE_PATH}"
  log_info "Environment file: ${ENV_FILE_PATH}"
  [[ -n "${ENVIRONMENT}" ]] && log_info "Environment: ${ENVIRONMENT}"
  [[ "${SERVICE_MODE}" != "all" ]] && log_info "Target services: ${SELECTED_SERVICES[*]}"

  validate_prerequisites

  "cmd_${COMMAND}"

  print_section "${COMMAND^} Completed Successfully"
  if [[ -n "${LOG_FILE}" ]]; then
    log_info "Log file: ${LOG_FILE}"
  fi
  log_info "Total execution time: $(($(date +%s) - SCRIPT_START_TIME)) seconds"
}

setup_error_handling
main "$@"
