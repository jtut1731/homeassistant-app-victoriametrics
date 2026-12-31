#!/usr/bin/env bash
# Usage: next-version.sh <latest VictoriaMetrics tag> <force: true|false>
# Prints release, vm_version and app_version as key=value lines.
set -euo pipefail

latest="$1"
force="$2"
app_dir="$(dirname "$0")/../../victoria-metrics"
current="$(sed -n 's/^ARG VERSION=//p' "${app_dir}/Dockerfile")"
app_version="$(sed -n 's/^version: "\(.*\)"$/\1/p' "${app_dir}/config.yaml")"

for version in "${latest}" "${current}"; do
    if ! [[ "${version}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        echo "Unexpected VictoriaMetrics version: '${version}'" >&2
        exit 1
    fi
done

newest="$(printf '%s\n' "${latest}" "${current}" | sort -V | tail -1)"
if [ "${newest}" != "${current}" ]; then
    # App versions match the VictoriaMetrics version they contain.
    release=true
    app_version="${newest#v}"
elif [ "${force}" = "true" ]; then
    # Packaging release: 1.2.3, 1.2.3.1, 1.2.3.2. Don't use 1.2.3-1. Home
    # Assistant treats that as older than 1.2.3 and wouldn't offer the update.
    release=true
    base="${current#v}"
    case "${app_version}" in
        "${base}") app_version="${base}.1" ;;
        "${base}".*) app_version="${base}.$((${app_version##*.} + 1))" ;;
        *) app_version="${base}" ;;
    esac
else
    release=false
fi

echo "release=${release}"
echo "vm_version=${newest}"
echo "app_version=${app_version}"
