# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

This is a self-hosted Docker application management system for running family services. The project uses Docker Compose to manage multiple containerized services (Uptime Kuma, Speedtest Tracker, Stirling PDF) with Tailscale networking integration.

## Core Architecture

### Service Architecture Pattern

Each service follows a two-container pattern:

1. **Tailscale sidecar container** (`*-ts`) - Provides Tailscale networking with `TS_SERVE_CONFIG`
2. **Application container** - Uses `network_mode: "service:*-ts"` to share the Tailscale network

Example service pair:

```yaml
uptime-kuma-ts: # Tailscale sidecar
  image: tailscale/tailscale:latest
  networks: [apps]

uptime-kuma: # Application
  network_mode: "service:uptime-kuma-ts" # Shares uptime-kuma-ts network
```

### Management Script System

The codebase uses a sophisticated bash utility library system located in `scripts/`:

**Core Files:**

- `manage.sh` - Main unified management script (replaces old start/stop scripts)
- `scripts/utils.sh` - Professional utility library with logging, error handling, validation
- `scripts/config.sh` - Centralized configuration with 35+ options

**Architecture:**

- `manage.sh` sources `scripts/utils.sh` for core functions
- `scripts/utils.sh` provides logging, error handling, prerequisite checks
- All compose operations load secrets from 1Password through `scripts/with-secrets.sh` (`op run`)

### Environment Variable Management

Secrets live in 1Password. `ENV_TOOL` is `op` (default) or `none` (plain docker compose, no env file loading):

- Env template: `op/local.env` (tracked, default `ENV_FILE`) lists every variable as `NAME=op://NasApps/nas-apps-local/NAME` (vault `NasApps`, item `nas-apps-local`, one field per variable). Values are never committed.
- Other environments: `op/dev.env`, `op/staging.env`, `op/prod.env` (items `nas-apps-dev`, `nas-apps-staging`, `nas-apps-prod`). If `op/<env>.env` is missing, `manage.sh` falls back to an untracked `.env.<env>` file in the repo root (plain values, never committed).
- Env file resolution: `--env-file PATH` > environment argument (`./manage.sh dev deploy` → `op/dev.env`, else `.env.dev`) > default `op/local.env`.
- Loader: `scripts/with-secrets.sh [--env-file FILE] [--check] [--] command [args...]` (default `op/local.env`, or `SECRETS_ENV_FILE`). If the file has `op://` refs and `op` is signed in (`op whoami`), it runs `op run --env-file=FILE -- command`; with no refs it exports the plain `KEY=VALUE` lines and runs the command. Refs with `op` missing exit 2, signed out exit 1, missing env file exits 4. `--check` only runs the checks.
- Config templates: files an app reads directly live in `op/*.tpl` with `{{ op://NasApps/nas-apps-local/NAME }}` refs (e.g. `op/autoscan.yml.tpl`: `AUTOSCAN_PLEX_TOKEN`, `AUTOSCAN_WEBHOOK_PASSWORD`). Render with `scripts/with-secrets.sh --inject TEMPLATE --out FILE` (`op inject`, mode 0600; refuses non-ignored paths inside the repo) or `npm run render:autoscan -- FILE`. `op inject` resolves refs in comments too, so every named field must exist.
- Secrets in use: `TS_AUTHKEY`, `SPEEDTEST_APP_KEY` (compose, via `op/<env>.env`), `AUTOSCAN_PLEX_TOKEN`, `AUTOSCAN_WEBHOOK_PASSWORD` (autoscan template). Rotating one only means changing its 1Password value.
- Compose commands: `scripts/with-secrets.sh --env-file <file> -- docker compose -f <compose> ...`. `start-apps.sh` / `stop-apps.sh` use `scripts/with-secrets.sh -- sudo -E docker compose ...` (`sudo -E` keeps the injected variables).
- Policy: `scripts/secrets-policy-check.sh` (`npm run lint:secrets`) runs in CI (`.github/workflows/ci.yml`, with `npm test` and shellcheck; no secrets needed). It fails on mentions of the retired env tool or its key vars, tracked `.env`/`.env.*` files (except `*.example`), `op/*.env` lines not shaped `NAME=op://NasApps/nas-apps-<env>/NAME`, workflows reading secrets other than `GITHUB_TOKEN` / `OP_SERVICE_ACCOUNT_TOKEN`, or literal values for secret keys (token, password, secret, api/app/auth key, even commented) in tracked `*.yml`/`*.yaml`/`*.tpl` files.

## Common Commands

### Using manage.sh (Main Interface)

```bash
# Build, deploy, and manage services
npm run pull                    # Pull latest images (all services)
npm run deploy                  # Pull images and start services
npm run start                   # Alias for deploy
npm run stop                    # Stop services (containers remain)
npm run rebuild                 # Stop, rebuild, and restart
npm run delete                  # Stop and remove with cleanup
npm run prune                   # Stop, remove, and delete images

# Target specific services
npm run deploy:service -- uptime-kuma
npm run rebuild:services -- speedtest-tracker,stirling-pdf

# Environment-specific deployments
./manage.sh dev deploy          # Use op/dev.env (fallback: .env.dev)
./manage.sh prod deploy         # Use op/prod.env (fallback: .env.prod)
./manage.sh staging rebuild     # Use op/staging.env (fallback: .env.staging)

# View logs
npm run logs                    # View logs
npm run logs:follow             # Follow logs in real-time

# Secrets checks
scripts/with-secrets.sh --check # Verify op is installed/signed in and refs resolve
npm run lint:secrets            # Run scripts/secrets-policy-check.sh
npm test                        # Run with-secrets and policy-check tests
```

### Script Options

```bash
# Common flags (work with all commands)
--verbose, -v              # Enable debug output
--dry-run, -d              # Show what would happen
--yes, -y                  # Skip confirmations
--service NAME             # Target single service
--services N1,N2           # Target multiple services
--env-file PATH            # Custom env file
--compose PATH             # Custom compose file

# Command-specific options
--skip-pull                # Skip image pull (deploy/rebuild)
--force, -f                # Force stop with SIGKILL
--timeout SEC, -t SEC      # Custom timeout
```

## Configuration System

### Configuration Hierarchy

1. Environment variables (highest priority)
2. Environment argument (local/dev/staging/prod)
3. Custom files via `--env-file` or `--compose`
4. Defaults in `scripts/config.sh`

### Key Configuration Variables

```bash
# Logging
LOG_LEVEL=DEBUG|INFO|WARN|ERROR    # Log verbosity
LOG_TO_FILE=true|false             # Enable file logging
DOCKER_DIR=/path/to/docker         # Docker data directory

# Docker Operations
ENV_TOOL=op|none                   # Environment variable tool (default: op)
PULL_BEFORE_START=true|false       # Pull images before starting
RECREATE_CONTAINERS=always|never|changed

# Cleanup
PRUNE_IMAGES=true|false            # Remove unused images
PRUNE_NETWORKS=true|false          # Remove unused networks
PRUNE_VOLUMES=true|false           # Remove unused volumes (DANGEROUS)

# Timeouts
STOP_TIMEOUT=10                    # Graceful stop timeout (seconds)
PULL_TIMEOUT=600                   # Image pull timeout (seconds)
```

## Script Utility Library (scripts/utils.sh)

When working with bash scripts, always use the utility library functions:

### Error Handling

```bash
setup_error_handling              # Setup signal handlers (call early)
die "message" [exit_code]         # Log error and exit
cleanup_on_exit                   # Override for custom cleanup
```

### Logging Functions

```bash
log_info "message"                # Informational message
log_warn "message"                # Warning message
log_error "message"               # Error message
log_success "message"             # Success message
log_debug "message"               # Debug message (requires LOG_LEVEL=0)
print_section "title"             # Formatted section header
```

### Validation Functions

```bash
check_docker                      # Verify Docker & Docker Compose
check_1password "required|optional" # Verify 1Password CLI (op whoami)
require_commands cmd1 cmd2        # Require multiple commands
validate_env_file "path"          # Validate environment file
validate_compose_file "path"      # Validate compose file
```

### Utility Functions

```bash
confirm "prompt" [default]        # User confirmation (y/n)
get_abs_path "path"              # Get absolute path
command_exists "cmd"             # Check if command exists
```

## Critical Implementation Details

### Output Filtering Pattern

When running Docker Compose commands through `scripts/with-secrets.sh` (`op run`), filter noise from output:

```bash
# Filter op noise from output
while IFS= read -r line; do
  if [[ "${line}" =~ ^\[op\] ]] || \
     [[ "${line}" =~ "injecting env" ]] || [[ "${line}" =~ ^time= ]]; then
    continue
  fi
  echo "${line}"
done
```

### Service Name Extraction

When getting service names from compose, always filter noise:

```bash
mapfile -t services < <(bash -c "${compose_cmd} ps --services" 2>&1 |
  grep -v "\[op\]" |
  grep -v "injecting env" |
  grep -v '^time=' |
  grep -E '^[a-zA-Z0-9_-]+$')
```

### Docker Compose Command Building

Always build compose commands using the helper function:

```bash
build_compose_command() {
  case "${ENV_TOOL}" in
    op)
      echo "scripts/with-secrets.sh --env-file ${ENV_FILE_PATH} -- docker compose -f ${COMPOSE_FILE_PATH}"
      ;;
    none)
      echo "docker compose -f ${COMPOSE_FILE_PATH}"
      ;;
  esac
}
```

## File Locations

```
/home/yandy/Projects/github.com/yandy-r/nas-apps/
├── docker-compose.yml           # Main compose file
├── manage.sh                    # Unified management script
├── package.json                 # npm script shortcuts
├── .env.<env>                   # Optional fallback env files (not in repo)
├── op/
│   ├── local.env                # 1Password references (default env file)
│   └── autoscan.yml.tpl         # Autoscan config template (op inject)
├── scripts/
│   ├── utils.sh                 # Core utility library
│   ├── config.sh                # Configuration management
│   ├── config.example.env       # Example configuration
│   ├── with-secrets.sh          # 1Password secrets loader
│   ├── secrets-policy-check.sh  # Secrets policy check (CI)
│   ├── test-utils.sh            # Test utility functions
│   ├── test-config.sh           # Test configuration
│   └── README.md                # Detailed documentation
└── config/
    └── tailscale/               # Tailscale serve configs
```

## Development Workflow

### Making Changes to Scripts

1. Always source `scripts/utils.sh` for utility functions
2. Use `setup_error_handling` early in script execution
3. Validate prerequisites with `check_docker`, `check_1password`, etc.
4. Use standardized logging functions (`log_info`, `log_error`, etc.)
5. Handle errors with `die` function, not raw `exit`
6. Test with `--dry-run` and `--verbose` flags first

### Adding New Services to docker-compose.yml

1. Create Tailscale sidecar container with `-ts` suffix
2. Configure TS_HOSTNAME, TS_SERVE_CONFIG, TS_AUTHKEY
3. Create application container with `network_mode: "service:<name>-ts"`
4. Add logging configuration with DOCKERLOGGING_MAXFILE and DOCKERLOGGING_MAXSIZE
5. Use environment variables from `op/local.env` (TZ, PUID, PGID, DOCKER_DIR); add new ones as fields in the 1Password item plus an `op://` reference

### Testing Configuration Changes

```bash
# Test configuration validity
./scripts/test-config.sh

# Test with dry run
./manage.sh deploy --dry-run --verbose

# Test specific service
./manage.sh deploy --service uptime-kuma --dry-run
```

## Important Patterns

### Error Handling Pattern

```bash
#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/scripts/utils.sh"

setup_error_handling

# Your script logic
log_info "Starting operation..."
check_docker
# ... rest of script
```

### Compose Command Pattern

```bash
local compose_cmd
compose_cmd="$(build_compose_command)"

if bash -c "${compose_cmd} up -d" 2>&1 | while IFS= read -r line; do
  # Filter noise
  [[ "${line}" =~ ^\[op\] ]] && continue
  log_info "  ${line}"
done; then
  log_success "Services started"
else
  die "Failed to start services"
fi
```

### Service Selection Pattern

```bash
parse_service_selection() {
  local service_arg="$1"

  if [[ "${service_arg}" == "all" ]]; then
    SERVICE_MODE="all"
    SELECTED_SERVICES=()
  elif [[ "${service_arg}" == *","* ]]; then
    SERVICE_MODE="multiple"
    IFS=',' read -ra SELECTED_SERVICES <<<"${service_arg}"
  else
    SERVICE_MODE="single"
    SELECTED_SERVICES=("${service_arg}")
  fi
}
```

## Troubleshooting

### Common Issues

1. **Environment variables not loading**: Verify `ENV_TOOL` is set correctly, then run `scripts/with-secrets.sh --check` (op installed and signed in)
2. **Services not accessible**: Check Tailscale serve config in `config/tailscale/<service>-ts/config.json`
3. **Permission errors**: Ensure PUID/PGID match host user
4. **Volume issues**: Check DOCKER_DIR and DOCKER_DATA_DIR paths exist and are writable

### Debug Commands

```bash
# Enable maximum verbosity
LOG_LEVEL=DEBUG ./manage.sh deploy --verbose

# Check actual compose command
./manage.sh deploy --dry-run --verbose

# Test utilities
./scripts/test-utils.sh
./scripts/test-config.sh

# Inspect running services
scripts/with-secrets.sh -- docker compose ps
scripts/with-secrets.sh -- docker compose logs --tail=50
```

## Exit Codes

All scripts use standardized exit codes from `scripts/utils.sh`:

- `0` - Success
- `1` - General error
- `2` - Missing dependency
- `3` - Invalid argument
- `4` - File not found
- `5` - Permission denied
- `130` - Interrupted (SIGINT/SIGTERM)
