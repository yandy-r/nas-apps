#!/usr/bin/env bash
#
# manage.sh - Unified Docker application management script
#
# This script consolidates start-apps.sh and stop-apps.sh into a single
# management interface with commands for deploy, rebuild, and delete.
#
# Usage:
#   ./manage.sh <command> [OPTIONS]
#
# Commands:
#   deploy      Start services
#   rebuild     Stop, rebuild, and restart services
#   delete      Stop and remove services with cleanup
#
# Options:
#   --service=NAME          Target a specific service
#   --services=N1,N2,N3     Target multiple services
#   --service=all           Target all services (default)
#   -h, --help              Show help message
#   -v, --verbose           Enable verbose/debug output
#   -d, --dry-run           Show what would be done without executing
#
# Author: RFamily Apps Project
# License: MIT

set -euo pipefail

#==============================================================================
# SCRIPT INITIALIZATION
#==============================================================================

# Determine script directory (must be set before sourcing utils.sh)
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly PROJECT_ROOT

# Source utility library
# shellcheck source=scripts/lib/utils.sh
if [[ ! -f "${PROJECT_ROOT}/scripts/utils.sh" ]]; then
  echo "ERROR: Cannot find utils.sh library at ${PROJECT_ROOT}/scripts/lib/utils.sh" >&2
  exit 1
fi
source "${PROJECT_ROOT}/scripts/utils.sh"

# Source configuration file
readonly CONFIG_FILE="${PROJECT_ROOT}/scripts/config.sh"
if [[ ! -f "${CONFIG_FILE}" ]]; then
  log_error "Cannot find config.sh at ${CONFIG_FILE}"
  exit "${EXIT_FILE_NOT_FOUND}"
fi
# shellcheck source=scripts/config.sh
source "${CONFIG_FILE}"

#==============================================================================
# SCRIPT CONFIGURATION
#==============================================================================

# Compose file configuration (will be set dynamically)
CUSTOM_COMPOSE_FILE=""   # Custom compose file path from --compose
COMPOSE_FILE_PATH=""     # Final resolved compose file path

# Environment configuration (will be set dynamically)
ENVIRONMENT=""           # Environment name (local, dev, staging, prod)
CUSTOM_ENV_FILE=""       # Custom env file path from --env-file
ENV_FILE_PATH=""         # Final resolved env file path

# Command to execute
COMMAND=""

# Service selection
SELECTED_SERVICES=()
SERVICE_MODE="all" # all, single, multiple

# Script options (can be overridden by command line arguments)
SKIP_PULL=false
SKIP_CONFIRMATION=false
FORCE_STOP=false
DRY_RUN_MODE=false
CUSTOM_TIMEOUT=""

# Status command options
SHOW_STATUS=false
SHOW_HEALTH=false
SHOW_STATS=false
SHOW_NETWORK=false
SHOW_SYSTEM=false
SHOW_LOGS=false
SHOW_ALL_STATUS=false

# State tracking
SERVICES_STARTED=()

#==============================================================================
# HELP FUNCTIONS
#==============================================================================

#------------------------------------------------------------------------------
# Display main usage information
#------------------------------------------------------------------------------
show_usage() {
  cat <<EOF
Usage: ${SCRIPT_NAME} [ENVIRONMENT] <command> [OPTIONS]

Unified Docker application management script.

ENVIRONMENT (optional):
    local               Use op/local.env (default if not specified)
    dev                 Use op/dev.env (or untracked .env.dev)
    staging             Use op/staging.env (or untracked .env.staging)
    prod                Use op/prod.env (or untracked .env.prod)

 COMMANDS:
     pull        Pull latest Docker images (no start)
     deploy      Start services
     stop        Stop services without removing containers
     rebuild     Stop, pull, and restart services
     delete      Stop and remove services with complete cleanup
     prune       Stop, remove containers, and delete their images
     status      Show detailed status of running services

OPTIONS:
    --service NAME          Target a specific service
    --service=NAME          (alternative format with equals sign)
    --services N1 N2 N3     Target multiple services (space-separated)
    --services N1,N2,N3     Target multiple services (comma-separated)
    --services=N1,N2,N3     (alternative format with equals sign)
    --service all           Target all services (default)
    
    --compose=PATH          Specify custom Docker Compose file path
    --env-file=PATH         Specify custom environment file path
    
    -h, --help              Show this help message or command-specific help
    -v, --verbose           Enable verbose/debug output
    -d, --dry-run           Show what would be done without executing

COMMAND-SPECIFIC OPTIONS:
    Use './manage.sh <command> --help' for detailed options per command

EXAMPLES:
    # Show help
    ${SCRIPT_NAME}
    ${SCRIPT_NAME} --help
    ${SCRIPT_NAME} deploy --help

    # Use default environment (op/local.env)
    ${SCRIPT_NAME} pull
    ${SCRIPT_NAME} deploy

    # Use specific environment
    ${SCRIPT_NAME} dev deploy
    ${SCRIPT_NAME} prod deploy --service=uptime-kuma
    ${SCRIPT_NAME} staging rebuild

    # Use custom compose file
    ${SCRIPT_NAME} deploy --compose=docker-compose.prod.yml
    
    # Use custom env file
    ${SCRIPT_NAME} deploy --env-file=.env.custom

    # Deploy a specific service (both formats work)
    ${SCRIPT_NAME} deploy --service uptime-kuma
    ${SCRIPT_NAME} deploy --service=uptime-kuma

    # Rebuild multiple services (all formats work)
    ${SCRIPT_NAME} rebuild --services uptime-kuma speedtest-tracker
    ${SCRIPT_NAME} rebuild --services uptime-kuma,speedtest-tracker
    ${SCRIPT_NAME} rebuild --services=uptime-kuma,speedtest-tracker

    # Delete all services
    ${SCRIPT_NAME} delete

    # Prune specific service (remove container and image)
    ${SCRIPT_NAME} prune --service=uptime-kuma

    # Dry run to preview actions
    ${SCRIPT_NAME} deploy --dry-run

CONFIGURATION:
    Configuration: ${PROJECT_ROOT}/scripts/config.sh
    
COMPOSE FILES:
    The default compose file is loaded from the project root (${PROJECT_ROOT}).
    Default: docker-compose.yml (in the project root)
    A relative --compose path is resolved from the current directory.
    
    Priority (highest to lowest):
    1. --compose option (custom path)
    2. Default (docker-compose.yml in the project root)
    
ENVIRONMENT FILES:
    Default and per-environment files are loaded from the project root.
    A relative --env-file path is resolved from the current directory.
    Default: op/local.env (1Password op:// references, loaded by
    scripts/with-secrets.sh; needs a signed-in op CLI)
    
    Priority (highest to lowest):
    1. --env-file option (custom path)
    2. Environment argument (op/<env>.env, else untracked .env.<env>)
    3. Default (op/local.env)

EXIT CODES:
    0   Success
    1   General error
    2   Missing dependency
    3   Invalid argument
    4   File not found
    5   Permission denied
    130 Interrupted by user

For more information, see the documentation at ${PROJECT_ROOT}/README.md

EOF
}

#------------------------------------------------------------------------------
# Display pull command help
#------------------------------------------------------------------------------
show_pull_help() {
  cat <<EOF
Usage: ${SCRIPT_NAME} pull [OPTIONS]

Pull latest Docker images without building or starting containers.

This command performs:
  1. Validates prerequisites and configuration
  2. Pulls latest Docker images from registries

OUTPUT BEHAVIOR:
  - All pull output lines prefixed with service name: [servicename]
  - Shows progress bars and layer extraction in real-time
  - Use --verbose for additional debug information

OPTIONS:
    --service NAME          Pull image for a specific service
    --service=NAME          (alternative format with equals sign)
    --services N1 N2        Pull images for multiple services (space-separated)
    --services N1,N2        Pull images for multiple services (comma-separated)
    --services=N1,N2        (alternative format with equals sign)
    --service all           Pull images for all services (default)

    -v, --verbose           Enable verbose/debug output with progress bars
    -d, --dry-run           Show what would be done without executing

EXAMPLES:
    # Pull all images
    ${SCRIPT_NAME} pull

    # Pull image for specific service (both formats work)
    ${SCRIPT_NAME} pull --service uptime-kuma
    ${SCRIPT_NAME} pull --service=uptime-kuma

    # Pull images for multiple services with verbose output (all formats work)
    ${SCRIPT_NAME} pull --services uptime-kuma speedtest-tracker --verbose
    ${SCRIPT_NAME} pull --services uptime-kuma,speedtest-tracker --verbose
    ${SCRIPT_NAME} pull --services=uptime-kuma,speedtest-tracker --verbose

    # Preview pull command without executing
    ${SCRIPT_NAME} pull --dry-run

EOF
}

#------------------------------------------------------------------------------
# Display deploy command help
#------------------------------------------------------------------------------
show_deploy_help() {
  cat <<EOF
Usage: ${SCRIPT_NAME} deploy [OPTIONS]

Deploy services with full startup and resource management.

This command performs:
  1. Validates prerequisites and configuration
  2. Pulls latest Docker images (unless --skip-pull)
  3. Starts Docker Compose services (with full output visibility)
  4. Prunes unused Docker resources (if configured)

KEY BEHAVIOR:
  - On startup failure, existing containers are NOT stopped (safe for partial deployments)
  - Image pulling prefixes all output with service name [servicename]
  - Shows real-time progress bars and layer extraction

OUTPUT BEHAVIOR:
  - All pull output lines prefixed with service name: [servicename]
  - Shows progress bars and layer extraction in real-time
  - Use --verbose for additional debug information

OPTIONS:
    --service NAME          Deploy a specific service
    --service=NAME          (alternative format with equals sign)
    --services N1 N2        Deploy multiple services (space-separated)
    --services N1,N2        Deploy multiple services (comma-separated)
    --services=N1,N2        (alternative format with equals sign)
    --service all           Deploy all services (default)

    -v, --verbose           Enable verbose/debug output with progress bars
    -d, --dry-run           Show what would be done without executing
    --skip-pull             Skip pulling latest images

EXAMPLES:
    # Deploy all services
    ${SCRIPT_NAME} deploy

    # Deploy specific service (both formats work)
    ${SCRIPT_NAME} deploy --service uptime-kuma
    ${SCRIPT_NAME} deploy --service=uptime-kuma

    # Deploy without pulling images
    ${SCRIPT_NAME} deploy --skip-pull

    # Deploy with verbose output to debug issues
    ${SCRIPT_NAME} deploy --verbose

ENVIRONMENT:
    PULL_BEFORE_START       Override pull behavior (true/false)

EOF
}

#------------------------------------------------------------------------------
# Display stop command help
#------------------------------------------------------------------------------
show_stop_help() {
  cat <<EOF
Usage: ${SCRIPT_NAME} stop [OPTIONS]

Stop running services without removing containers or volumes.

This command performs:
  1. Validates prerequisites and configuration
  2. Stops containers gracefully (or with force)

This is similar to 'docker compose stop' - containers are stopped but not removed,
allowing you to restart them later without data loss.

OPTIONS:
    --service NAME          Stop a specific service
    --service=NAME          (alternative format with equals sign)
    --services N1 N2        Stop multiple services (space-separated)
    --services N1,N2        Stop multiple services (comma-separated)
    --services=N1,N2        (alternative format with equals sign)
    --service all           Stop all services (default)

    -v, --verbose           Enable verbose/debug output
    -d, --dry-run           Show what would be done without executing
    -y, --yes               Skip confirmation prompts
    -f, --force             Force stop (SIGKILL, no graceful shutdown)
    -t, --timeout SEC       Override stop timeout (default: ${STOP_TIMEOUT}s)

EXAMPLES:
    # Stop all services
    ${SCRIPT_NAME} stop

    # Stop specific service (both formats work)
    ${SCRIPT_NAME} stop --service uptime-kuma
    ${SCRIPT_NAME} stop --service=uptime-kuma

    # Stop multiple services without confirmation (all formats work)
    ${SCRIPT_NAME} stop --services uptime-kuma speedtest-tracker --yes
    ${SCRIPT_NAME} stop --services=uptime-kuma,speedtest-tracker --yes

    # Force stop without graceful shutdown
    ${SCRIPT_NAME} stop --force

    # Stop with custom timeout
    ${SCRIPT_NAME} stop --timeout 30 --yes

ENVIRONMENT:
    STOP_TIMEOUT            Graceful shutdown timeout in seconds

NOTE:
    Use 'delete' command if you want to stop AND remove containers.
    Use 'stop' when you want to temporarily stop services and restart them later.

EOF
}

#------------------------------------------------------------------------------
# Display rebuild command help
#------------------------------------------------------------------------------
show_rebuild_help() {
  cat <<EOF
Usage: ${SCRIPT_NAME} rebuild [OPTIONS]

Stop services, pull latest images, and restart with full deployment cycle.

This command performs:
  1. Stops running services gracefully
  2. Pulls latest images
  3. Starts services

OUTPUT BEHAVIOR:
  - All pull output lines prefixed with service name: [servicename]
  - Shows progress bars and layer extraction in real-time
  - Use --verbose for additional debug information

OPTIONS:
    --service NAME          Rebuild a specific service
    --service=NAME          (alternative format with equals sign)
    --services N1 N2        Rebuild multiple services (space-separated)
    --services N1,N2        Rebuild multiple services (comma-separated)
    --services=N1,N2        (alternative format with equals sign)
    --service all           Rebuild all services (default)

    -v, --verbose           Enable verbose/debug output with progress bars
    -d, --dry-run           Show what would be done without executing
    -y, --yes               Skip confirmation prompts
    -t, --timeout SEC       Override stop timeout (default: ${STOP_TIMEOUT}s)
    --skip-pull             Skip pulling latest images

EXAMPLES:
    # Rebuild all services
    ${SCRIPT_NAME} rebuild

    # Rebuild specific service (both formats work)
    ${SCRIPT_NAME} rebuild --service uptime-kuma
    ${SCRIPT_NAME} rebuild --service=uptime-kuma

    # Rebuild multiple services without confirmation (all formats work)
    ${SCRIPT_NAME} rebuild --services uptime-kuma speedtest-tracker --yes
    ${SCRIPT_NAME} rebuild --services=uptime-kuma,speedtest-tracker --yes

    # Quick rebuild with custom timeout
    ${SCRIPT_NAME} rebuild --timeout 30

EOF
}

#------------------------------------------------------------------------------
# Display delete command help
#------------------------------------------------------------------------------
show_delete_help() {
  cat <<EOF
Usage: ${SCRIPT_NAME} delete [OPTIONS]

Stop and completely remove services with cleanup.

This command performs:
  1. Stops containers (gracefully or forced)
  2. Removes containers and networks
  3. Optionally removes volumes
  4. Prunes unused resources (images, networks, volumes)

OPTIONS:
    --service NAME          Delete a specific service
    --service=NAME          (alternative format with equals sign)
    --services N1 N2        Delete multiple services (space-separated)
    --services N1,N2        Delete multiple services (comma-separated)
    --services=N1,N2        (alternative format with equals sign)
    --service all           Delete all services (default)

    -v, --verbose           Enable verbose/debug output
    -d, --dry-run           Show what would be done without executing
    -y, --yes               Skip confirmation prompts
    -f, --force             Force stop (SIGKILL, no graceful shutdown)
    -t, --timeout SEC       Override stop timeout (default: ${STOP_TIMEOUT}s)

EXAMPLES:
    # Delete all services with confirmation
    ${SCRIPT_NAME} delete

    # Delete specific service (both formats work)
    ${SCRIPT_NAME} delete --service uptime-kuma
    ${SCRIPT_NAME} delete --service=uptime-kuma

    # Delete all without confirmation
    ${SCRIPT_NAME} delete --yes

    # Force delete without graceful shutdown
    ${SCRIPT_NAME} delete --force

    # Delete with custom timeout
    ${SCRIPT_NAME} delete --timeout 30 --yes

ENVIRONMENT:
    PRUNE_IMAGES            Prune unused images (true/false)
    PRUNE_NETWORKS          Prune unused networks (true/false)
    PRUNE_VOLUMES           Prune unused volumes (true/false)
    STOP_TIMEOUT            Graceful shutdown timeout in seconds

WARNING:
    The delete command removes containers and their anonymous volumes, then
    prunes unused images and networks. Named volumes are kept. With
    PRUNE_VOLUMES=true (all-service runs only), it also runs
    'docker volume prune', which deletes unused volume data (on Docker 23+
    only unused anonymous volumes; named volumes still need --all).

EOF
}

#------------------------------------------------------------------------------
# Display prune command help
#------------------------------------------------------------------------------
show_prune_help() {
  cat <<EOF
Usage: ${SCRIPT_NAME} prune [OPTIONS]

Stop containers, remove them, and delete their associated images.

This command performs:
  1. Stops containers (gracefully or forced)
  2. Removes containers
  3. Deletes the services' Docker images (Docker keeps any image that a
     container still uses, such as one shared with another service)

Unlike 'delete', this does NOT prune volumes.

OPTIONS:
    --service NAME          Prune a specific service
    --service=NAME          (alternative format with equals sign)
    --services N1 N2        Prune multiple services (space-separated)
    --services N1,N2        Prune multiple services (comma-separated)
    --services=N1,N2        (alternative format with equals sign)
    --service all           Prune all services (default)

    -v, --verbose           Enable verbose/debug output
    -d, --dry-run           Show what would be done without executing
    -y, --yes               Skip confirmation prompts
    -f, --force             Force stop (SIGKILL, no graceful shutdown)
    -t, --timeout SEC       Override stop timeout (default: ${STOP_TIMEOUT}s)

EXAMPLES:
    # Prune all services with confirmation
    ${SCRIPT_NAME} prune

    # Prune specific service (both formats work)
    ${SCRIPT_NAME} prune --service uptime-kuma
    ${SCRIPT_NAME} prune --service=uptime-kuma

    # Prune multiple services without confirmation (all formats work)
    ${SCRIPT_NAME} prune --services uptime-kuma speedtest-tracker --yes
    ${SCRIPT_NAME} prune --services=uptime-kuma,speedtest-tracker --yes

    # Force prune without graceful shutdown
    ${SCRIPT_NAME} prune --force

    # Prune with custom timeout
    ${SCRIPT_NAME} prune --timeout 30 --yes

BEHAVIOR:
    - Images still used by any container are kept (docker rmi refuses them)
    - Volumes are NOT affected by this command

WARNING:
    This command will permanently delete Docker images. You will need to
    pull images again to redeploy services.

EOF
}

#------------------------------------------------------------------------------
# Display status command help
#------------------------------------------------------------------------------
show_status_help() {
  cat <<EOF
Usage: ${SCRIPT_NAME} status [OPTIONS]

Show detailed status information about running Docker services.

By default, shows basic service status. Use flags to show additional sections.

OPTIONS:
     --service NAME          Show status for a specific service
     --service=NAME          (alternative format with equals sign)
     --services N1 N2        Show status for multiple services (space-separated)
     --services N1,N2        Show status for multiple services (comma-separated)
     --services=N1,N2        (alternative format with equals sign)
     --service all           Show status for all services (default)

     --all                   Show all status sections
     --status                Show service status (container state, ports)
     --health                Show health check status
     --stats                 Show resource usage (CPU, memory, network, I/O)
     --network               Show network information
     --system                Show Docker system information
     --logs                  Show recent logs (last 3 lines per service)

     -v, --verbose           Enable verbose/debug output
     -d, --dry-run           Show what would be done without executing

EXAMPLES:
     # Show basic service status (default)
     ${SCRIPT_NAME} status

     # Show all status sections
     ${SCRIPT_NAME} status --all

     # Show only resource usage statistics
     ${SCRIPT_NAME} status --stats

     # Show service status and health checks
     ${SCRIPT_NAME} status --status --health

     # Show resource usage for specific service
     ${SCRIPT_NAME} status --service uptime-kuma --stats

     # Show everything for multiple services
     ${SCRIPT_NAME} status --services uptime-kuma stirling-pdf --all

AVAILABLE SECTIONS:
     --status                Current state of each service container
     --health                Health check results for services with health checks
     --stats                 CPU, memory, network, and disk I/O statistics
     --network               Network configuration and connectivity
     --system                Docker daemon and host system info
     --logs                  Recent log output from running containers

EOF
}

#==============================================================================
# CUSTOM FUNCTIONS
#==============================================================================

#------------------------------------------------------------------------------
# Custom cleanup function
#------------------------------------------------------------------------------
# shellcheck disable=SC2317,SC2329 # Invoked indirectly by the EXIT trap in utils.sh.
cleanup_on_exit() {
  if [[ "${CLEANUP_PERFORMED}" -eq 1 ]]; then
    return 0
  fi

  CLEANUP_PERFORMED=1

  log_debug "Performing cleanup..."

  local end_time
  end_time="$(date +%s)"
  local duration=$((end_time - SCRIPT_START_TIME))

  log_debug "Total execution time: ${duration} seconds"
}

#------------------------------------------------------------------------------
# Parse service selection arguments
# Supports: "all", "service1", "service1,service2", "service1 service2"
#------------------------------------------------------------------------------
parse_service_selection() {
  local service_arg="$1"

  if [[ "${service_arg}" == "all" ]]; then
    SERVICE_MODE="all"
    SELECTED_SERVICES=()
    log_debug "Service mode: all services"
  elif [[ "${service_arg}" == *","* ]]; then
    # Comma-separated list
    SERVICE_MODE="multiple"
    IFS=',' read -ra SELECTED_SERVICES <<<"${service_arg}"
    log_debug "Service mode: multiple (${SELECTED_SERVICES[*]})"
  elif [[ "${service_arg}" == *" "* ]]; then
    # Space-separated list
    SERVICE_MODE="multiple"
    read -ra SELECTED_SERVICES <<<"${service_arg}"
    log_debug "Service mode: multiple (${SELECTED_SERVICES[*]})"
  else
    # Single service
    SERVICE_MODE="single"
    SELECTED_SERVICES=("${service_arg}")
    log_debug "Service mode: single (${service_arg})"
  fi
}

#------------------------------------------------------------------------------
# Parse command line arguments
#------------------------------------------------------------------------------
parse_arguments() {
  # First argument could be environment name (local/dev/staging/prod) or command
  if [[ $# -gt 0 ]] && [[ ! "$1" =~ ^- ]]; then
    # Check if it's a valid environment name
    if [[ "$1" =~ ^(local|dev|staging|prod)$ ]]; then
      ENVIRONMENT="$1"
      log_debug "Environment set to: ${ENVIRONMENT}"
      shift
    fi
    
    # Next argument should be the command (if provided)
    if [[ $# -gt 0 ]] && [[ ! "$1" =~ ^- ]]; then
      COMMAND="$1"
      shift
    fi
  fi

  while [[ $# -gt 0 ]]; do
    case $1 in
    -h | --help)
      case "${COMMAND}" in
      pull)
        show_pull_help
        ;;
      deploy)
        show_deploy_help
        ;;
      stop)
        show_stop_help
        ;;
      rebuild)
        show_rebuild_help
        ;;
       delete)
         show_delete_help
         ;;
       prune)
         show_prune_help
         ;;
       status)
         show_status_help
         ;;
       *)
         show_usage
         ;;
      esac
      exit "${EXIT_SUCCESS}"
      ;;
    -v | --verbose)
      export LOG_LEVEL="${LOG_LEVEL_DEBUG}"
      export VERBOSE=true
      log_debug "Verbose mode enabled"
      shift
      ;;
    -d | --dry-run)
      DRY_RUN_MODE=true
      export DRY_RUN=true
      log_info "Dry run mode enabled - no changes will be made"
      shift
      ;;
    -y | --yes)
      SKIP_CONFIRMATION=true
      log_debug "Confirmation prompts disabled"
      shift
      ;;
    -f | --force)
      FORCE_STOP=true
      log_debug "Force stop mode enabled"
      shift
      ;;
    -t | --timeout)
      if [[ -z "${2:-}" ]] || [[ "${2}" =~ ^- ]]; then
        die "Option --timeout requires a numeric argument" "${EXIT_INVALID_ARGUMENT}"
      fi
      if ! [[ "${2}" =~ ^[0-9]+$ ]]; then
        die "Timeout must be a positive integer: ${2}" "${EXIT_INVALID_ARGUMENT}"
      fi
      CUSTOM_TIMEOUT="${2}"
      log_debug "Custom timeout set: ${CUSTOM_TIMEOUT}s"
      shift 2
      ;;
    --skip-pull)
      SKIP_PULL=true
      log_debug "Image pull will be skipped"
      shift
      ;;
    --all)
      SHOW_ALL_STATUS=true
      log_debug "Show all status sections enabled"
      shift
      ;;
    --status)
      SHOW_STATUS=true
      log_debug "Show status section enabled"
      shift
      ;;
    --health)
      SHOW_HEALTH=true
      log_debug "Show health section enabled"
      shift
      ;;
    --stats)
      SHOW_STATS=true
      log_debug "Show stats section enabled"
      shift
      ;;
    --network)
      SHOW_NETWORK=true
      log_debug "Show network section enabled"
      shift
      ;;
    --system)
      SHOW_SYSTEM=true
      log_debug "Show system section enabled"
      shift
      ;;
    --logs)
      SHOW_LOGS=true
      log_debug "Show logs section enabled"
      shift
      ;;
    --env-file=*)
      CUSTOM_ENV_FILE="${1#*=}"
      log_debug "Custom env file set: ${CUSTOM_ENV_FILE}"
      shift
      ;;
    --env-file)
      if [[ -z "${2:-}" ]] || [[ "${2}" =~ ^- ]]; then
        die "Option --env-file requires a file path argument" "${EXIT_INVALID_ARGUMENT}"
      fi
      CUSTOM_ENV_FILE="${2}"
      log_debug "Custom env file set: ${CUSTOM_ENV_FILE}"
      shift 2
      ;;
    --compose=*)
      CUSTOM_COMPOSE_FILE="${1#*=}"
      log_debug "Custom compose file set: ${CUSTOM_COMPOSE_FILE}"
      shift
      ;;
    --compose)
      if [[ -z "${2:-}" ]] || [[ "${2}" =~ ^- ]]; then
        die "Option --compose requires a file path argument" "${EXIT_INVALID_ARGUMENT}"
      fi
      CUSTOM_COMPOSE_FILE="${2}"
      log_debug "Custom compose file set: ${CUSTOM_COMPOSE_FILE}"
      shift 2
      ;;
    --service=*)
      parse_service_selection "${1#*=}"
      shift
      ;;
    --service)
      if [[ -z "${2:-}" ]] || [[ "${2}" =~ ^- ]]; then
        die "Option --service requires a service name argument" "${EXIT_INVALID_ARGUMENT}"
      fi
      parse_service_selection "${2}"
      shift 2
      ;;
    --services=*)
      parse_service_selection "${1#*=}"
      shift
      ;;
    --services)
      if [[ -z "${2:-}" ]] || [[ "${2}" =~ ^- ]]; then
        die "Option --services requires service name argument(s)" "${EXIT_INVALID_ARGUMENT}"
      fi
      # Collect all service arguments (space-separated) until we hit another option or end
      local services_list=""
      shift
      while [[ $# -gt 0 ]] && [[ ! "$1" =~ ^- ]]; do
        if [[ -z "${services_list}" ]]; then
          services_list="$1"
        else
          services_list="${services_list} $1"
        fi
        shift
      done
      parse_service_selection "${services_list}"
      # Don't shift again - we've already consumed all service args
      continue
      ;;
    *)
      log_error "Unknown option: $1"
      show_usage
      exit "${EXIT_INVALID_ARGUMENT}"
      ;;
    esac
  done

  # Validate conflicting options
  if [[ -n "${ENVIRONMENT}" ]] && [[ -n "${CUSTOM_ENV_FILE}" ]]; then
    die "Cannot use both environment argument and --env-file option together" "${EXIT_INVALID_ARGUMENT}"
  fi
}

#------------------------------------------------------------------------------
# Resolve compose file path based on arguments
#------------------------------------------------------------------------------
resolve_compose_file() {
  # Priority: --compose > default (docker-compose.yml in the project root)
  
  if [[ -n "${CUSTOM_COMPOSE_FILE}" ]]; then
    # Custom compose file specified with --compose
    if [[ "${CUSTOM_COMPOSE_FILE}" =~ ^/ ]]; then
      # Absolute path
      COMPOSE_FILE_PATH="${CUSTOM_COMPOSE_FILE}"
    else
      # Relative path - resolve from current directory
      COMPOSE_FILE_PATH="$(pwd)/${CUSTOM_COMPOSE_FILE}"
    fi
    log_debug "Using custom compose file: ${COMPOSE_FILE_PATH}"
  else
    # Default to docker-compose.yml in the project root
    COMPOSE_FILE_PATH="${PROJECT_ROOT}/docker-compose.yml"
    log_debug "Using default compose file: ${COMPOSE_FILE_PATH}"
  fi
  
  # Make path absolute
  if [[ -f "${COMPOSE_FILE_PATH}" ]]; then
    COMPOSE_FILE_PATH="$(cd "$(dirname "${COMPOSE_FILE_PATH}")" && pwd)/$(basename "${COMPOSE_FILE_PATH}")"
  fi
}

#------------------------------------------------------------------------------
# Resolve environment file path based on arguments
#------------------------------------------------------------------------------
resolve_env_file() {
  # Priority: --env-file > environment argument > default (op/local.env)
  
  if [[ -n "${CUSTOM_ENV_FILE}" ]]; then
    # Custom env file specified with --env-file
    if [[ "${CUSTOM_ENV_FILE}" =~ ^/ ]]; then
      # Absolute path
      ENV_FILE_PATH="${CUSTOM_ENV_FILE}"
    else
      # Relative path - resolve from current directory
      ENV_FILE_PATH="$(pwd)/${CUSTOM_ENV_FILE}"
    fi
    log_debug "Using custom env file: ${ENV_FILE_PATH}"
  elif [[ -n "${ENVIRONMENT}" ]]; then
    # Environment specified (local, dev, staging, prod): prefer the tracked
    # 1Password template, fall back to an untracked plain .env.<env> file
    ENV_FILE_PATH="${PROJECT_ROOT}/op/${ENVIRONMENT}.env"
    if [[ ! -f "${ENV_FILE_PATH}" ]] && [[ -f "${PROJECT_ROOT}/.env.${ENVIRONMENT}" ]]; then
      ENV_FILE_PATH="${PROJECT_ROOT}/.env.${ENVIRONMENT}"
    fi
    log_debug "Using environment '${ENVIRONMENT}' file: ${ENV_FILE_PATH}"
  else
    # Default to the local 1Password template in the project root
    ENV_FILE_PATH="${PROJECT_ROOT}/op/local.env"
    log_debug "Using default env file: ${ENV_FILE_PATH}"
  fi
  
  # Make path absolute
  if [[ -f "${ENV_FILE_PATH}" ]]; then
    ENV_FILE_PATH="$(cd "$(dirname "${ENV_FILE_PATH}")" && pwd)/$(basename "${ENV_FILE_PATH}")"
  fi
}

#------------------------------------------------------------------------------
# Validate all prerequisites
#------------------------------------------------------------------------------
validate_prerequisites() {
  print_section "Validating Prerequisites"

  # Check for required commands
  log_info "Checking for required commands..."
  require_commands docker grep awk sed

  # Check Docker and Docker Compose
  log_info "Checking Docker installation..."
  check_docker

  # Check for environment tool based on configuration
  case "${ENV_TOOL}" in
  op)
    # with-secrets.sh needs op only when the env file has op:// references
    log_info "Checking secrets loader for ${ENV_FILE_PATH}..."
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
  none)
    log_info "No environment tool configured - using standard docker compose"
    ;;
  *)
    log_error "Invalid ENV_TOOL setting: ${ENV_TOOL}"
    log_error "Valid options: op, none"
    exit "${EXIT_INVALID_ARGUMENT}"
    ;;
  esac

  log_success "All prerequisites validated"
}

#------------------------------------------------------------------------------
# Validate configuration files
#------------------------------------------------------------------------------
validate_configuration() {
  print_section "Validating Configuration Files"

  # Check if environment file exists
  log_info "Validating environment file: ${ENV_FILE_PATH}"
  validate_env_file "${ENV_FILE_PATH}"

  # Check if docker-compose.yml exists
  log_info "Validating Docker Compose file: ${COMPOSE_FILE_PATH}"
  validate_compose_file "${COMPOSE_FILE_PATH}"

  log_debug "Skipping environment validation (values come from 1Password)"

  log_success "Configuration files validated"
}

#------------------------------------------------------------------------------
# Build docker compose command with appropriate environment tool
#------------------------------------------------------------------------------
build_compose_command() {
  local compose_cmd=""

  case "${ENV_TOOL}" in
  op)
    compose_cmd="$(printf '%q' "${PROJECT_ROOT}/scripts/with-secrets.sh") --env-file $(printf '%q' "${ENV_FILE_PATH}") -- docker compose"
    ;;
  none)
    compose_cmd="docker compose"
    ;;
  esac

  # Add compose file
  compose_cmd="${compose_cmd} -f ${COMPOSE_FILE_PATH}"

  # Add project name if specified
  if [[ -n "${COMPOSE_PROJECT_NAME}" ]]; then
    compose_cmd="${compose_cmd} -p ${COMPOSE_PROJECT_NAME}"
  fi

  echo "${compose_cmd}"
}

#------------------------------------------------------------------------------
# Get service arguments for docker compose commands
#------------------------------------------------------------------------------
get_service_args() {
  if [[ "${SERVICE_MODE}" == "all" ]]; then
    echo ""
  else
    echo "${SELECTED_SERVICES[*]}"
  fi
}

#------------------------------------------------------------------------------
# Drop secrets-loader and docker compose warning noise from piped output
#------------------------------------------------------------------------------
strip_noise() {
  grep -Ev '^\[op\]|injecting env|^time=|level=warning|variable is not set|Defaulting to' || true
}

#------------------------------------------------------------------------------
# Ask before a destructive command unless --yes or --dry-run; exit if declined
#------------------------------------------------------------------------------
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

#------------------------------------------------------------------------------
# Pull latest Docker images
#------------------------------------------------------------------------------
pull_images() {
  print_section "Pulling Latest Docker Images"

  # Check if pull should be skipped
  if [[ "${SKIP_PULL}" == true ]] || [[ "${PULL_BEFORE_START}" != "true" ]]; then
    log_info "Skipping image pull (disabled by configuration or flag)"
    return 0
  fi

  local compose_cmd
  compose_cmd="$(build_compose_command)"

  local service_args
  service_args="$(get_service_args)"

  # Build pull command
  # Without --quiet, docker compose pull shows service names and progress bars
  # This provides visibility without verbose layer-by-layer output
  local pull_cmd="${compose_cmd} pull ${service_args}"

  if [[ "${DRY_RUN_MODE}" == true ]]; then
    log_info "[DRY RUN] Would execute: ${pull_cmd}"
    return 0
  fi

  log_info "Pulling images (timeout: ${PULL_TIMEOUT}s)..."
  log_debug "Command: ${pull_cmd}"

  # Execute pull with timeout - capture output for error reporting
  local output_file
  output_file="$(mktemp)"
  # shellcheck disable=SC2064 # Expand now: a RETURN trap outlives this function's locals.
  trap "rm -f '${output_file}'" RETURN
  
  local current_service=""
  if timeout "${PULL_TIMEOUT}" bash -c "${pull_cmd}" 2>&1 | tee "${output_file}" | strip_noise | while IFS= read -r line; do
    # Track which service is being pulled (handle optional leading space)
    if [[ "${line}" =~ ^[[:space:]]*([a-zA-Z0-9_-]+)[[:space:]]+Pulling ]]; then
      current_service="${BASH_REMATCH[1]}"
      continue
    fi

    # Show completion message with service name (handle optional leading space)
    if [[ "${line}" =~ ^[[:space:]]*([a-zA-Z0-9_-]+)[[:space:]]+Pulled ]]; then
      current_service="${BASH_REMATCH[1]}"
      log_success "[${current_service}] Pulled"
      continue
    fi

    # Prefix all lines with current service name if known
    # Strip leading/trailing whitespace from line
    line="${line#"${line%%[![:space:]]*}"}"  # Remove leading whitespace
    line="${line%"${line##*[![:space:]]}"}"  # Remove trailing whitespace
    
    if [[ -n "${current_service}" ]] && [[ -n "${line}" ]]; then
      echo "[${current_service}] ${line}"
    elif [[ -n "${line}" ]]; then
      echo "  ${line}"
    fi
  done; then
    log_success "Images pulled successfully"
    return 0
  else
    local exit_code=$?
    log_error ""
    log_error "Docker pull error output:"
    
    # Show last 20 lines of error output
    tail -20 "${output_file}" | strip_noise | while IFS= read -r line; do
      if [[ -n "${line}" ]]; then log_error "  ${line}"; fi
    done
    
    log_error ""
    if [[ ${exit_code} -eq 124 ]]; then
      log_error "Image pull timed out after ${PULL_TIMEOUT} seconds"
      log_error "Try increasing PULL_TIMEOUT in config or check network connectivity"
    else
      log_error "Failed to pull images (exit code: ${exit_code})"
      log_error "Fix the errors above and try again"
    fi
    return 1
  fi
}

#------------------------------------------------------------------------------
# Start Docker Compose services
#------------------------------------------------------------------------------
start_services() {
  print_section "Starting Docker Compose Services"

  local compose_cmd
  compose_cmd="$(build_compose_command)"

  local service_args
  service_args="$(get_service_args)"

  # Build docker compose up command
  local up_cmd="${compose_cmd} up -d"

  # Add remove orphans flag if configured
  if [[ "${REMOVE_ORPHANS}" == "true" ]]; then
    up_cmd="${up_cmd} --remove-orphans"
  fi

  # Add recreate option based on configuration
  case "${RECREATE_CONTAINERS}" in
  always)
    up_cmd="${up_cmd} --force-recreate"
    ;;
  never)
    up_cmd="${up_cmd} --no-recreate"
    ;;
  changed)
    # Default behavior - no flag needed
    ;;
  esac

  # Add service arguments
  up_cmd="${up_cmd} ${service_args}"

  if [[ "${DRY_RUN_MODE}" == true ]]; then
    log_info "[DRY RUN] Would execute: ${up_cmd}"
    return 0
  fi

  log_info "Starting services (timeout: ${START_TIMEOUT}s)..."
  log_debug "Command: ${up_cmd}"

  # Create temporary file to capture output
  local output_file
  output_file="$(mktemp)"
  # shellcheck disable=SC2064 # Expand now: a RETURN trap outlives this function's locals.
  trap "rm -f '${output_file}'" RETURN

  # Execute docker compose up with timeout
  if timeout "${START_TIMEOUT}" bash -c "${up_cmd}" >"${output_file}" 2>&1; then
    log_success "Services started successfully"

    # Show all output at INFO level, filtering noise
    strip_noise <"${output_file}" | while IFS= read -r line; do
      if [[ -n "${line}" ]]; then log_info "  ${line}"; fi
    done

    # Get list of started services
    if [[ "${SERVICE_MODE}" == "all" ]]; then
      # Filter out op messages and docker compose warnings, keep only valid service names
      mapfile -t SERVICES_STARTED < <(bash -c "${compose_cmd} ps --services" 2>&1 |
        strip_noise | grep -E '^[a-zA-Z0-9_-]+$')
    else
      SERVICES_STARTED=("${SELECTED_SERVICES[@]}")
    fi
    log_debug "Started services: ${SERVICES_STARTED[*]}"

    return 0
  else
    local exit_code=$?
    log_error "Failed to start services (exit code: ${exit_code})"
    log_error ""
    log_error "Docker Compose error output:"
    
    # Show error output, filtering noise but keeping actual errors
    strip_noise <"${output_file}" | while IFS= read -r line; do
      if [[ -n "${line}" ]]; then log_error "  ${line}"; fi
    done

    log_error ""
    if [[ ${exit_code} -eq 124 ]]; then
      log_error "Service startup timed out after ${START_TIMEOUT} seconds"
      log_error "Check if containers are taking too long to start or increase START_TIMEOUT"
    else
      log_error "Fix the errors above and try again"
    fi

    log_warn "Startup failed - existing containers are left as they are. Fix configuration and retry."
    return 1
  fi
}

#------------------------------------------------------------------------------
# Display service status
#------------------------------------------------------------------------------
show_service_status() {
  print_section "Service Status"

  if [[ "${DRY_RUN_MODE}" == true ]]; then
    log_info "[DRY RUN] Would display service status"
    return 0
  fi

  log_info "Current service status:"

  # Get service status
  local compose_cmd
  compose_cmd="$(build_compose_command)"
  bash -c "${compose_cmd} ps --format 'table {{.Name}}\t{{.Status}}\t{{.Ports}}'" 2>&1 | strip_noise |
    while IFS= read -r line; do
      log_info "  ${line}"
    done

  # Show resource usage summary
  log_info ""
  log_info "Docker resource usage:"
  docker system df --format "table {{.Type}}\t{{.TotalCount}}\t{{.Size}}" 2>&1 | while IFS= read -r line; do
    log_info "  ${line}"
  done
}

#------------------------------------------------------------------------------
# Display comprehensive service status information
#------------------------------------------------------------------------------
show_detailed_status() {
  if [[ "${DRY_RUN_MODE}" == true ]]; then
    log_info "[DRY RUN] Would display detailed service status"
    return 0
  fi

  local compose_cmd
  compose_cmd="$(build_compose_command)"

  # Get list of services to check
  local services_to_check=()
  if [[ "${SERVICE_MODE}" == "all" ]]; then
    # Get all services from compose file
    mapfile -t services_to_check < <(bash -c "${compose_cmd} config --services" 2>&1 | strip_noise | grep -E '^[a-zA-Z0-9_-]+$')
  else
    services_to_check=("${SELECTED_SERVICES[@]}")
  fi

  if [[ ${#services_to_check[@]} -eq 0 ]]; then
    log_warn "No services found to check status for"
    return 0
  fi

  # Determine which sections to show
  local show_status_section="${SHOW_STATUS}"
  local show_health_section="${SHOW_HEALTH}"
  local show_stats_section="${SHOW_STATS}"
  local show_network_section="${SHOW_NETWORK}"
  local show_system_section="${SHOW_SYSTEM}"
  local show_logs_section="${SHOW_LOGS}"

  # If --all is specified, show everything
  if [[ "${SHOW_ALL_STATUS}" == true ]]; then
    show_status_section=true
    show_health_section=true
    show_stats_section=true
    show_network_section=true
    show_system_section=true
    show_logs_section=true
  fi

  # If no specific sections requested, default to showing basic status only
  if [[ "${show_status_section}" == false ]] && \
     [[ "${show_health_section}" == false ]] && \
     [[ "${show_stats_section}" == false ]] && \
     [[ "${show_network_section}" == false ]] && \
     [[ "${show_system_section}" == false ]] && \
     [[ "${show_logs_section}" == false ]]; then
    show_status_section=true
  fi

  # Section 1: Service Status
  if [[ "${show_status_section}" == true ]]; then
    print_section "Service Status"
    log_info "Container status for ${#services_to_check[@]} service(s):"
    echo ""

    local service_args=""
    if [[ "${SERVICE_MODE}" != "all" ]]; then
      service_args="$(printf '%q ' "${services_to_check[@]}")"
    fi

    bash -c "${compose_cmd} ps --format 'table {{.Name}}\t{{.Status}}\t{{.Ports}}' ${service_args}" 2>&1 | strip_noise |
      while IFS= read -r line; do
        echo "  ${line}"
      done
    echo ""
  fi

  # Section 2: Health Status
  if [[ "${show_health_section}" == true ]]; then
    print_section "Health Status"
    log_info "Health check status:"
    echo ""

    local has_health_checks=false
    for service in "${services_to_check[@]}"; do
      local container_name
      container_name=$(bash -c "${compose_cmd} ps --all --format '{{.Name}}' ${service}" 2>&1 | strip_noise | head -1)

      if [[ -n "${container_name}" ]]; then
        local health_status
        health_status=$(docker inspect --format='{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "${container_name}" 2>/dev/null || echo "none")

        if [[ "${health_status}" != "none" ]] && [[ -n "${health_status}" ]]; then
          has_health_checks=true
          case "${health_status}" in
            healthy)
              echo "  ✓ ${service}: ${health_status}"
              ;;
            unhealthy)
              echo "  ✗ ${service}: ${health_status}"
              ;;
            starting)
              echo "  ⋯ ${service}: ${health_status}"
              ;;
            *)
              echo "  · ${service}: ${health_status}"
              ;;
          esac
        fi
      fi
    done

    if [[ "${has_health_checks}" == false ]]; then
      echo "  No services with health checks configured"
    fi
    echo ""
  fi

  # Section 3: Resource Usage
  if [[ "${show_stats_section}" == true ]]; then
    print_section "Resource Usage"
    log_info "Container resource usage:"
    echo ""

    # Get stats for running containers
    local running_containers
    mapfile -t running_containers < <(bash -c "${compose_cmd} ps --format '{{.Name}}' --status running" 2>&1 | strip_noise)

    if [[ ${#running_containers[@]} -gt 0 ]]; then
      # Print header
      printf "  %-20s %-10s %-25s %-10s %-20s %-20s\n" \
        "CONTAINER" "CPU %" "MEM USAGE / LIMIT" "MEM %" "NET I/O" "BLOCK I/O"
      printf "  %s\n" "────────────────────────────────────────────────────────────────────────────────────────────────────────────────────"

      # Build list of containers to check based on service filter
      local containers_to_show=()
      for container in "${running_containers[@]}"; do
        for service in "${services_to_check[@]}"; do
          if [[ "${container}" == *"${service}"* ]]; then
            containers_to_show+=("${container}")
            break
          fi
        done
      done

      # Get all stats at once (much faster than one at a time)
      if [[ ${#containers_to_show[@]} -gt 0 ]]; then
        docker stats --no-stream --format "{{.Container}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}\t{{.NetIO}}\t{{.BlockIO}}" "${containers_to_show[@]}" 2>/dev/null | while IFS=$'\t' read -r cont cpu mem memp netio blockio; do
          printf "  %-20s %-10s %-25s %-10s %-20s %-20s\n" \
            "${cont}" "${cpu}" "${mem}" "${memp}" "${netio}" "${blockio}"
        done
      fi
      echo ""
    else
      echo "  No running containers found"
      echo ""
    fi
  fi

  # Section 4: Docker System Information
  if [[ "${show_system_section}" == true ]]; then
    print_section "Docker System Information"
    log_info "Docker disk usage:"
    echo ""
    docker system df --format "table {{.Type}}\t{{.TotalCount}}\t{{.Size}}\t{{.Reclaimable}}" 2>/dev/null | while IFS= read -r line; do
      echo "  ${line}"
    done

    echo ""
    log_info "Docker version information:"
    docker version --format "  Client: {{.Client.Version}} ({{.Client.Platform}})" 2>/dev/null || echo "  Client version: Unknown"
    docker version --format "  Server: {{.Server.Version}} ({{.Server.Platform}})" 2>/dev/null || echo "  Server version: Unknown"
    echo ""
  fi

  # Section 5: Network Information
  if [[ "${show_network_section}" == true ]]; then
    print_section "Network Information"
    log_info "Docker networks:"
    echo ""
    docker network ls --format "table {{.Name}}\t{{.Driver}}\t{{.Scope}}" 2>/dev/null | while IFS= read -r line; do
      echo "  ${line}"
    done
    echo ""
  fi

  # Section 7: Logs Summary (last few lines for running services)
  if [[ "${show_logs_section}" == true ]]; then
    print_section "Recent Logs Summary"
    log_info "Last 3 log lines for running services:"
    echo ""

    for service in "${services_to_check[@]}"; do
      local container_name
      container_name=$(bash -c "${compose_cmd} ps --format '{{.Name}}' --status running ${service}" 2>&1 | strip_noise | head -1)

      if [[ -n "${container_name}" ]]; then
        echo "  ${service}:"
        docker logs --tail 3 "${container_name}" 2>&1 | while IFS= read -r line; do
          echo "    ${line}"
        done
        echo ""
      fi
    done
  fi
}

#------------------------------------------------------------------------------
# Prune unused Docker images, networks and (all-service runs only) volumes
#------------------------------------------------------------------------------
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

#------------------------------------------------------------------------------
# Stop Docker containers (without removing them)
#------------------------------------------------------------------------------
stop_containers() {
  print_section "Stopping Docker Containers"

  # Determine timeout
  local timeout="${CUSTOM_TIMEOUT:-${STOP_TIMEOUT}}"

  # Build docker compose command
  local compose_cmd
  compose_cmd="$(build_compose_command)"

  local service_args
  service_args="$(get_service_args)"

  if [[ "${SERVICE_MODE}" != "all" ]]; then
    log_info "Stopping specific services: ${SELECTED_SERVICES[*]}"
  else
    log_info "Stopping all services"
  fi

  # Show command in dry run mode
  if [[ "${DRY_RUN_MODE}" == true ]]; then
    if [[ "${FORCE_STOP}" == true ]]; then
      log_info "[DRY RUN] Would execute: ${compose_cmd} kill ${service_args}"
    else
      log_info "[DRY RUN] Would execute: ${compose_cmd} stop --timeout ${timeout} ${service_args}"
    fi
    return 0
  fi

  # Execute stop command
  log_info "Executing stop command (timeout: ${timeout}s)..."

  if [[ "${FORCE_STOP}" == true ]]; then
    log_warn "Force stop enabled - containers will be killed immediately"
    if bash -c "${compose_cmd} kill ${service_args}" 2>&1 | while read -r line; do
      log_debug "  ${line}"
    done; then
      log_success "Containers killed successfully"
    else
      log_error "Failed to kill containers"
      return 1
    fi
  else
    # Graceful stop - use 'stop' command which doesn't remove containers
    if bash -c "${compose_cmd} stop --timeout ${timeout} ${service_args}" 2>&1 | while read -r line; do
      log_debug "  ${line}"
    done; then
      log_success "Services stopped successfully"
    else
      log_error "Failed to stop services"
      return 1
    fi
  fi

  return 0
}

#------------------------------------------------------------------------------
# Remove Docker containers (after stopping); pass -v to also drop their
# anonymous volumes
#------------------------------------------------------------------------------
remove_containers() {
  print_section "Removing Docker Containers"

  # Build docker compose command
  local compose_cmd
  compose_cmd="$(build_compose_command)"

  local service_args
  service_args="$(get_service_args)"

  local rm_cmd="${compose_cmd} rm -s -f ${1:-} ${service_args}"

  if [[ "${SERVICE_MODE}" != "all" ]]; then
    log_info "Removing specific services: ${SELECTED_SERVICES[*]}"
  else
    log_info "Removing all services"
  fi

  # Show command in dry run mode
  if [[ "${DRY_RUN_MODE}" == true ]]; then
    log_info "[DRY RUN] Would execute: ${rm_cmd}"
    return 0
  fi

  # Execute remove command
  log_info "Removing containers..."

  if bash -c "${rm_cmd}" 2>&1 | while read -r line; do
    log_debug "  ${line}"
  done; then
    log_success "Containers removed successfully"
  else
    log_error "Failed to remove containers"
    return 1
  fi

  return 0
}

#------------------------------------------------------------------------------
# Remove the images of the selected services. docker rmi refuses an image that
# any container still uses, so images shared with other services are kept.
#------------------------------------------------------------------------------
remove_service_images() {
  print_section "Removing Docker Images"

  local compose_cmd
  compose_cmd="$(build_compose_command)"

  local images=()
  mapfile -t images < <(bash -c "${compose_cmd} config --images $(get_service_args)" 2>/dev/null | sort -u)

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

#==============================================================================
# COMMAND HANDLERS
#==============================================================================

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
  show_detailed_status
}

#==============================================================================
# MAIN FUNCTION
#==============================================================================

main() {
  # Parse command line arguments
  parse_arguments "${@}"

  # If no command provided, show help
  if [[ -z "${COMMAND}" ]]; then
    show_usage
    exit "${EXIT_SUCCESS}"
  fi

  # Resolve compose file path
  resolve_compose_file
  
  # Resolve environment file path
  resolve_env_file

  # Display script header
  log_info "Script: ${SCRIPT_NAME}"
  log_info "Command: ${COMMAND}"
  log_info "Started at: $(get_timestamp)"
  log_info "Environment tool: ${ENV_TOOL}"
  log_info "Compose file: ${COMPOSE_FILE_PATH}"
  log_info "Environment file: ${ENV_FILE_PATH}"
  if [[ -n "${ENVIRONMENT}" ]]; then
    log_info "Environment: ${ENVIRONMENT}"
  fi

  if [[ ! "${COMMAND}" =~ ^(pull|deploy|stop|rebuild|delete|prune|status)$ ]]; then
    log_error "Unknown command: ${COMMAND}"
    log_error "Valid commands: pull, deploy, stop, rebuild, delete, prune, status"
    show_usage
    exit "${EXIT_INVALID_ARGUMENT}"
  fi

  if [[ "${SERVICE_MODE}" != "all" ]]; then
    log_info "Target services: ${SELECTED_SERVICES[*]}"
  fi

  validate_prerequisites
  validate_configuration

  case "${COMMAND}" in
  pull) cmd_pull ;;
  deploy) cmd_deploy ;;
  stop) cmd_stop ;;
  rebuild) cmd_rebuild ;;
  delete) cmd_delete ;;
  prune) cmd_prune ;;
  status) cmd_status ;;
  esac

  print_section "${COMMAND^} Completed Successfully"
  if [[ -n "${LOG_FILE}" ]]; then
    log_info "Log file: ${LOG_FILE}"
  fi
  log_info "Total execution time: $(($(date +%s) - SCRIPT_START_TIME)) seconds"
}

#==============================================================================
# SCRIPT ENTRY POINT
#==============================================================================

# Setup error handling and signal traps
setup_error_handling

# Run main function with all arguments
main "${@}"

# Exit successfully
exit "${EXIT_SUCCESS}"
