#!/usr/bin/env bash
# Turns the WinGet templates in this folder into finished manifests for one release.
#
#   packaging/winget/fill.sh 0.3.0 SHA256SUMS.txt out [2027-01-31]
#
# Reads the installer's hash from the release's SHA256SUMS.txt and writes
# out/manifests/w/Way2Go/Way2Go/<version>/, the folder layout microsoft/winget-pkgs wants. The date
# is the release date; without it, today's (UTC). It downloads nothing and sends nothing anywhere.
# The release workflow runs it; see docs/distribution.md.
set -euo pipefail

if [ $# -lt 3 ]; then
  echo "Usage: $0 <version> <SHA256SUMS.txt> <output folder> [release date, YYYY-MM-DD]" >&2
  exit 2
fi
version=$1 sums=$2 out=$3 date=${4:-$(date -u +%F)}

[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Not a version: $version" >&2; exit 1; }
[[ $date =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "Not a date: $date" >&2; exit 1; }
hash=$(awk '$2 == "Way2Go-Setup-x64.exe" { print toupper($1) }' "$sums")
[[ $hash =~ ^[0-9A-F]{64}$ ]] || { echo "No single hash for Way2Go-Setup-x64.exe in $sums" >&2; exit 1; }

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
folder=$out/manifests/w/Way2Go/Way2Go/$version
mkdir -p "$folder"
for template in "$here"/Way2Go.Way2Go*.yaml; do
  # The quotes only keep the templates valid YAML; filled in, WinGet's own style has none.
  sed -e "s/\"{{VERSION}}\"/$version/; s/{{VERSION}}/$version/g" \
    -e "s/\"{{RELEASE_DATE}}\"/$date/; s/\"{{INSTALLER_SHA256}}\"/$hash/" \
    "$template" > "$folder/$(basename "$template")"
done
if grep -n '{{' "$folder"/*; then echo "Some placeholders are still there." >&2; exit 1; fi
echo "WinGet manifests are in $folder"
