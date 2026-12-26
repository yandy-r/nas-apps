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
  (no `start`; use `deploy`).
  Default compose and env files resolve from the project root.
- `scripts/utils.sh`: logging (`log_info`, `log_warn`, `log_error`, `log_success`,
  `log_debug`, `print_section`; `LOG_LEVEL` defaults to `INFO`), errors (`setup_error_handling`
  for exit 130 on Ctrl-C, `die`), checks (`command_exists`, `require_commands`, `check_docker`,
  `validate_compose_file`), `confirm`, and the `EXIT_*` codes.
- `scripts/config.sh`: the 11 defaults `manage.sh` reads (`PRUNE_*`,
  `PULL_BEFORE_START`, `PULL_TIMEOUT`, `START_TIMEOUT`, `RECREATE_CONTAINERS`, `ENV_TOOL`,
  `COMPOSE_PROJECT_NAME`, `STOP_TIMEOUT`, `REMOVE_ORPHANS`); env vars
  override them.
- In `manage.sh`, start compose commands with the `COMPOSE_CMD` array (set by
  `build_compose_command`), run them directly, not through `bash -c`, and filter loader/compose
  noise from piped output with `strip_noise`; don't hand-roll either.

## Secrets (1Password)

`ENV_TOOL` is `op` (default) or `none` (plain docker compose, no env file loading;
`--env-file` is refused).

- Env template: `op/local.env` (tracked, default env file) lists every variable as
  `NAME=op://NasApps/nas-apps-local/NAME`. Values are never committed.
- Use `--env-file PATH` to override `op/local.env` for one command.
- Loader: `scripts/with-secrets.sh [--env-file FILE] [--check] [--] command [args...]`. With
  `op://` refs and `op` signed in it runs `op run --env-file=FILE -- command`. An env file with
  no refs exits 3 (use `ENV_TOOL=none`), `op` missing exits 2, signed out exits 1, missing env
  file exits 4. `--check` only runs the checks.
- Secrets in use: `TS_AUTHKEY`, `SPEEDTEST_APP_KEY` (compose). New variables: add a field to the
  1Password item and an `op://` line to `op/local.env`, never a value.
- Policy: `scripts/secrets-policy-check.sh` (`npm run lint:secrets`) runs in CI with `npm test`
  and shellcheck. It fails on tracked `.env`/`.env.*` files (except `*.example`), `op/*.env` lines not shaped
  `NAME=op://NasApps/nas-apps-<env>/NAME`, workflows reading secrets other than `GITHUB_TOKEN` /
  `OP_SERVICE_ACCOUNT_TOKEN`, or literal values for secret keys in tracked `*.yml`/`*.yaml`/`*.tpl`
  files.

## Checks before a PR

```bash
npm test                                  # with-secrets, manage.sh and policy-check tests
npm run lint:secrets                      # secrets policy
shellcheck -x manage.sh scripts/*.sh      # CI runs shellcheck too
./manage.sh deploy --dry-run --verbose    # see the compose commands without running them
```
