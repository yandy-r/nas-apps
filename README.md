# NAS Apps - Self-Hosted Family Services

A production-ready Docker application management system for running self-hosted family services with Tailscale networking integration. Built with enterprise-grade bash scripting, comprehensive error handling, and flexible configuration management.

## Overview

This project provides a unified management system for deploying and maintaining multiple containerized services with zero-trust Tailscale networking. Each service runs in a two-container architecture with a Tailscale sidecar for secure access over your private network.

## Features

- **Unified Management Interface**: Single `manage.sh` script for all Docker operations
- **Tailscale Integration**: Secure zero-trust networking for all services
- **Multi-Environment Support**: Separate configurations for local, dev, staging, and production
- **Professional Bash Utilities**: Comprehensive error handling, logging, and validation
- **1Password Secrets**: Secrets injected at runtime with the 1Password CLI (`op run`); no secret values in the repo
- **Service Isolation**: Two-container pattern with dedicated Tailscale sidecars
- **Flexible Configuration**: 35+ configuration options via environment variables
- **NPM Script Shortcuts**: Quick access to common operations

## Services Included

| Service               | Description                                         | Access Method              |
| --------------------- | --------------------------------------------------- | -------------------------- |
| **Uptime Kuma**       | Uptime monitoring and status pages                  | `uptime-kuma.${TS_DOMAIN}` |
| **Speedtest Tracker** | Internet speed monitoring and history               | `speedtest.${TS_DOMAIN}`   |
| **Stirling PDF**      | Powerful PDF manipulation tools                     | `stirling.${TS_DOMAIN}`    |

Each service includes:

- PostgreSQL/SQLite database (where applicable)
- Tailscale sidecar for secure networking
- Persistent volumes for data storage
- Automated log rotation

## Architecture

### Two-Container Pattern

Each service uses a Tailscale sidecar architecture:

```
┌─────────────────────┐
│   Service-ts        │  ← Tailscale sidecar (networking)
│   (Tailscale)       │
└─────────────────────┘
           ↑
           │ network_mode: "service:service-ts"
           │
┌─────────────────────┐
│   Service           │  ← Application container
│   (Application)     │
└─────────────────────┘
```

**Benefits:**

- Zero-trust networking via Tailscale
- Isolation from host network
- Secure access without port exposure
- Easy service discovery via Tailscale DNS

### Management Script Architecture

```
manage.sh              ← Main entry point
    ↓
scripts/utils.sh       ← Core utility library
    ├── Logging system (color-coded, file output)
    ├── Error handling (signals, cleanup)
    ├── Validation (Docker, files, commands)
    └── Helper functions
    ↓
scripts/config.sh      ← Configuration management
    └── 35+ configurable options
```

## Prerequisites

### Required

- **Docker**: Version 20.10 or higher
- **Docker Compose**: Version 2.0 or higher
- **Tailscale**: Active Tailscale account with auth key
- **Bash**: Version 4.0 or higher
- **Node.js**: Version 16+ (for npm scripts, optional)

- **1Password CLI** (`op`): Loads secrets at runtime (default `ENV_TOOL=op`)

  ```bash
  # Installation varies by platform
  # See: https://developer.1password.com/docs/cli/get-started/
  ```

## Installation

### 1. Clone the Repository

```bash
git clone https://github.com/yandy-r/nas-apps.git
cd nas-apps
```

### 2. Install Dependencies

```bash
# Install npm dependencies if using npm scripts
npm install
```

### 3. Secrets (1Password)

Secrets live in 1Password, never in the repo. The tracked template `op/local.env` lists
every variable as a 1Password secret reference:

```bash
NAME=op://NasApps/nas-apps-local/NAME
```

Local setup:

1. Install the 1Password CLI (see the link under Prerequisites).
2. Sign in, either through the 1Password desktop app integration or with `op signin`.
   Service accounts can export `OP_SERVICE_ACCOUNT_TOKEN` instead.
3. Make sure vault `NasApps` has an item `nas-apps-local` with one field per variable
   listed in `op/local.env`.
4. Verify that everything resolves:

   ```bash
   scripts/with-secrets.sh --check
   ```

5. Use `npm run ...` and `./manage.sh ...` as usual. Compose commands run through
   `scripts/with-secrets.sh`, which calls `op run --env-file=op/local.env -- ...`.

Other environments use `op/dev.env`, `op/staging.env`, and `op/prod.env`, backed by items
`nas-apps-dev`, `nas-apps-staging`, and `nas-apps-prod` (copy `op/local.env` and change the
item name). If `op/<env>.env` does not exist, `manage.sh` falls back to an untracked
`.env.<env>` file in the repo root (plain values, never committed).

**Required Environment Variables** (fields in the `nas-apps-local` item; placeholders shown):

```bash
# Paths and host settings
PROJECT_DIR=/path/to/nas-apps
DOCKER_DIR=/path/to/docker/data
DOCKER_DATA_DIR=/path/to/docker/databases
PUID=1000                        # Your user ID
PGID=1000                        # Your group ID
TZ=America/New_York              # Your timezone

# Docker Logging
DOCKERLOGGING_MAXFILE=5
DOCKERLOGGING_MAXSIZE=10m

# Service secrets
TS_AUTHKEY=tskey-auth-xxxxx      # Tailscale auth key
SPEEDTEST_APP_KEY=base64:xxxxx   # Speedtest Tracker app key
```

**Config file templates (`op inject`).** A config file an app reads directly (not through
environment variables) is kept as a template under `op/` with `{{ op://... }}` references.
`scripts/with-secrets.sh --inject` renders it with `op inject` to a path outside the repo
(or a git-ignored one), mode `0600`:

```bash
# Autoscan: fields AUTOSCAN_PLEX_TOKEN and AUTOSCAN_WEBHOOK_PASSWORD in nas-apps-local
scripts/with-secrets.sh --inject op/autoscan.yml.tpl --out "${DOCKER_DIR}/autoscan/config.yml"
npm run render:autoscan -- "${DOCKER_DIR}/autoscan/config.yml"   # same thing
```

`op inject` also fills references inside YAML comments, so every field the template names must
exist, even for a commented-out block. Re-render after changing a value.

**Secrets inventory** (all in vault `NasApps`, item `nas-apps-<env>`):

| Field | Used by |
| --- | --- |
| `TS_AUTHKEY` | Tailscale sidecars (`docker-compose.yml`, via `op/<env>.env`) |
| `SPEEDTEST_APP_KEY` | Speedtest Tracker `APP_KEY` (`docker-compose.yml`, via `op/<env>.env`) |
| `AUTOSCAN_PLEX_TOKEN` | Autoscan Plex target (`op/autoscan.yml.tpl`) |
| `AUTOSCAN_WEBHOOK_PASSWORD` | Autoscan webhook auth, commented out by default (`op/autoscan.yml.tpl`) |

**Rotating a secret:** change the field value in 1Password, then restart the stack
(`npm run rebuild`) or re-render the config template. No repo change is needed.

### 4. Create Tailscale Configurations

```bash
# Create config directories
mkdir -p config/tailscale/{uptime-kuma-ts,speedtest-ts,stirling-ts}

# Create serve configs for each service
# Example for Uptime Kuma (repeat for each service)
cat > config/tailscale/uptime-kuma-ts/config.json <<EOF
{
  "TCP": {
    "443": {
      "HTTPS": true
    },
    "22": {
      "TerminateTLS": false
    }
  }
}
EOF
```

### 5. Create Data Directories

```bash
# Create Docker data directories
sudo mkdir -p "${DOCKER_DIR}"/{uptime-kuma,uptime-kuma-ts,speedtest-tracker,speedtest-ts,stirling-pdf,stirling-ts}

# Set ownership
sudo chown -R ${PUID}:${PGID} "${DOCKER_DIR}"
sudo chown -R ${PUID}:${PGID} "${DOCKER_DATA_DIR}"
```

## Usage

### NPM Scripts (Quick Access)

```bash
# Deployment
npm run deploy              # Deploy all services
npm run deploy:service -- uptime-kuma   # Deploy single service
npm run deploy:services -- uptime-kuma,speedtest-tracker  # Deploy multiple

# Pull
npm run pull                # Pull latest images

# Start/Stop
npm run start               # Start all services (alias for deploy)
npm run stop                # Stop all services
npm run stop:service -- uptime-kuma

# Rebuild
npm run rebuild             # Stop, rebuild, and restart all
npm run rebuild:service -- speedtest-tracker

# Delete
npm run delete              # Stop and remove containers
npm run prune               # Stop, remove, and delete images

# Logs (run through scripts/with-secrets.sh -- docker compose logs)
npm run logs                # View logs
npm run logs:follow         # Follow logs in real-time

# Checks
npm run lint:secrets        # Secrets policy check (scripts/secrets-policy-check.sh)
npm run render:autoscan -- PATH  # Render op/autoscan.yml.tpl to PATH with op inject
npm test                    # Loader and policy-check tests
```

### Direct Script Usage

```bash
# Basic operations
./manage.sh deploy          # Deploy all services
./manage.sh stop            # Stop services
./manage.sh rebuild         # Rebuild and restart

# Target specific services
./manage.sh deploy --service uptime-kuma
./manage.sh stop --services "uptime-kuma,speedtest-tracker"

# Environment-specific deployments
./manage.sh dev deploy      # Use op/dev.env (fallback: .env.dev)
./manage.sh staging deploy  # Use op/staging.env (fallback: .env.staging)
./manage.sh prod deploy     # Use op/prod.env (fallback: .env.prod)

# With options
./manage.sh deploy --verbose --skip-pull
./manage.sh stop --force --timeout 30
./manage.sh delete --yes
```

### Available Commands

| Command   | Description                        |
| --------- | ---------------------------------- |
| `pull`    | Pull latest Docker images          |
| `deploy`  | Pull images and start services     |
| `start`   | Alias for deploy                   |
| `stop`    | Stop services (containers remain)  |
| `rebuild` | Stop, pull, and restart            |
| `delete`  | Stop and remove with cleanup       |
| `prune`   | Stop, remove, and delete images    |

### Common Options

| Option                | Short | Description              |
| --------------------- | ----- | ------------------------ |
| `--verbose`           | `-v`  | Enable debug output      |
| `--dry-run`           | `-d`  | Show what would happen   |
| `--yes`               | `-y`  | Skip confirmations       |
| `--service NAME`      |       | Target single service    |
| `--services N1,N2`    |       | Target multiple services |
| `--env-file PATH`     |       | Custom environment file  |
| `--compose PATH`      |       | Custom compose file      |
| `--skip-pull`         |       | Skip image pull          |
| `--force`             | `-f`  | Force stop with SIGKILL  |
| `--timeout SEC`       | `-t`  | Custom timeout           |

## Configuration

### Configuration Hierarchy

Configuration is loaded in this order (highest priority first):

1. Command-line flags (`--env-file`, `--compose`)
2. Environment variables (`export VAR=value`)
3. Environment argument (`local`, `dev`, `staging`, `prod`)
4. Default values in `scripts/config.sh`

### Key Configuration Variables

#### Logging

```bash
LOG_LEVEL=DEBUG|INFO|WARN|ERROR    # Log verbosity (default: INFO)
LOG_TO_FILE=true|false             # Enable file logging (default: false)
```

#### Docker Operations

```bash
ENV_TOOL=op|none                   # Environment variable tool (default: op)
PULL_BEFORE_START=true|false       # Pull images before starting (default: true)
RECREATE_CONTAINERS=always|never|changed  # Container recreation strategy
```

#### Cleanup

```bash
PRUNE_IMAGES=true|false            # Remove unused images (default: true)
PRUNE_NETWORKS=true|false          # Remove unused networks (default: true)
PRUNE_VOLUMES=true|false           # Remove unused volumes ⚠️ DANGEROUS (default: false)
```

#### Timeouts

```bash
STOP_TIMEOUT=10                    # Graceful stop timeout
PULL_TIMEOUT=600                   # Image pull timeout
```

### Example Configurations

#### Development (Fast Iteration)

```bash
export PULL_BEFORE_START=false
export LOG_LEVEL=DEBUG
./manage.sh deploy --skip-pull
```

#### Production (Safe & Validated)

```bash
export LOG_TO_FILE=true
./manage.sh prod deploy --verbose
```

#### Aggressive Cleanup

```bash
export PRUNE_IMAGES=true
export PRUNE_NETWORKS=true
export PRUNE_ALL_IMAGES=true
./manage.sh prune
```

## Environment Management

### Multiple Environments

The project supports multiple environment configurations:

```bash
op/local.env    # Default/local (tracked; op:// references only)
op/dev.env      # Development (item nas-apps-dev)
op/staging.env  # Staging (item nas-apps-staging)
op/prod.env     # Production (item nas-apps-prod)
.env.<env>      # Fallback when op/<env>.env is missing (untracked, plain values)
```

Env file resolution in `manage.sh`: `--env-file PATH` > environment argument
(`./manage.sh dev deploy` uses `op/dev.env`, else `.env.dev`) > default `op/local.env`.

### Switching Environments

```bash
# Use specific environment file
./manage.sh deploy --env-file op/prod.env

# Or use environment argument
./manage.sh prod deploy
./manage.sh staging rebuild
```

### Secret Management Tools

#### Using 1Password CLI (Default)

```bash
# Check that op is installed and signed in and the env file resolves
scripts/with-secrets.sh --check

# Deploy (ENV_TOOL=op is the default)
./manage.sh deploy
```

`scripts/with-secrets.sh [--env-file FILE] [--check] [--] command [args...]` scans the env
file (default `op/local.env`, override with `--env-file` or `SECRETS_ENV_FILE`) for `op://`
references. With references, it runs `op run --env-file=FILE -- command`. Without references,
it exports the plain `KEY=VALUE` lines and runs the command directly. It fails fast if `op` is
missing (exit 2) or signed out (exit 1), and exits 4 if the env file is missing.

#### Without Secret Management

Plain `docker compose`, no env file loading:

```bash
export ENV_TOOL=none
./manage.sh deploy
```

## Adding New Services

### 1. Update docker-compose.yml

```yaml
# Tailscale sidecar
new-service-ts:
  image: tailscale/tailscale:latest
  hostname: new-service-ts
  container_name: new-service-ts
  restart: unless-stopped
  networks:
    apps: {}
  logging:
    driver: json-file
    options:
      max-file: ${DOCKERLOGGING_MAXFILE}
      max-size: ${DOCKERLOGGING_MAXSIZE}
  environment:
    - TS_AUTHKEY=${TS_AUTHKEY}
    - TS_STATE_DIR=/var/lib/tailscale
    - TS_SERVE_CONFIG=/config/config.json
    - TS_HOSTNAME=new-service
    - TS_ACCEPT_DNS=false
    - TS_EXTRA_ARGS=--accept-routes=false --accept-dns=false --advertise-tags=tag:docker
  volumes:
    - ${DOCKER_DIR}/new-service-ts:/var/lib/tailscale
    - ./config/tailscale/new-service-ts:/config
  devices:
    - /dev/net/tun:/dev/net/tun
  cap_add:
    - net_admin

# Application container
new-service:
  container_name: new-service
  restart: unless-stopped
  network_mode: "service:new-service-ts"
  logging:
    driver: json-file
    options:
      max-file: ${DOCKERLOGGING_MAXFILE}
      max-size: ${DOCKERLOGGING_MAXSIZE}
  environment:
    TZ: ${TZ}
    PUID: ${PUID}
    PGID: ${PGID}
  volumes:
    - ${DOCKER_DIR}/new-service:/data
  image: your-image:latest
```

### 2. Create Tailscale Configuration

```bash
mkdir -p config/tailscale/new-service-ts
cat > config/tailscale/new-service-ts/config.json <<EOF
{
  "TCP": {
    "443": {
      "HTTPS": true
    }
  }
}
EOF
```

### 3. Add Environment Variables

Add a field `NEW_SERVICE_VARIABLE` to the `nas-apps-local` item in vault `NasApps`, then
add the reference to `op/local.env` (never the value):

```bash
NEW_SERVICE_VARIABLE=op://NasApps/nas-apps-local/NEW_SERVICE_VARIABLE
```

### 4. Create Data Directories

```bash
mkdir -p "${DOCKER_DIR}/new-service-ts"
mkdir -p "${DOCKER_DIR}/new-service"
```

### 5. Deploy

```bash
./manage.sh deploy --service new-service
```

## Troubleshooting

### Common Issues

#### Services Not Accessible via Tailscale

**Problem**: Cannot access service at `service.${TS_DOMAIN}`

**Solutions**:

1. Check Tailscale is connected:

   ```bash
   docker exec uptime-kuma-ts tailscale status
   ```

2. Verify serve config:

   ```bash
   cat config/tailscale/uptime-kuma-ts/config.json
   ```

3. Check container logs:

   ```bash
   docker logs uptime-kuma-ts
   ```

#### Environment Variables Not Loading

**Problem**: Services starting with undefined environment variables

**Solutions**:

1. Verify ENV_TOOL is set correctly:

   ```bash
   echo $ENV_TOOL
   ```

2. Check that the 1Password CLI is installed, signed in, and the env file resolves:

   ```bash
   scripts/with-secrets.sh --check
   ```

3. Validate environment file:

   ```bash
   ./manage.sh deploy --dry-run --verbose
   ```

#### Permission Errors

**Problem**: "Permission denied" errors on volumes

**Solutions**:

1. Check PUID/PGID match your user:

   ```bash
   echo "PUID=$(id -u) PGID=$(id -g)"
   ```

2. Fix directory ownership:

   ```bash
   sudo chown -R ${PUID}:${PGID} ${DOCKER_DIR}
   ```

### Debug Commands

```bash
# Maximum verbosity
LOG_LEVEL=DEBUG ./manage.sh deploy --verbose

# Dry run to see commands
./manage.sh deploy --dry-run --verbose

# Test utilities
./scripts/test-utils.sh
./scripts/test-config.sh

# Inspect running services
scripts/with-secrets.sh -- docker compose ps
scripts/with-secrets.sh -- docker compose logs --tail=100

# Check Tailscale connectivity
docker exec <service>-ts tailscale status
docker exec <service>-ts tailscale serve status
```

### Getting Help

If you encounter issues:

1. Enable verbose logging: `--verbose`
2. Check the logs: `npm run logs:follow`
3. Verify configuration: `./manage.sh deploy --dry-run`
4. Test utilities: `./scripts/test-utils.sh`

## Project Structure

```
nas-apps/
├── docker-compose.yml           # Service definitions
├── manage.sh                    # Main management script
├── package.json                 # NPM script shortcuts
├── .env.<env>                   # Optional fallback env files (gitignored, plain values)
├── .github/workflows/ci.yml     # CI: secrets policy check, tests, shellcheck
├── op/
│   ├── local.env                # 1Password references (op://NasApps/nas-apps-local/NAME)
│   └── autoscan.yml.tpl         # Autoscan config template for op inject
├── .gitignore                   # Git ignore rules
├── CLAUDE.md                    # AI assistant instructions
├── README.md                    # This file
│
├── config/                      # Service configurations
│   └── tailscale/               # Tailscale serve configs
│       ├── uptime-kuma-ts/
│       ├── speedtest-ts/
│       └── stirling-ts/
│
├── scripts/                     # Management scripts
│   ├── lib/
│   │   └── utils.sh             # Core utility library
│   ├── config.sh                # Configuration management
│   ├── config.example.env       # Example configuration
│   ├── with-secrets.sh          # 1Password secrets loader
│   ├── secrets-policy-check.sh  # Secrets policy check (CI)
│   ├── test-utils.sh            # Test utility functions
│   ├── test-config.sh           # Test configuration
│   └── README.md                # Scripts documentation
```

## Development

### Running Tests

```bash
# Test utility library
./scripts/test-utils.sh

# Test configuration
./scripts/test-config.sh

# Secrets loader and policy-check tests
npm test

# Secrets policy check
npm run lint:secrets

# Validate compose file
docker compose config
```

CI (`.github/workflows/ci.yml`) runs the secrets policy check, these tests, and shellcheck. It
needs no secrets. `scripts/secrets-policy-check.sh` fails if tracked files mention the retired
env tool or its key variables, if any `.env`/`.env.*` file (except `*.example`) is tracked, if an
`op/*.env` line is not `NAME=op://NasApps/nas-apps-<env>/NAME`, if a workflow reads a GitHub
secret other than `GITHUB_TOKEN` / `OP_SERVICE_ACCOUNT_TOKEN`, or if a tracked `*.yml`, `*.yaml`
or `*.tpl` file gives a secret key (token, password, secret, api/app/auth key), even in a comment,
a literal value instead of an `op://` reference, `${VAR}` or `<placeholder>`.

### Code Style

- Follow existing bash scripting patterns
- Use utility functions from `scripts/utils.sh`
- Always call `setup_error_handling` early
- Use standardized logging (`log_info`, `log_error`, etc.)
- Handle errors with `die` function
- Test with `--dry-run` and `--verbose`

### Adding New Scripts

```bash
#!/usr/bin/env bash
set -euo pipefail

# Source utilities
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/scripts/lib/utils.sh"

# Setup error handling
setup_error_handling

# Your script logic
log_info "Starting operation..."
check_docker

# ... rest of script
```

## Exit Codes

All scripts use standardized exit codes:

| Code  | Meaning                      |
| ----- | ---------------------------- |
| `0`   | Success                      |
| `1`   | General error                |
| `2`   | Missing dependency           |
| `3`   | Invalid argument             |
| `4`   | File not found               |
| `5`   | Permission denied            |
| `130` | Interrupted (SIGINT/SIGTERM) |

## Contributing

Contributions are welcome. Please:

1. Follow the existing code style
2. Add tests for new functionality
3. Update documentation
4. Test with `--dry-run` before submitting
5. Use conventional commit messages

## License

This project is private and intended for personal/family use.

## Acknowledgments

- **Tailscale**: Zero-trust networking platform
- **Docker**: Container platform
- **1Password CLI**: Runtime secret injection
- All the amazing open-source projects we host

---

**Project Status**: Production Ready

**Maintained By**: yandy-r

**Last Updated**: 2025-11-13
