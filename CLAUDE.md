# CLAUDE.md

Guidance for Claude Code (claude.ai/code) in this repository. See `AGENTS.md` for commands and
bash style, and `README.md` for setup and usage.

## Project

Docker Compose stack for self-hosted family services (Uptime Kuma, Speedtest Tracker,
Stirling PDF) on Tailscale, managed by `manage.sh`. Secrets come from 1Password at runtime.

## Service pattern

Each service is two containers:

1. `<name>-ts`: Tailscale sidecar (`tailscale/tailscale`) with `TS_HOSTNAME`, `TS_AUTHKEY` and
   `TS_SERVE_CONFIG=/config/config.json`, mounting `./config/tailscale/<name>-ts`.
2. The app, with `network_mode: "service:<name>-ts"`.

When adding a service, copy an existing pair in `docker-compose.yml`: json-file logging with
`DOCKERLOGGING_MAXFILE` / `DOCKERLOGGING_MAXSIZE`, `TZ`/`PUID`/`PGID`, data under
`${DOCKER_DIR}/<name>`, and a tracked serve config in `config/tailscale/<name>-ts/config.json`.

## Scripts

- `manage.sh`: commands `pull`, `deploy`, `stop`, `rebuild`, `delete`, `prune`, `status`
  (`start` is only an npm alias for `deploy`). Optional first argument `local|dev|staging|prod`.
  Default compose and env files resolve from the project root.
- `scripts/utils.sh`: logging (`log_info`, `log_warn`, `log_error`, `log_success`,
  `log_debug`, `print_section`), errors (`setup_error_handling` for exit 130 on Ctrl-C, `die`),
  checks (`command_exists`, `require_commands`, `check_docker`, `validate_env_file`,
  `validate_compose_file`), `confirm`, and the `EXIT_*` codes.
- `scripts/config.sh`: the 14 defaults `manage.sh` reads (`LOG_LEVEL`, `PRUNE_*`,
  `PULL_BEFORE_START`, `PULL_TIMEOUT`, `START_TIMEOUT`, `RECREATE_CONTAINERS`, `ENV_TOOL`,
  `DRY_RUN`, `VERBOSE`, `COMPOSE_PROJECT_NAME`, `STOP_TIMEOUT`, `REMOVE_ORPHANS`); env vars
  override them.
- In `manage.sh`, build compose commands with `build_compose_command` and filter loader/compose
  noise from piped output with `strip_noise`; don't hand-roll either.

## Secrets (1Password)

`ENV_TOOL` is `op` (default) or `none` (plain docker compose, no env file loading).

- Env template: `op/local.env` (tracked, default env file) lists every variable as
  `NAME=op://NasApps/nas-apps-local/NAME`. Values are never committed.
- Other environments: `op/dev.env`, `op/staging.env`, `op/prod.env` (items `nas-apps-dev`,
  `nas-apps-staging`, `nas-apps-prod`). If `op/<env>.env` is missing, `manage.sh` falls back to
  an untracked `.env.<env>` in the repo root.
- Env file resolution: `--env-file PATH` > environment argument > default `op/local.env`.
- Loader: `scripts/with-secrets.sh [--env-file FILE] [--check] [--] command [args...]`. With
  `op://` refs and `op` signed in it runs `op run --env-file=FILE -- command`; with no refs it
  exports the plain `KEY=VALUE` lines. Refs with `op` missing exit 2, signed out exit 1, missing
  env file exits 4. `--check` only runs the checks.
- Config templates: files an app reads directly live in `op/*.tpl` with
  `{{ op://NasApps/nas-apps-local/NAME }}` refs (e.g. `op/autoscan.yml.tpl`). Render with
  `scripts/with-secrets.sh --inject TEMPLATE --out FILE` (mode 0600; refuses non-ignored paths in
  the repo) or `npm run render:autoscan -- FILE`. `op inject` resolves refs in comments too, so
  every named field must exist.
- Secrets in use: `TS_AUTHKEY`, `SPEEDTEST_APP_KEY` (compose), `AUTOSCAN_PLEX_TOKEN`,
  `AUTOSCAN_WEBHOOK_PASSWORD` (autoscan template). New variables: add a field to the 1Password
  item and an `op://` line to `op/local.env`, never a value.
- Policy: `scripts/secrets-policy-check.sh` (`npm run lint:secrets`) runs in CI with `npm test`
  and shellcheck. It fails on mentions of the retired env tool or its key vars, tracked
  `.env`/`.env.*` files (except `*.example`), `op/*.env` lines not shaped
  `NAME=op://NasApps/nas-apps-<env>/NAME`, workflows reading secrets other than `GITHUB_TOKEN` /
  `OP_SERVICE_ACCOUNT_TOKEN`, or literal values for secret keys in tracked `*.yml`/`*.yaml`/`*.tpl`
  files.

## Checks before a PR

```bash
npm test                                  # with-secrets and policy-check tests
npm run lint:secrets                      # secrets policy
shellcheck -x manage.sh scripts/*.sh      # CI runs shellcheck too
./manage.sh deploy --dry-run --verbose    # see the compose commands without running them
```
