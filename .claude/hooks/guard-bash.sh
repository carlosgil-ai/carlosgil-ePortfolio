#!/usr/bin/env bash
# Claude Code PreToolUse guard for Bash commands.
#
# Scope: this blocks a short list of Bash commands that would disable the
# repository's own Git hooks, rewrite published history, or print secret
# material. It does NOT scan for secrets itself: .githooks/pre-commit and
# .githooks/pre-push own that, through scripts/scan-secrets.sh, which is
# fail-closed and scans the outgoing commit range. This guard's job is to keep
# those hooks in the path, not to replace them.
#
# Limits, stated plainly: this is pattern matching over one command string. It
# is not a sandbox and not an access-control boundary. It sees only Claude's
# Bash tool, so it does not cover the user's own terminal, Copilot, or any
# other agent. Obfuscated, indirect, or interpreter-mediated commands can
# evade it. The Git hooks, CI, and the GitHub ruleset are the enforcement.
#
# Protocol: reads a PreToolUse payload on stdin. Exit 0 allows, exit 2 blocks
# and shows stderr to Claude. Register it with "onFailure": "block" so a crash
# or timeout blocks rather than allows.
#
# Never prints the inspected command back out: a command can itself contain
# secret material, and a block reason must not become a disclosure channel.

set -uo pipefail

block() {
    printf 'Blocked by the repository Claude guard: %s\n' "$1" >&2
    printf '%s\n' 'The command is not shown, to keep secret material out of output.' >&2
    exit 2
}

command -v jq >/dev/null 2>&1 ||
    block 'jq is required to evaluate this guard and is not installed. Install jq (for example, brew install jq); the guard fails closed rather than allowing unchecked commands.'

payload="$(cat)"

tool_name="$(printf '%s' "$payload" | jq -r '.tool_name // empty' 2>/dev/null || true)"
[[ "$tool_name" == Bash ]] || exit 0

command_text="$(printf '%s' "$payload" | jq -r '.tool_input.command // empty' 2>/dev/null || true)"
[[ -n "$command_text" ]] || exit 0

# Heredoc bodies are stdin data, never executed. Dropping them stops a commit
# message that quotes `--no-verify` from being read as an invocation of it.
strip_heredocs() {
    awk '
        /<<-?[[:space:]]*"?'"'"'?[A-Za-z_][A-Za-z0-9_]*"?'"'"'?/ && !skipping {
            match($0, /<<-?[[:space:]]*"?'"'"'?[A-Za-z_][A-Za-z0-9_]*"?'"'"'?/)
            head = substr($0, 1, RSTART - 1)
            tag = substr($0, RSTART, RLENGTH)
            gsub(/^<<-?[[:space:]]*["'"'"']?/, "", tag)
            gsub(/["'"'"']?$/, "", tag)
            print head
            delim = tag
            skipping = 1
            next
        }
        skipping {
            line = $0
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
            if (line == delim) { skipping = 0 }
            next
        }
        { print }
    '
}

executed="$(printf '%s' "$command_text" | strip_heredocs)"

# For flag and subcommand matching, blank out quoted bodies so a flag quoted as
# an argument (a commit message, a grep pattern) is not read as an invocation.
# Kept separate from the secret-exposure checks below, where a quoted body is
# exactly where the value appears (`echo "$API_KEY"`).
flags="$(printf '%s' "$executed" | sed -e "s/'[^']*'/''/g" -e 's/"[^"]*"/""/g')"

# One command per line, so a rule cannot match a subcommand name in one segment
# against a flag in another.
# shellcheck disable=SC2020  # every separator maps to a newline; the repeat is deliberate
segments="$(printf '%s' "$flags" | tr '\n;&|`' '\n\n\n\n\n')"

git_segments() {
    printf '%s\n' "$segments" | grep -E '(^|[[:space:]])git([[:space:]]|$)' || true
}

in_repo() {
    [[ "$(git rev-parse --is-inside-work-tree 2>/dev/null || true)" == true ]]
}

# --- Hook bypass -----------------------------------------------------------
# The Git hooks are the fail-closed secret scan. Removing them from the path is
# never a legitimate step, so these are denials and carry no bypass variable.

if printf '%s\n' "$segments" | grep -Eq -- '--no-verify'; then
    block 'the command disables Git verification hooks (--no-verify). Those hooks run the fail-closed secret scan over the outgoing commit range. Fix the finding instead of skipping the scan.'
fi

if git_segments | grep -Eq '(^|[[:space:]])commit([[:space:]]|$)' &&
    git_segments | grep -Eq '(^|[[:space:]])-[a-zA-Z]*n[a-zA-Z]*([[:space:]]|$)'; then
    block 'the command appears to run git commit -n, the short form of --no-verify, which skips the fail-closed secret scan.'
fi

if printf '%s\n' "$segments" | grep -Eq 'core\.hooksPath'; then
    block 'the command changes core.hooksPath, which decides whether the repository security hooks run at all. Change the hook path deliberately, outside an agent session, using scripts/install-hooks.sh.'
fi

# --- Published history -----------------------------------------------------
# A force-push or rewrite of a commit that already exists on a remote leaves the
# branch recoverable only by another force-push, which is itself forbidden.

if git_segments | grep -Eq '(^|[[:space:]])push([[:space:]]|$)' &&
    git_segments | grep -Eq -- '(--force(-with-lease|-if-includes)?|(^|[[:space:]])-[a-zA-Z]*f[a-zA-Z]*([[:space:]]|$))'; then
    block 'the command force-pushes. A force-push can overwrite remote history and is the only way to reconcile a rewritten published commit, so neither is permitted. Make a new commit instead.'
fi

if git_segments | grep -Eq '(^|[[:space:]])(rebase|filter-branch|filter-repo)([[:space:]]|$)'; then
    block 'the command rewrites commit history (rebase or filter). Published history must not be rewritten, and an unpublished rewrite still needs your explicit direction outside an agent session.'
fi

if git_segments | grep -Eq '(^|[[:space:]])reset([[:space:]]|$)' &&
    git_segments | grep -Eq -- '--hard'; then
    block 'git reset --hard discards uncommitted work irreversibly. Stash or commit the work first.'
fi

# `git commit --amend` is fine on a commit that is not yet on a remote, and
# forbidden once it is. Ask git which case this is rather than guessing.
if git_segments | grep -Eq '(^|[[:space:]])commit([[:space:]]|$)' &&
    git_segments | grep -Eq -- '--amend'; then
    if in_repo && [[ -n "$(git branch -r --contains HEAD 2>/dev/null || true)" ]]; then
        block 'the command amends a commit that already exists on a remote. Amending it diverges the branch from origin, and the only reconciliation is a force-push. Make a new commit instead.'
    fi
fi

# --- Protected branches ----------------------------------------------------
# .githooks/pre-push already refuses these. Catching them here gives a clear
# reason before the command runs, and still works if the hook was never
# installed in this clone.

is_protected_ref() {
    case "${1##*:}" in
        main | develop | refs/heads/main | refs/heads/develop) return 0 ;;
    esac
    return 1
}

pushes_protected_branch() {
    local segment word saw_push=0 named_ref=0
    while IFS= read -r segment; do
        printf '%s\n' "$segment" | grep -Eq '(^|[[:space:]])push([[:space:]]|$)' || continue
        saw_push=1
        for word in $segment; do
            case "$word" in
                -*) continue ;;
            esac
            if is_protected_ref "$word"; then return 0; fi
            case "$word" in
                git | push) continue ;;
                *:*) named_ref=1 ;;
            esac
        done
    done < <(git_segments)

    # A bare `git push` with no refspec pushes the current branch.
    if ((saw_push)) && ((named_ref == 0)) && in_repo; then
        is_protected_ref "$(git symbolic-ref --quiet --short HEAD 2>/dev/null || true)" && return 0
    fi
    return 1
}

if pushes_protected_branch; then
    block 'the command pushes directly to a protected branch (main or develop). Those branches are updated only through a reviewed pull request.'
fi

# --- The secret scan must actually be in the path --------------------------
# Claimed narrowly: an executable pre-push hook exists and will run. It does not
# claim that hook scans for secrets, so a different hook manager is respected
# rather than overwritten. Verifying the hook this way asks git where the hook
# lives instead of assuming .githooks, so an integrated manager still passes.

if git_segments | grep -Eq '(^|[[:space:]])push([[:space:]]|$)' && in_repo; then
    hook_path="$(git rev-parse --git-path hooks/pre-push 2>/dev/null || true)"
    if [[ -z "$hook_path" || ! -x "$hook_path" ]]; then
        block 'no executable pre-push hook is installed in this clone, so the outgoing-history secret scan would not run. Run scripts/install-hooks.sh with bash first. Git never activates hooks from a template or a fresh clone on its own.'
    fi
fi

# --- Secret material in output ---------------------------------------------
# Checked against the quote-preserving text: the value is normally inside the
# quotes. Metadata counts as disclosure too, so a length or a masked preview is
# refused on the same footing as the value.

secret_name='(SECRET|PASSWORD|PASSWD|KEY|TOKEN|CREDENTIAL|PASSPHRASE)'

if printf '%s\n' "$executed" |
    grep -Eq '(^|[[:space:];&|`(])(echo|printf)([[:space:]]|$)' &&
    printf '%s\n' "$executed" | grep -Eqi '\$\{?#?[A-Za-z_]*'"$secret_name"'[A-Za-z_]*\}?'; then
    block 'the command prints a variable whose name indicates secret material. Never emit the value, and never emit metadata derived from it such as a length, prefix, or masked form, because that narrows an attacker search space. Test presence only, by redirecting printenv NAME to /dev/null and reporting its exit status.'
fi

# `env VAR=value cmd` sets the environment for a child process and prints
# nothing, so it is allowed. A dump of the environment is not.
# shellcheck disable=SC2020  # every separator maps to a newline; the repeat is deliberate
env_dump_segments="$(printf '%s\n' "$executed" |
    tr '\n;&`' '\n\n\n\n' |
    grep -E '(^|[[:space:]])(env|printenv)([[:space:]]|$)' |
    grep -Ev '(^|[[:space:]])env[[:space:]]+[A-Za-z_][A-Za-z0-9_]*=' || true)"

if [[ -n "$env_dump_segments" ]]; then
    # Names-only listing and a redirected presence check disclose nothing.
    if ! printf '%s\n' "$env_dump_segments" | grep -Eq 'cut[[:space:]]+-d=?|>[[:space:]]*/dev/null'; then
        block 'the command reads the environment in a form that can print secret values. A mask is not a safeguard: a URL-only mask still prints a standalone password variable in full. To list what exists, print names only, by piping env through cut -d= -f1. To check one credential, redirect printenv NAME to /dev/null and report its exit status.'
    fi
fi

exit 0
