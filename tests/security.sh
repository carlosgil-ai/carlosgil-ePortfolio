#!/usr/bin/env bash
set -euo pipefail

project_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
scanner="$project_root/scripts/scan-secrets.sh"
test_root="$(mktemp -d)"
trap 'rm -rf "$test_root"' EXIT
fixture="$test_root/repository"
mkdir -p "$fixture"
git init -q "$fixture"
git -C "$fixture" config user.name 'Security Regression Test'
git -C "$fixture" config user.email 'security-test@example.invalid'
git -C "$fixture" config commit.gpgsign false
git -C "$fixture" config core.hooksPath /dev/null
printf '%s\n' 'Clean initial content' > "$fixture/content.txt"
git -C "$fixture" add content.txt
git -C "$fixture" commit -qm 'Clean test fixture'
base="$(git -C "$fixture" rev-parse HEAD)"

expect_result() {
    local expected="$1"
    local label="$2"
    shift 2
    local result=0
    local output
    output="$(cd "$fixture" && "$@" 2>&1)" || result=$?
    if [[ "$result" != "$expected" ]]; then
        printf 'FAIL: %s (expected %s, received %s)\n' "$label" "$expected" "$result" >&2
        exit 1
    fi
    if [[ "$output" == *"REPO_SECURITY_"* ]]; then
        printf 'FAIL: %s disclosed matched content\n' "$label" >&2
        exit 1
    fi
    printf 'PASS: %s\n' "$label"
}

expect_result 0 'clean repository passes' bash "$scanner" all
printf '%s%s\n' 'REPO_SECURITY_' 'TEST_CANARY' > "$fixture/canary.txt"
git -C "$fixture" add canary.txt
expect_result 1 'staged marker is blocked without disclosure' bash "$scanner" staged
expect_result 1 'working-tree marker is blocked' bash "$scanner" tree
git -C "$fixture" commit -qm 'Add harmless scanner canary'
git -C "$fixture" rm -q canary.txt
git -C "$fixture" commit -qm 'Delete harmless scanner canary'
expect_result 0 'deleted marker is absent from current tree' bash "$scanner" tree
expect_result 1 'deleted marker remains blocked in outgoing history' bash "$scanner" history "$base..HEAD"
expect_result 1 'full history detects deleted marker' bash "$scanner" all
expect_result 128 'invalid revision fails closed' bash "$scanner" history invalid-security-test-ref

mkdir "$test_root/tools"
ln -s "$(command -v git)" "$test_root/tools/git"
ln -s "$(command -v dirname)" "$test_root/tools/dirname"
expect_result 2 'missing scanner fails closed' env PATH="$test_root/tools" /bin/bash "$scanner" tree
printf '%s\n' '#!/bin/sh' 'exit 3' > "$test_root/tools/gitleaks"
chmod +x "$test_root/tools/gitleaks"
expect_result 2 'broken scanner fails closed' env PATH="$test_root/tools" /bin/bash "$scanner" tree

git clone -q --depth 1 "file://$fixture" "$test_root/shallow"
fixture="$test_root/shallow"
expect_result 2 'shallow history fails closed' bash "$scanner" history

fixture="$test_root/hooks"
git init -q --initial-branch security-test "$fixture"
git -C "$fixture" config user.name 'Security Regression Test'
git -C "$fixture" config user.email 'security-test@example.invalid'
git -C "$fixture" config commit.gpgsign false
cp -R "$project_root/.githooks" "$fixture/.githooks"
mkdir "$fixture/scripts"
cp "$project_root/scripts/scan-secrets.sh" "$project_root/scripts/install-hooks.sh" "$fixture/scripts/"
cp "$project_root/.gitleaks.toml" "$fixture/.gitleaks.toml"
expect_result 0 'hooks install successfully' bash "$fixture/scripts/install-hooks.sh"
expect_result 0 'hook installation is idempotent' bash "$fixture/scripts/install-hooks.sh"
git -C "$fixture" add .
expect_result 0 'feature branch commit passes installed hook' git commit -qm 'Clean hook fixture'
git -C "$fixture" switch -qc develop
expect_result 1 'direct develop commit is blocked' git commit --allow-empty -qm 'Must be blocked'
git -C "$fixture" switch -qc main
expect_result 1 'direct main commit is blocked' git commit --allow-empty -qm 'Must be blocked'
git -C "$fixture" switch -q security-test
head_sha="$(git -C "$fixture" rev-parse HEAD)"
zero_sha='0000000000000000000000000000000000000000'

invoke_push() {
    "$fixture/.githooks/pre-push" origin unused < "$test_root/push-input"
}

printf 'refs/heads/security-test %s refs/heads/main %s\n' "$head_sha" "$zero_sha" > "$test_root/push-input"
expect_result 1 'direct main push is blocked' invoke_push
printf 'refs/heads/security-test %s refs/heads/develop %s\n' "$head_sha" "$zero_sha" > "$test_root/push-input"
expect_result 1 'direct develop push is blocked' invoke_push
printf 'refs/heads/security-test %s refs/heads/security-test %s\n' "$head_sha" "$zero_sha" > "$test_root/push-input"
expect_result 0 'new clean feature push passes' invoke_push
printf '%s%s\n' 'REPO_SECURITY_' 'TEST_CANARY' > "$fixture/canary.txt"
git -C "$fixture" add canary.txt
expect_result 1 'installed pre-commit blocks staged marker' git commit -qm 'Must be blocked'
git -C "$fixture" restore --staged canary.txt
rm "$fixture/canary.txt"
git -C "$fixture" config core.hooksPath custom-hooks
expect_result 2 'installer preserves an existing hooksPath' bash "$fixture/scripts/install-hooks.sh"
