#!/usr/bin/env bash
# Claude Code SessionStart reporter.
#
# States, as fact, whether this clone has the repository's Git hooks installed
# and whether a secret scanner is present. Git does not activate hooks from a
# template or a fresh clone, so a clone where `scripts/install-hooks.sh` was
# never run has no local secret scan at all — and nothing otherwise says so
# until a push is attempted.
#
# Reports only; it makes no decision and blocks nothing. Emits no secret
# values and no secret-derived metadata: every value below is a tool name, a
# path, or a branch name.

set -uo pipefail

note() {
    printf '%s' "$1" |
        jq -Rs '{hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: .}}'
}

command -v jq >/dev/null 2>&1 || exit 0
[[ "$(git rev-parse --is-inside-work-tree 2>/dev/null || true)" == true ]] || exit 0

lines=()

hooks_path="$(git config --local --get core.hooksPath 2>/dev/null || true)"
if [[ "$hooks_path" == .githooks ]]; then
    lines+=('This clone has the repository Git hooks installed (core.hooksPath is .githooks). Commits and pushes run the fail-closed secret scan in scripts/scan-secrets.sh.')
elif [[ -n "$hooks_path" ]]; then
    lines+=("This clone uses a different Git hook path than the repository's own ($hooks_path). The repository secret scan may not run on commit or push. scripts/install-hooks.sh deliberately refuses to overwrite another hook manager; integrating the two is a manual step.")
else
    lines+=('This clone has no Git hooks installed: core.hooksPath is unset, so .githooks/pre-commit and .githooks/pre-push do not run and there is no local secret scan. The documented fix is to run scripts/install-hooks.sh with bash. CI still scans after a push, which is after content has already reached GitHub.')
fi

if ! command -v gitleaks >/dev/null 2>&1; then
    lines+=('Gitleaks is not installed on this machine, so scripts/scan-secrets.sh exits non-zero rather than reporting a clean scan.')
fi

branch="$(git symbolic-ref --quiet --short HEAD 2>/dev/null || true)"
case "$branch" in
    main | develop)
        lines+=("The checked-out branch is $branch, which is protected: commits and pushes to it are refused, and changes reach it only through a reviewed pull request.")
        ;;
esac

note "$(printf '%s\n' "${lines[@]}")"
