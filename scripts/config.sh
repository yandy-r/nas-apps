#!/usr/bin/env bash

################################################################################
# Docker Application Management Configuration
################################################################################
#
# This configuration file controls the behavior of start-apps.sh and stop-apps.sh
# scripts. Modify these settings to customize how your Docker services are managed.
#
# Usage:
#   Source this file in your scripts: source "$(dirname "$0")/scripts/config.sh"
#
################################################################################

################################################################################
# LOGGING CONFIGURATION
################################################################################

# LOG_LEVEL
# Description: Minimum log level to display/record
# Values: DEBUG | INFO | WARN | ERROR
# Default: INFO
# - DEBUG: Show all messages including detailed debugging information
# - INFO: Show informational messages, warnings, and errors
# - WARN: Show only warnings and errors
# - ERROR: Show only error messages
LOG_LEVEL="${LOG_LEVEL:-INFO}"

################################################################################
# DOCKER CLEANUP CONFIGURATION
################################################################################

# PRUNE_IMAGES
# Description: Remove unused Docker images after operations
# Values: true | false
# Default: true
# This helps free up disk space by removing dangling images
# Warning: Does not remove images used by stopped containers
PRUNE_IMAGES="${PRUNE_IMAGES:-true}"

# PRUNE_NETWORKS
# Description: Remove unused Docker networks after stopping services
# Values: true | false
# Default: true
# Only removes networks not referenced by any containers
PRUNE_NETWORKS="${PRUNE_NETWORKS:-true}"

# PRUNE_VOLUMES
# Description: Remove unused Docker volumes after stopping services
# Values: true | false
# Default: false
# WARNING: This can result in data loss! Only enable if you're sure
# volumes are properly backed up or are truly disposable
PRUNE_VOLUMES="${PRUNE_VOLUMES:-false}"

# PRUNE_ALL_IMAGES
# Description: Remove ALL unused images, not just dangling ones
# Values: true | false
# Default: false
# WARNING: This will remove all images not used by running containers,
# which may significantly increase startup time on next run
PRUNE_ALL_IMAGES="${PRUNE_ALL_IMAGES:-false}"

################################################################################
# STARTUP CONFIGURATION
################################################################################

# PULL_BEFORE_START
# Description: Pull latest Docker images before starting services
# Values: true | false
# Default: true
# Ensures you're running the latest versions of all containers
# Set to false to speed up startup if you don't need latest images
PULL_BEFORE_START="${PULL_BEFORE_START:-true}"

# PULL_TIMEOUT
# Description: Maximum time (in seconds) to wait for image pulls
# Default: 600 (10 minutes)
# Set to 0 for no timeout (not recommended)
PULL_TIMEOUT="${PULL_TIMEOUT:-600}"

# START_TIMEOUT
# Description: Maximum time (in seconds) to wait for services to start
# Default: 300 (5 minutes)
# Set to 0 for no timeout
START_TIMEOUT="${START_TIMEOUT:-300}"

# RECREATE_CONTAINERS
# Description: Recreate containers even if configuration hasn't changed
# Values: always | never | changed
# Default: changed
# - always: Always recreate containers on start
# - never: Never recreate containers unless necessary
# - changed: Only recreate if configuration or image has changed
RECREATE_CONTAINERS="${RECREATE_CONTAINERS:-changed}"

################################################################################
# ENVIRONMENT CONFIGURATION
################################################################################

# ENV_TOOL
# Description: Tool to use for loading environment variables
# Values: op | none
# Default: op
# - op: Load the env file with scripts/with-secrets.sh (op run for op:// references)
# - none: Use standard docker compose without env wrapper
ENV_TOOL="${ENV_TOOL:-op}"

################################################################################
# ADVANCED CONFIGURATION
################################################################################

# DRY_RUN
# Description: Show what would be done without actually doing it
# Values: true | false
# Default: false
# Useful for testing configuration changes
DRY_RUN="${DRY_RUN:-false}"

# VERBOSE
# Description: Enable verbose output for debugging
# Values: true | false
# Default: false
# Shows detailed Docker command output
VERBOSE="${VERBOSE:-false}"

# COMPOSE_PROJECT_NAME
# Description: Docker Compose project name
# Default: empty (uses directory name)
# Set to override the default project name
COMPOSE_PROJECT_NAME="${COMPOSE_PROJECT_NAME:-}"

# STOP_TIMEOUT
# Description: Time (in seconds) to wait for containers to stop gracefully
# Default: 10
# After this timeout, containers will be forcefully killed
STOP_TIMEOUT="${STOP_TIMEOUT:-10}"

# REMOVE_ORPHANS
# Description: Remove containers for services not defined in compose file
# Values: true | false
# Default: true
# Helps keep your Docker environment clean
REMOVE_ORPHANS="${REMOVE_ORPHANS:-true}"

# Export configuration for use in scripts
export LOG_LEVEL
export PRUNE_IMAGES PRUNE_NETWORKS PRUNE_VOLUMES PRUNE_ALL_IMAGES
export PULL_BEFORE_START PULL_TIMEOUT START_TIMEOUT RECREATE_CONTAINERS
export ENV_TOOL
export DRY_RUN VERBOSE
export COMPOSE_PROJECT_NAME STOP_TIMEOUT REMOVE_ORPHANS
