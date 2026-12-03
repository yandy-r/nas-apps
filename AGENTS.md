# AGENTS.md

## Build/Test/Lint Commands

- **Deploy/Start**: `npm run deploy` or `./manage.sh deploy` (pull images and start)
- **Stop**: `npm run stop` or `./manage.sh stop` (graceful shutdown)
- **Test utilities**: `./scripts/test-utils.sh` (test utils.sh functions)
- **Test config**: `./scripts/test-config.sh` (validate configuration)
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
- **Prerequisites**: Always call `check_docker`, `check_1password`, etc. before operations
- **Comments**: Use shellcheck directives (`# shellcheck source=...`) and function documentation headers
- **Readonly variables**: Use `readonly` for constants and script-level configuration
- **Variable naming**: `UPPERCASE_WITH_UNDERSCORES` for constants/globals, `lowercase_with_underscores` for locals
