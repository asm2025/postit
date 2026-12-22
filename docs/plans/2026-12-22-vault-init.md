# Vault Init Implementation Plan

**Goal:** Someone without the password of `!ref/vault.7z` can run postit: `vault init` creates the secrets of an environment, and they can pack them into an archive of their own.

**Contract:** [04. Infrastructure and tooling](../contracts/04.%20infrastructure%20and%20tooling.md), V1.

## Decisions

- **Fill, never replace.** `init` writes missing files and keys and leaves every non-empty value alone, so running it twice, or over an extracted vault, loses nothing.
- **`--force` answers one question:** "create new secrets although the archive may hold shared ones". It never means "overwrite".
- **`development` is the default environment**, as everywhere the environment is optional.
- **`pack` guards the archive.** It refuses to drop a file that only the archive holds unless `--force`, so `init --force` and then `pack` with the shared password cannot lose the other environments. `pack --new-password` skips the check: it never opens the old archive.
- **No 7-Zip.** `init` runs before the scripts look for it.
- **The identity mail signing key stays with `cargo xtask zitadel-bootstrap`**, because Zitadel issues it.
- **A new required secret** is added to `init`, in both halves, and to `doctor`.

## Tasks

- [x] `tests/scripts/vault_init.sh`: the files and keys of each environment, `doctor` accepting the result, a complete vault left byte for byte, filling gaps in a file with a BOM, CRLF endings and special characters, a rotated vault key, the guard, bad arguments, and no 7-Zip.
- [x] `vault.sh` and `vault.ps1`: `init`.
- [x] `vault pack`: the guard against dropping files, with tests in `tests/scripts/vault.sh`.
- [x] `scripts/lib/common.sh`: `env_value` ignores a leading BOM, as the PowerShell half does.
- [x] `compose` and `doctor`: the missing-files hint names `init`.
- [x] Contract 04, `README.md`, `docs/scripts.md`, `docs/deployment.md`, `AGENTS.md`, and the `scripts` skill.

## Verification

Run `bash tests/scripts/vault_init.sh`, and the `vault`, `doctor`, `compose`, and `db` tests, which share the changed code. CI runs all of them in the `docker` job.
