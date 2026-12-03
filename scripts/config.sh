#!/usr/bin/env bash
#
# config.sh - Default settings for manage.sh (sourced by manage.sh).
#
# Every setting can be overridden by exporting it before running manage.sh,
# e.g. `LOG_LEVEL=DEBUG ./manage.sh deploy`.

# Logging: DEBUG | INFO | WARN | ERROR
LOG_LEVEL="${LOG_LEVEL:-INFO}"

# Cleanup after delete/prune (true | false)
PRUNE_IMAGES="${PRUNE_IMAGES:-true}"         # dangling images
PRUNE_NETWORKS="${PRUNE_NETWORKS:-true}"     # unused networks
PRUNE_VOLUMES="${PRUNE_VOLUMES:-false}"      # unused volumes; WARNING: can delete data
PRUNE_ALL_IMAGES="${PRUNE_ALL_IMAGES:-false}" # all unused images, not just dangling

# Startup
PULL_BEFORE_START="${PULL_BEFORE_START:-true}"       # pull images before starting
PULL_TIMEOUT="${PULL_TIMEOUT:-600}"                  # seconds; 0 = no timeout
START_TIMEOUT="${START_TIMEOUT:-300}"                # seconds; 0 = no timeout
RECREATE_CONTAINERS="${RECREATE_CONTAINERS:-changed}" # always | never | changed

# Env loading: op (scripts/with-secrets.sh, op run for op:// refs) | none (plain docker compose)
ENV_TOOL="${ENV_TOOL:-op}"

# Advanced
DRY_RUN="${DRY_RUN:-false}"                   # show what would happen, do nothing
VERBOSE="${VERBOSE:-false}"                   # verbose output
COMPOSE_PROJECT_NAME="${COMPOSE_PROJECT_NAME:-}" # empty = compose default (directory name)
STOP_TIMEOUT="${STOP_TIMEOUT:-10}"            # seconds before containers are killed
REMOVE_ORPHANS="${REMOVE_ORPHANS:-true}"      # remove containers not in the compose file

# scripts/with-secrets.sh runs as a child process and reads LOG_LEVEL.
export LOG_LEVEL
