# AGENTS.md

## Build/Test/Lint Commands

- **Deploy/Start**: `npm run deploy` or `./manage.sh deploy` (pull images and start)
- **Stop**: `npm run stop` or `./manage.sh stop` (graceful shutdown)
- **Tests**: `npm test` (with-secrets loader and secrets policy-check tests)
- **Secrets policy**: `npm run lint:secrets`
- **ShellCheck**: `shellcheck -x manage.sh scripts/*.sh` (CI runs it)
- **Dry run**: `./manage.sh deploy --dry-run --verbose`
- **Markdown style**: `.markdownlint.json` is editor config only (fenced code blocks, 2-space list indent); no script runs markdownlint
- **Single service**: `npm run deploy:service -- <service-name>` or `./manage.sh deploy --service=<name>`
- **Logs**: `npm run logs` (view) or `npm run logs:follow` (tail -f)

## Code Style Guidelines

### Bash Scripts

- **Set strict mode**: Always use `set -euo pipefail` at top of scripts
- **Source utilities**: `source "${SCRIPT_DIR}/scripts/utils.sh"` for all management scripts
- **Error handling**: Use `setup_error_handling` early; use `die "message"` not raw `exit`
- **Logging**: Use `log_info`, `log_warn`, `log_error`, `log_success`, `log_debug` (never echo/printf to user)
- **Exit codes**: Use constants from utils.sh (`EXIT_SUCCESS`, `EXIT_GENERAL_ERROR`, `EXIT_MISSING_DEPENDENCY`, etc.)
- **Exception**: `scripts/with-secrets.sh` is standalone. It wraps commands whose output callers parse, so it does not source `utils.sh` and must not change `LOG_LEVEL`. It has its own `die <code> <line>...`, which writes only to stderr, and uses the exit codes listed in its header.
- **Prerequisites**: Call `check_docker` / `require_commands` before operations; 1Password is checked by `scripts/with-secrets.sh --check`
- **Comments**: Use shellcheck directives (`# shellcheck source=...`) and function documentation headers
- **Readonly variables**: Use `readonly` for constants and script-level configuration
- **Variable naming**: `UPPERCASE_WITH_UNDERSCORES` for constants/globals, `lowercase_with_underscores` for locals
