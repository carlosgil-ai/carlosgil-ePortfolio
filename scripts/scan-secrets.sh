#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(git rev-parse --show-toplevel)"
mode="${1:-all}"

if ! command -v gitleaks >/dev/null 2>&1; then
    printf '%s\n' 'Secret scan blocked: install Gitleaks before continuing.' >&2
    exit 2
fi

scan() {
    local result=0
    gitleaks "$@" --config "$script_dir/../.gitleaks.toml" \
        --redact=100 --no-banner --log-level error --ignore-gitleaks-allow \
        --gitleaks-ignore-path /dev/null --timeout 120 >/dev/null 2>&1 || result=$?
    case "$result" in
        0) ;;
        1)
            printf '%s\n' 'Secret scan blocked: potential secret detected. No matched content is displayed.' >&2
            exit 1
            ;;
        *)
            printf '%s\n' 'Secret scan blocked: scanner failed. Repair the scanner before continuing.' >&2
            exit 2
            ;;
    esac
}

case "$mode" in
    staged)
        scan git --pre-commit --staged "$repo_root"
        ;;
    tree)
        scan dir "$repo_root"
        ;;
    history|all)
        if [[ "$(git rev-parse --is-shallow-repository)" != false ]]; then
            printf '%s\n' 'Secret scan blocked: fetch complete Git history before scanning.' >&2
            exit 2
        fi
        revision="${2:---all}"
        if [[ "$revision" != --all ]]; then
            git rev-list "$revision" -- >/dev/null
        fi
        scan git --log-opts="$revision" "$repo_root"
        if [[ "$mode" == all ]]; then
            scan dir "$repo_root"
        fi
        ;;
    *)
        printf '%s\n' 'Usage: scan-secrets.sh [staged|tree|history|all] [revision-range]' >&2
        exit 2
        ;;
esac

printf '%s\n' 'Secret scan passed.'