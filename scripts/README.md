# Scripts

Helper scripts used from the repository root. For usage, see the top-level `README.md`.

| File | Purpose |
| --- | --- |
| `utils.sh` | Logging, error handling and validation helpers, sourced by `manage.sh` and `secrets-policy-check.sh`. |
| `config.sh` | Default settings, sourced by `manage.sh`. |
| `with-secrets.sh` | Loads the env file (`op/local.env` by default) and runs a command with it. |
| `secrets-policy-check.sh` | Secrets policy check (`npm run lint:secrets`). |
| `with-secrets-test.sh`, `manage-test.sh`, `secrets-policy-check-test.sh` | Tests run by `npm test` and CI. |
