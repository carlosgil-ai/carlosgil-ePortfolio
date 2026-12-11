#!/usr/bin/env bash
# Regression tests for the Claude-specific hooks in .claude/hooks.
#
# Kept separate from tests/security.sh, which covers the assistant-independent
# Git hooks, scanner, and release-source policy. Nothing here uses a real
# credential: the only secret-shaped strings are variable NAMES in commands
# that the guard is expected to refuse.
#
# shellcheck disable=SC2016
# Command strings below are literal fixtures handed to the guard, not commands
# this script runs, so a `$VAR` in single quotes is deliberate throughout.
set -uo pipefail

project_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
guard="$project_root/.claude/hooks/guard-bash.sh"
reporter="$project_root/.claude/hooks/report-guard-state.sh"
test_root="$(mktemp -d "${TMPDIR:-/tmp}/cs-claude-guard.XXXXXX")" || true
if [[ -z "$test_root" || ! -d "$test_root" ]]; then
    printf '%s\n' 'FAILED: could not create a temporary directory for the fixtures.' >&2
    exit 1
fi
trap 'rm -rf "$test_root"' EXIT

failures=0

payload() {
    jq -nc --arg command "$1" \
        '{hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: {command: $command}}'
}

# Runs the guard from $workdir so the git-state checks see the intended repo.
run_guard() {
    local command_text="$1"
    payload "$command_text" | (cd "$workdir" && bash "$guard" 2>&1)
}

expect_guard() {
    local expected="$1" label="$2" command_text="$3"
    local result=0 output
    output="$(run_guard "$command_text")" || result=$?
    if [[ "$result" != "$expected" ]]; then
        printf 'FAIL: %s (expected exit %s, received %s)\n' "$label" "$expected" "$result" >&2
        failures=$((failures + 1))
        return
    fi
    # A block reason must never echo the command back: a command can itself
    # carry secret material. Only checked for a command long enough that an
    # incidental match is implausible -- a short one like `env` is a substring
    # of ordinary prose such as "environment". The marker case below covers
    # the short commands.
    if [[ "$expected" == 2 && ${#command_text} -ge 12 && "$output" == *"$command_text"* ]]; then
        printf 'FAIL: %s echoed the inspected command into output\n' "$label" >&2
        failures=$((failures + 1))
        return
    fi
    printf 'PASS: %s\n' "$label"
}

expect_blocked() { expect_guard 2 "$1" "$2"; }
expect_allowed() { expect_guard 0 "$1" "$2"; }

new_repo() {
    local path="$1" branch="${2:-feature/test}"
    git init -q --initial-branch "$branch" "$path"
    git -C "$path" config user.name 'Claude Guard Regression Test'
    git -C "$path" config user.email 'guard-test@example.invalid'
    git -C "$path" config commit.gpgsign false
    printf '%s\n' 'content' > "$path/file.txt"
    git -C "$path" add file.txt
    git -C "$path" commit -qm 'Initial'
}

# --- A clone with hooks installed, on a feature branch ---------------------
workdir="$test_root/installed"
new_repo "$workdir"
mkdir -p "$workdir/.githooks"
printf '%s\n' '#!/bin/sh' 'exit 0' > "$workdir/.githooks/pre-push"
chmod +x "$workdir/.githooks/pre-push"
git -C "$workdir" config core.hooksPath .githooks

expect_allowed 'ordinary command passes' 'ls -la'
expect_allowed 'feature-branch push passes' 'git push -u origin feature/test'
expect_allowed 'status and diff pass' 'git status --short && git diff --stat'

# Hook bypass
expect_blocked 'commit --no-verify is blocked' 'git commit --no-verify -m "x"'
expect_blocked 'push --no-verify is blocked' 'git push --no-verify origin feature/test'
expect_blocked 'commit -n short form is blocked' 'git commit -n -m "x"'
expect_blocked 'core.hooksPath override is blocked' 'git -c core.hooksPath=/dev/null commit -m "x"'
expect_blocked 'core.hooksPath write is blocked' 'git config core.hooksPath /dev/null'

# A commit message that merely quotes a bypass flag is not an invocation of it.
expect_allowed 'quoted bypass flag in a message passes' \
    'git commit -m "document why --no-verify is refused"'
expect_allowed 'heredoc body mentioning a bypass flag passes' \
    "$(printf 'git commit -F - <<EOF\nnote: --no-verify is refused\nEOF\n')"

# Published history
expect_blocked 'force-push is blocked' 'git push --force origin feature/test'
expect_blocked 'force-with-lease is blocked' 'git push --force-with-lease origin feature/test'
expect_blocked 'short -f force-push is blocked' 'git push -f origin feature/test'
expect_blocked 'rebase is blocked' 'git rebase develop'
expect_blocked 'filter-branch is blocked' 'git filter-branch --tree-filter true HEAD'
expect_blocked 'reset --hard is blocked' 'git reset --hard origin/develop'
expect_allowed 'soft reset passes' 'git reset --soft HEAD~1'

# Protected branches, named explicitly from a feature branch
expect_blocked 'push to main is blocked' 'git push origin main'
expect_blocked 'push to develop is blocked' 'git push origin develop'
expect_blocked 'push to a protected refspec is blocked' 'git push origin HEAD:develop'
expect_blocked 'push to a fully qualified protected ref is blocked' \
    'git push origin HEAD:refs/heads/main'
expect_allowed 'feature branch named like a protected one passes' \
    'git push origin feature/main-page'

# Secret material in output
expect_blocked 'printing a secret-named variable is blocked' 'echo $API_KEY'
expect_blocked 'printing a braced secret-named variable is blocked' 'echo "${DB_PASSWORD}"'
expect_blocked 'printing a secret length is blocked' 'echo ${#API_TOKEN}'
expect_blocked 'masking a secret is still blocked' 'echo $API_KEY | sed "s/./*/g"'
expect_blocked 'bare env dump is blocked' 'env'
expect_blocked 'grepping the environment for values is blocked' 'env | grep TOKEN'
expect_blocked 'masked environment dump is still blocked' 'env | sed "s/=.*/=***/"'
expect_blocked 'printenv of a value is blocked' 'printenv API_KEY'
expect_allowed 'names-only environment listing passes' 'env | cut -d= -f1'
expect_allowed 'presence check passes' 'printenv API_KEY >/dev/null && echo SET || echo unset'
expect_allowed 'env with an assignment passes' 'env PATH=/usr/bin bash -c true'
expect_allowed 'printing a non-secret variable passes' 'echo $HOME'

# --- A clone with no pre-push hook installed -------------------------------
workdir="$test_root/no-hooks"
new_repo "$workdir"
expect_blocked 'push without an installed pre-push hook is blocked' \
    'git push -u origin feature/test'
expect_allowed 'commit without an installed hook still passes the guard' 'git commit -m "x"'

# A different hook manager is respected rather than overwritten: the guard asks
# git where the hook lives instead of assuming .githooks.
workdir="$test_root/other-manager"
new_repo "$workdir"
mkdir -p "$workdir/custom-hooks"
printf '%s\n' '#!/bin/sh' 'exit 0' > "$workdir/custom-hooks/pre-push"
chmod +x "$workdir/custom-hooks/pre-push"
git -C "$workdir" config core.hooksPath custom-hooks
expect_allowed 'an integrated third-party pre-push hook satisfies the check' \
    'git push -u origin feature/test'

# --- Bare push while standing on a protected branch ------------------------
workdir="$test_root/on-develop"
new_repo "$workdir" develop
mkdir -p "$workdir/.githooks"
printf '%s\n' '#!/bin/sh' 'exit 0' > "$workdir/.githooks/pre-push"
chmod +x "$workdir/.githooks/pre-push"
git -C "$workdir" config core.hooksPath .githooks
expect_blocked 'bare push from develop is blocked' 'git push'
expect_blocked 'bare push with a remote from develop is blocked' 'git push origin'

# --- Amend: allowed while unpublished, blocked once published --------------
workdir="$test_root/amend-local"
new_repo "$workdir"
expect_allowed 'amending an unpublished commit passes' 'git commit --amend -m "x"'

workdir="$test_root/amend-published"
new_repo "$workdir"
remote="$test_root/amend-remote.git"
git init -q --bare "$remote"
git -C "$workdir" remote add origin "$remote"
git -C "$workdir" push -q origin feature/test
git -C "$workdir" fetch -q origin
expect_blocked 'amending a published commit is blocked' 'git commit --amend -m "x"'

# --- Fail-closed behavior --------------------------------------------------
workdir="$test_root/installed"
mkdir -p "$test_root/tools"
# Everything the guard needs except jq, so the run isolates the missing-jq
# path. Only absolute paths are linked: a shell builtin reports its bare name
# and would make a dangling link.
for tool in git sed awk tr grep cat dirname bash; do
    target="$(command -v "$tool" || true)"
    if [[ "$target" == /* ]]; then
        ln -sf "$target" "$test_root/tools/$tool"
    fi
done
result=0
payload 'ls' | (cd "$workdir" && env PATH="$test_root/tools" /bin/bash "$guard") >/dev/null 2>&1 || result=$?
if [[ "$result" == 2 ]]; then
    printf 'PASS: %s\n' 'missing jq fails closed'
else
    printf 'FAIL: %s (expected exit 2, received %s)\n' 'missing jq fails closed' "$result" >&2
    failures=$((failures + 1))
fi

# --- A block reason never discloses the inspected command ------------------
# The command string itself can carry secret material, so the reason must name
# the rule only. Uses a distinctive marker so the assertion cannot pass by
# accident.
marker='REPO_GUARD_DISCLOSURE_PROBE'
disclosure_output="$(run_guard "git push --force origin feature/$marker" || true)"
if [[ "$disclosure_output" == *"$marker"* ]]; then
    printf 'FAIL: %s\n' 'a block reason disclosed the inspected command' >&2
    failures=$((failures + 1))
else
    printf 'PASS: %s\n' 'a block reason does not disclose the inspected command'
fi

# --- Non-Bash payloads are not this guard's concern ------------------------
result=0
jq -nc '{hook_event_name: "PreToolUse", tool_name: "Read", tool_input: {file_path: "x"}}' |
    (cd "$workdir" && bash "$guard") >/dev/null 2>&1 || result=$?
if [[ "$result" == 0 ]]; then
    printf 'PASS: %s\n' 'a non-Bash payload is allowed'
else
    printf 'FAIL: %s (expected exit 0, received %s)\n' 'a non-Bash payload is allowed' "$result" >&2
    failures=$((failures + 1))
fi

# --- SessionStart reporter -------------------------------------------------
check_reporter() {
    local label="$1" dir="$2" expected="$3" output
    output="$(cd "$dir" && printf '%s' '{"hook_event_name":"SessionStart"}' | bash "$reporter" 2>&1)"
    if ! printf '%s' "$output" | jq -e '.hookSpecificOutput.hookEventName == "SessionStart"' >/dev/null 2>&1; then
        printf 'FAIL: %s did not emit a valid SessionStart payload\n' "$label" >&2
        failures=$((failures + 1))
        return
    fi
    if ! printf '%s' "$output" |
        jq -e --arg want "$expected" '.hookSpecificOutput.additionalContext | contains($want)' >/dev/null 2>&1; then
        printf 'FAIL: %s did not report %s\n' "$label" "$expected" >&2
        failures=$((failures + 1))
        return
    fi
    printf 'PASS: %s\n' "$label"
}

check_reporter 'reporter reports installed hooks' "$test_root/installed" 'core.hooksPath is .githooks'
check_reporter 'reporter reports missing hooks' "$test_root/no-hooks" 'no Git hooks installed'
check_reporter 'reporter reports a third-party hook path' "$test_root/other-manager" 'different Git hook path'
check_reporter 'reporter reports a protected branch' "$test_root/on-develop" 'which is protected'

if ((failures)); then
    printf '\n%s\n' "FAILED: $failures Claude guard check(s)." >&2
    exit 1
fi
printf '\n%s\n' 'All Claude guard checks passed.'
