#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(git -C "$script_dir/.." rev-parse --show-toplevel)"
existing="$(git -C "$repo_root" config --get core.hooksPath || true)"
if [[ -n "$existing" && "$existing" != .githooks && "$existing" != "$repo_root/.githooks" ]]; then
    printf '%s\n' 'Hook installation blocked: an existing hooksPath must be reviewed and integrated first.' >&2
    exit 2
fi
if ! command -v gitleaks >/dev/null 2>&1; then
    printf '%s\n' 'Hook installation blocked: install Gitleaks first.' >&2
    exit 2
fi
chmod +x "$repo_root/.githooks/pre-commit" "$repo_root/.githooks/pre-push"
git -C "$repo_root" config --local core.hooksPath .githooks
printf '%s\n' 'Git security hooks installed for this clone.'