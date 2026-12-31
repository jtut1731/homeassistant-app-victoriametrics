#!/usr/bin/env bash
# Usage: bump-version.sh <app version> <VictoriaMetrics tag>
set -euo pipefail

app_version="$1"
vm_version="$2"
cd "$(dirname "$0")/../../victoria-metrics"

sed -i "s/^version: .*/version: \"${app_version}\"/" config.yaml
sed -i "s/^ARG VERSION=.*/ARG VERSION=${vm_version}/" Dockerfile

{
    printf '## %s\n\n' "${app_version}"
    printf -- '- Includes VictoriaMetrics %s\n' "${vm_version#v}"
    printf '  See the full changelog: https://docs.victoriametrics.com/victoriametrics/changelog/#%s\n\n' "${vm_version//./}"
    cat CHANGELOG.md
} > CHANGELOG.new
mv CHANGELOG.new CHANGELOG.md

grep -qx "version: \"${app_version}\"" config.yaml
grep -qx "ARG VERSION=${vm_version}" Dockerfile
