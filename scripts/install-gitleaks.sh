#!/usr/bin/env bash
set -euo pipefail

if [[ "$(uname -s)" != Linux || "$(uname -m)" != x86_64 || "$#" != 1 ]]; then
    printf '%s\n' 'This installer requires Linux x86_64 and a destination directory. On macOS use brew install gitleaks.' >&2
    exit 2
fi
destination="$1"
archive_dir="$(mktemp -d)"
trap 'rm -rf "$archive_dir"' EXIT
version='8.30.1'
checksum='551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb'
archive="gitleaks_${version}_linux_x64.tar.gz"
curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
    "https://github.com/gitleaks/gitleaks/releases/download/v${version}/${archive}" \
    --output "$archive_dir/$archive"
printf '%s  %s\n' "$checksum" "$archive_dir/$archive" | sha256sum --check --status
tar -xzf "$archive_dir/$archive" -C "$archive_dir" gitleaks
mkdir -p "$destination"
install -m 0755 "$archive_dir/gitleaks" "$destination/gitleaks"
printf '%s\n' 'Verified Gitleaks installed.'