#!/usr/bin/env bash
set -euo pipefail

if [[ "$#" != 2 || ! "$1" =~ ^(bootstrap|enforce)$ || ! "$2" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
    printf '%s\n' 'Usage: configure-github.sh bootstrap|enforce OWNER/REPO' >&2
    exit 2
fi
mode="$1"
repository="$2"
script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
template="$script_dir/../.github/rulesets/protected-branches.json"
command -v gh >/dev/null
command -v jq >/dev/null

if [[ "$(gh api "repos/$repository" --jq '.permissions.admin')" != true ]]; then
    printf '%s\n' 'Repository administration permission is required.' >&2
    exit 2
fi

if [[ "$mode" == enforce ]]; then
    successes="$(gh api "repos/$repository/commits/main/check-runs" \
        --jq '[.check_runs[] | select(.name == "repository-security" and .app.slug == "github-actions" and .conclusion == "success")] | length')"
    if [[ "$successes" == 0 ]]; then
        printf '%s\n' 'Enforcement blocked: publish the workflow and pass repository-security on the current main commit first.' >&2
        exit 2
    fi
fi

if ! gh api "repos/$repository/git/ref/heads/main" --silent 2>/dev/null; then
    printf '%s\n' 'Configuration blocked: the remote main branch must exist first.' >&2
    exit 2
fi

gh api --method PATCH "repos/$repository" \
    -f default_branch=main -F delete_branch_on_merge=true \
    -F allow_auto_merge=false --silent

gh api --method PUT "repos/$repository/actions/permissions/workflow" \
    -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false --silent

gh api --method PUT "repos/$repository/actions/permissions" \
    --input - --silent <<'JSON'
{
  "enabled": true,
  "allowed_actions": "selected",
  "sha_pinning_required": true
}
JSON

gh api --method PUT "repos/$repository/actions/permissions/selected-actions" \
    --input - --silent <<'JSON'
{
  "github_owned_allowed": false,
  "verified_allowed": false,
  "patterns_allowed": [
    "actions/checkout@*",
    "actions/configure-pages@*",
    "actions/upload-pages-artifact@*",
    "actions/upload-artifact@*",
    "actions/deploy-pages@*"
  ]
}
JSON

gh api --method PUT "repos/$repository/vulnerability-alerts" --silent
gh api --method PUT "repos/$repository/automated-security-fixes" --silent

ruleset_id="$(gh api "repos/$repository/rulesets" \
    --jq '.[] | select(.name == "repository-security-baseline") | .id')"
if [[ -n "$ruleset_id" && ! "$ruleset_id" =~ ^[0-9]+$ ]]; then
    printf '%s\n' 'Ruleset update blocked: duplicate baseline names require manual review.' >&2
    exit 2
fi

if [[ "$mode" == bootstrap ]]; then
    if [[ -n "$ruleset_id" ]]; then
        if [[ "$(gh api "repos/$repository/rulesets/$ruleset_id" --jq '[.rules[] | select(.type == "required_status_checks")] | length')" != 0 ]]; then
            printf '%s\n' 'Bootstrap blocked: existing required checks will not be weakened. Use enforce instead.' >&2
            exit 2
        fi
    fi
    payload="$(jq '.rules |= map(select(.type != "required_status_checks"))' "$template")"
else
    payload="$(jq '.' "$template")"
fi

if [[ -n "$ruleset_id" ]]; then
    gh api --method PUT "repos/$repository/rulesets/$ruleset_id" --input - --silent <<< "$payload"
else
    gh api --method POST "repos/$repository/rulesets" --input - --silent <<< "$payload"
fi

printf 'GitHub baseline applied to %s (%s).\n' "$repository" "$mode"
if [[ "$mode" == bootstrap ]]; then
    printf '%s\n' 'PENDING: publish and pass the security workflow, then run enforce to require its check.'
fi
printf '%s\n' 'Native secret scanning, licensing, account access, app permissions, and reviewer policies require separate review.'