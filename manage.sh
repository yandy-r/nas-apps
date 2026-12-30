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
CUSTOM_ENV_FILE=""
ENV_FILE_PATH=""
COMMAND=""
COMPOSE_CMD=() # set by build_compose_command

SELECTED_SERVICES=()
SERVICE_MODE="all" # all | selected

SKIP_PULL=false
SKIP_CONFIRMATION=false
FORCE_STOP=false
DRY_RUN_MODE=false
CUSTOM_TIMEOUT=""

SHOW_STATS=false

show_usage() {
  cat <<EOF
Usage: ${SCRIPT_NAME} <command> [OPTIONS]

COMMANDS:
    pull                Pull images
    deploy              Pull images (unless --skip-pull), start services, prune
                        unused resources
    stop                Stop services; containers are kept
    rebuild             Pull, stop and start services (a failed pull leaves
                        the running stack untouched)
    delete              Stop and remove containers and their anonymous volumes,
                        then prune unused resources (named volumes are kept)
    prune               Stop and remove containers, then delete their images
                        (images still used by another container are kept;
                        volumes are not touched)
    status              Show service status (add --stats for resource usage)

OPTIONS:
    --service NAME, --services N1,N2
                        Target these services (default: all)
    --env-file PATH     Use a different env file (default: project-root op/local.env;
                        not allowed with ENV_TOOL=none)
    --compose PATH      Compose file (default: docker-compose.yml in the
                        project root; relative paths resolve from the current dir)
    -v, --verbose       Debug output
    -d, --dry-run       Print the commands instead of running them
    -y, --yes           Skip confirmation prompts
    --skip-pull         deploy/rebuild: do not pull images
    -f, --force         stop/delete/prune: kill instead of a graceful stop
    -t, --timeout SEC   stop/rebuild/delete/prune: stop timeout (default: ${STOP_TIMEOUT}s)
    --stats             status: also show resource usage
    -h, --help          Show this help

SETTINGS (override with env vars; defaults in scripts/config.sh, utils.sh):
    LOG_LEVEL, PULL_BEFORE_START, PULL_TIMEOUT, START_TIMEOUT,
    RECREATE_CONTAINERS, REMOVE_ORPHANS, STOP_TIMEOUT, PRUNE_IMAGES,
    PRUNE_ALL_IMAGES, PRUNE_NETWORKS, ENV_TOOL (op | none),
    COMPOSE_PROJECT_NAME

EXAMPLES:
    ${SCRIPT_NAME} deploy
    ${SCRIPT_NAME} deploy --service uptime-kuma
    ${SCRIPT_NAME} rebuild --services uptime-kuma,speedtest-tracker --yes
    ${SCRIPT_NAME} stop --force --timeout 30
    ${SCRIPT_NAME} status --stats
    ${SCRIPT_NAME} deploy --dry-run --verbose

EXIT CODES:
    0 success, 1 error, 2 missing dependency, 3 invalid argument,
    4 file not found, 5 permission denied, 130 interrupted
EOF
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
    read -ra SELECTED_SERVICES <<<"${1//,/ }"
    if [[ ${#SELECTED_SERVICES[@]} -eq 0 ]]; then
      die "Option --services requires at least one service name: $1" "${EXIT_INVALID_ARGUMENT}"
    fi
  fi
  log_debug "Services: ${SELECTED_SERVICES[*]:-all}"
}

parse_arguments() {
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
      # shellcheck disable=SC2034 # Read by scripts/utils.sh.
      LOG_LEVEL="${LOG_LEVEL_DEBUG}"
      ;;
    -d | --dry-run)
      DRY_RUN_MODE=true
      log_info "Dry run mode enabled - no changes will be made"
      ;;
    -y | --yes) SKIP_CONFIRMATION=true ;;
    -f | --force) FORCE_STOP=true ;;
    --skip-pull) SKIP_PULL=true ;;
    --stats) SHOW_STATS=true ;;
    -t | --timeout)
      require_value "$1" "${2:-}"
      CUSTOM_TIMEOUT="$2"
      [[ "${CUSTOM_TIMEOUT}" =~ ^[0-9]+$ ]] ||
        die "Timeout must be a positive integer: ${CUSTOM_TIMEOUT}" "${EXIT_INVALID_ARGUMENT}"
      shift
      ;;
    --env-file)
      require_value "$1" "${2:-}"
      CUSTOM_ENV_FILE="$2"
      shift
      ;;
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

# Only ENV_TOOL=op loads an env file, so refuse --env-file with none
resolve_env_file() {
  if [[ "${ENV_TOOL}" == none ]]; then
    [[ -z "${CUSTOM_ENV_FILE}" ]] ||
      die "--env-file cannot be used with ENV_TOOL=none, which loads no env file" "${EXIT_INVALID_ARGUMENT}"
  elif [[ -n "${CUSTOM_ENV_FILE}" ]]; then
    ENV_FILE_PATH="$(abs_path "${CUSTOM_ENV_FILE}")"
  else
    ENV_FILE_PATH="${PROJECT_ROOT}/op/local.env"
  fi
}

validate_prerequisites() {
  print_section "Validating Prerequisites"
  require_commands timeout
  check_docker

  case "${ENV_TOOL}" in
  op)
    # The loader prints what is wrong; its exit codes match the EXIT_* codes
    "${PROJECT_ROOT}/scripts/with-secrets.sh" --check --env-file "${ENV_FILE_PATH}" ||
      die "Secrets loader check failed for ${ENV_FILE_PATH}" "$?"
    ;;
  none) log_info "ENV_TOOL=none - using plain docker compose" ;;
  *) die "Invalid ENV_TOOL setting: ${ENV_TOOL} (valid: op, none)" "${EXIT_INVALID_ARGUMENT}" ;;
  esac

  validate_compose_file "${COMPOSE_FILE_PATH}"
  log_success "Prerequisites and configuration validated"
}

# Set COMPOSE_CMD, the start of every compose command
build_compose_command() {
  COMPOSE_CMD=()
  if [[ "${ENV_TOOL}" == op ]]; then
    COMPOSE_CMD+=("${PROJECT_ROOT}/scripts/with-secrets.sh" --env-file "${ENV_FILE_PATH}" --)
  fi
  COMPOSE_CMD+=(docker compose -f "${COMPOSE_FILE_PATH}")
  if [[ -n "${COMPOSE_PROJECT_NAME}" ]]; then
    COMPOSE_CMD+=(-p "${COMPOSE_PROJECT_NAME}")
  fi
}

# Print a command quoted so it can be pasted into a shell (for log messages only)
format_command() {
  local quoted
  printf -v quoted '%q ' "$@"
  printf '%s' "${quoted% }"
}

# Drop secrets-loader and docker compose warning noise from piped output, but keep
# "variable is not set" warnings: they are the main sign of a missing 1Password field.
strip_noise() {
  awk '/variable is not set/ { print; fflush(); next } /^time=|level=warning/ { next } { print; fflush() }'
}

# Log captured command output line by line with the given log function,
# after strip_noise filtering (empty lines are skipped)
log_captured() { # log_captured <log function> <output>
  local log_fn="$1" output="$2" line
  while IFS= read -r line; do
    if [[ -n "${line}" ]]; then "${log_fn}" "  ${line}"; fi
  done < <(printf '%s\n' "${output}" | strip_noise)
}

# Run a command, streaming its filtered output at info level so a failure
# shows the underlying error without --verbose. Returns the command's exit code.
run_streamed() { # run_streamed <command...>
  local exit_code=0
  "$@" 2>&1 | strip_noise | while IFS= read -r line; do
    if [[ -n "${line}" ]]; then log_info "  ${line}"; fi
  done || exit_code=$?
  return "${exit_code}"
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

# Run a compose subcommand on the selected services, or print it under --dry-run.
# Output is streamed, and the compose exit code is returned.
run_compose() { # run_compose <description> <compose args...>
  local description="$1"
  local cmd=("${COMPOSE_CMD[@]}" "${@:2}" "${SELECTED_SERVICES[@]}")

  if [[ "${DRY_RUN_MODE}" == true ]]; then
    log_info "[DRY RUN] Would execute: $(format_command "${cmd[@]}")"
    return 0
  fi

  log_info "${description}..."
  run_streamed "${cmd[@]}"
}

pull_images() {
  print_section "Pulling Images"

  local pull_cmd=("${COMPOSE_CMD[@]}" pull "${SELECTED_SERVICES[@]}")

  if [[ "${DRY_RUN_MODE}" == true ]]; then
    log_info "[DRY RUN] Would execute: $(format_command "${pull_cmd[@]}")"
    return 0
  fi

  log_info "Pulling images (timeout: ${PULL_TIMEOUT}s)..."
  log_debug "Command: $(format_command "${pull_cmd[@]}")"

  # Compose v2 already prefixes each line with the service name.
  # --foreground keeps Docker in this process group, so Ctrl-C reaches it;
  # plain timeout puts it in another group and Ctrl-C is ignored.
  local exit_code=0
  run_streamed timeout --foreground "${PULL_TIMEOUT}" "${pull_cmd[@]}" || exit_code=$?

  if [[ ${exit_code} -eq 0 ]]; then
    log_success "Images pulled"
    return 0
  fi

  if [[ ${exit_code} -eq 124 ]]; then
    log_error "Image pull timed out after ${PULL_TIMEOUT} seconds (raise PULL_TIMEOUT or check the network)"
  else
    log_error "Failed to pull images (exit code: ${exit_code})"
  fi
  return 1
}

start_services() {
  print_section "Starting Services"

  local up_cmd=("${COMPOSE_CMD[@]}" up -d)
  [[ "${REMOVE_ORPHANS}" == "true" ]] && up_cmd+=(--remove-orphans)
  case "${RECREATE_CONTAINERS}" in
  always) up_cmd+=(--force-recreate) ;;
  never) up_cmd+=(--no-recreate) ;;
  esac
  up_cmd+=("${SELECTED_SERVICES[@]}")

  if [[ "${DRY_RUN_MODE}" == true ]]; then
    log_info "[DRY RUN] Would execute: $(format_command "${up_cmd[@]}")"
    return 0
  fi

  log_info "Starting services (timeout: ${START_TIMEOUT}s)..."
  log_debug "Command: $(format_command "${up_cmd[@]}")"

  # --foreground: see pull_images (Ctrl-C must reach Docker).
  local exit_code=0
  run_streamed timeout --foreground "${START_TIMEOUT}" "${up_cmd[@]}" || exit_code=$?

  if [[ ${exit_code} -eq 0 ]]; then
    log_success "Services started"
    return 0
  fi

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

  local output exit_code=0
  output="$("${COMPOSE_CMD[@]}" ps --all --format 'table {{.Name}}\t{{.Status}}\t{{.Ports}}' "${SELECTED_SERVICES[@]}" 2>&1)" || exit_code=$?

  if [[ ${exit_code} -ne 0 ]]; then
    log_captured log_error "${output}"
    log_error "Failed to show service status (exit code: ${exit_code})"
    return 1
  fi

  log_captured log_info "${output}"
}

show_resource_usage() {
  print_section "Resource Usage"

  local ps_output line exit_code=0
  ps_output="$("${COMPOSE_CMD[@]}" ps --format '{{.Name}}' --status running "${SELECTED_SERVICES[@]}" 2>&1)" || exit_code=$?

  if [[ ${exit_code} -ne 0 ]]; then
    log_captured log_error "${ps_output}"
    log_error "Failed to list running containers (exit code: ${exit_code})"
    return 1
  fi

  local containers=()
  while IFS= read -r line; do
    if [[ "${line}" =~ ^[a-zA-Z0-9_.-]+$ ]]; then
      containers+=("${line}")
    elif [[ -n "${line}" ]]; then
      log_warn "  ${line}"
    fi
  done < <(printf '%s\n' "${ps_output}" | strip_noise)

  if [[ ${#containers[@]} -eq 0 ]]; then
    log_info "  No running containers found"
    return 0
  fi

  local stats_output stats_exit_code=0
  stats_output="$(docker stats --no-stream \
    --format "table {{.Container}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}\t{{.NetIO}}\t{{.BlockIO}}" \
    "${containers[@]}" 2>&1)" || stats_exit_code=$?

  local log_fn=log_info
  if [[ ${stats_exit_code} -ne 0 ]]; then
    log_fn=log_error
  fi
  log_captured "${log_fn}" "${stats_output}"

  if [[ ${stats_exit_code} -ne 0 ]]; then
    log_error "Failed to get container resource usage (exit code: ${stats_exit_code})"
    return 1
  fi
}

prune_resources() {
  print_section "Cleaning Up Docker Resources"

  local kinds=()
  [[ "${PRUNE_IMAGES}" == "true" ]] && kinds+=(image)
  [[ "${PRUNE_NETWORKS}" == "true" ]] && kinds+=(network)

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
    local output exit_code=0
    output="$(docker "${kind}" prune "${args[@]}" 2>&1)" || exit_code=$?

    if [[ ${exit_code} -eq 0 ]]; then
      log_captured log_debug "${output}"
      log_success "Pruned unused ${kind}s"
    else
      log_captured log_error "${output}"
      log_warn "Failed to prune ${kind}s (exit code: ${exit_code})"
    fi
  done
}

stop_containers() {
  print_section "Stopping Containers"

  if [[ "${FORCE_STOP}" == true ]]; then
    log_warn "Force stop enabled - containers will be killed immediately"
    run_compose "Killing containers" kill
  else
    local timeout="${CUSTOM_TIMEOUT:-${STOP_TIMEOUT}}"
    run_compose "Stopping containers (timeout: ${timeout}s)" stop --timeout "${timeout}"
  fi
}

# Remove stopped containers; pass -v to also drop their anonymous volumes
remove_containers() {
  print_section "Removing Containers"
  run_compose "Removing containers" rm -s -f "$@"
}

# docker rmi refuses an image that any container still uses, so images shared
# with other services are kept.
remove_service_images() {
  print_section "Removing Images"

  local images=()
  mapfile -t images < <("${COMPOSE_CMD[@]}" config --images "${SELECTED_SERVICES[@]}" 2>/dev/null | sort -u)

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
    local output exit_code=0
    output="$(docker rmi "${image}" 2>&1)" || exit_code=$?

    if [[ ${exit_code} -eq 0 ]]; then
      log_captured log_debug "${output}"
      log_success "Removed image: ${image}"
    else
      log_captured log_error "${output}"
      log_warn "Failed to remove image: ${image} (exit code: ${exit_code})"
      failed=1
    fi
  done

  return "${failed}"
}

# Pull before starting unless disabled; the explicit pull command always pulls
pull_before_start() {
  if [[ "${SKIP_PULL}" == true ]] || [[ "${PULL_BEFORE_START}" != "true" ]]; then
    print_section "Pulling Images"
    log_info "Skipping image pull (disabled by configuration or flag)"
    return 0
  fi
  pull_images
}

cmd_pull() {
  pull_images || die "Image pull failed"
}

cmd_deploy() {
  pull_before_start || die "Image pull failed"
  start_services || die "Service startup failed"
  # A failed status table must not abort deploy: the services are already up,
  # and pruning should still run.
  show_service_status || log_warn "Failed to show service status (continuing)"
  prune_resources
}

cmd_stop() {
  confirm_or_exit "stop" "y"
  stop_containers || die "Service stop failed"
  show_service_status
}

cmd_rebuild() {
  confirm_or_exit "rebuild" "y"
  # Pull first: a failed pull must leave the running stack untouched.
  pull_before_start || die "Image pull failed"
  stop_containers || die "Failed to stop containers"
  start_services || die "Service startup failed"
  show_service_status
}

cmd_delete() {
  local warning="This will stop and remove containers (with their anonymous volumes) and prune unused resources (named volumes are kept)"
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
  show_service_status || die "Failed to show service status"
  if [[ "${SHOW_STATS}" == true ]]; then
    show_resource_usage || die "Failed to show resource usage"
  fi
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
  build_compose_command

  log_info "Command: ${COMMAND}"
  log_info "Started at: $(get_timestamp)"
  log_info "Environment tool: ${ENV_TOOL}"
  log_info "Compose file: ${COMPOSE_FILE_PATH}"
  [[ -n "${ENV_FILE_PATH}" ]] && log_info "Environment file: ${ENV_FILE_PATH}"
  [[ "${SERVICE_MODE}" != "all" ]] && log_info "Target services: ${SELECTED_SERVICES[*]}"

  validate_prerequisites

  "cmd_${COMMAND}"

  print_section "${COMMAND^} Completed Successfully"
  log_info "Total execution time: $(($(date +%s) - SCRIPT_START_TIME)) seconds"
}

setup_error_handling
main "$@"
