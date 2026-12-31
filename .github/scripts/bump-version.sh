#!/usr/bin/env bash
# Usage: bump-version.sh <app version> <VictoriaMetrics tag>
set -euo pipefail

app_version="$1"
vm_version="$2"
cd "$(dirname "$0")/../../victoria-metrics"

sed -i "s/^version: .*/version: \"${app_version}\"/" config.yaml
sed -i "s/^ARG VERSION=.*/ARG VERSION=${vm_version}/" Dockerfile

# Changes waiting under "## Unreleased" become part of this version's notes.
{
    printf '## %s\n\n' "${app_version}"
    printf -- '- Includes VictoriaMetrics %s\n' "${vm_version#v}"
    printf '  See the full changelog: https://docs.victoriametrics.com/victoriametrics/changelog/#%s\n' "${vm_version//./}"
    if [ "$(head -1 CHANGELOG.md)" = "## Unreleased" ]; then
        tail -n +3 CHANGELOG.md
    else
        echo
        cat CHANGELOG.md
    fi
} > CHANGELOG.new
mv CHANGELOG.new CHANGELOG.md

grep -qx "version: \"${app_version}\"" config.yaml
grep -qx "ARG VERSION=${vm_version}" Dockerfile
