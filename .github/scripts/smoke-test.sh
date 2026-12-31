#!/usr/bin/env bash
# Usage: smoke-test.sh <image> <VictoriaMetrics tag>
# Starts the app the way Home Assistant does, migrates an old /share database,
# writes and reads data, runs the Home Assistant backup hook and restores it.
set -euo pipefail

image="$1"
vm_version="$2"
engine="${CONTAINER_ENGINE:-docker}"
name="vm-smoke-$$"
work="$(mktemp -d)"

cleanup() {
    status=$?
    if [ "${status}" -ne 0 ]; then
        "${engine}" logs "${name}" 2>&1 | tail -50 || true
    fi
    "${engine}" rm -f "${name}" "${name}-seed" > /dev/null 2>&1 || true
    "${engine}" volume rm -f "${name}-data" "${name}-share" > /dev/null 2>&1 || true
    [ -z "${stub_pid:-}" ] || kill "${stub_pid}" 2> /dev/null || true
    rm -rf "${work}"
    exit "${status}"
}
trap cleanup EXIT

in_app() { "${engine}" exec "${name}" "$@"; }
retry() {
    for _ in $(seq 60); do
        if "$@" > /dev/null 2>&1; then return 0; fi
        sleep 1
    done
    echo "Timed out: $*" >&2
    return 1
}
has_sample() {
    local result
    result="$(in_app curl -fsS "http://127.0.0.1:$1/api/v1/export?match[]=$2")"
    [[ "${result}" == *'"values":[42]'* ]]
}

# Stand-in for the Supervisor API, which the app reads its options from.
cat > "${work}/stub.py" <<'PY'
import http.server, json, sys

OPTIONS = {"retention": "99y", "additionalArguments": "-dedup.minScrapeInterval=1ms",
           "enableHTTPAuth": False, "enablePrometheusScrape": False, "backupToShare": False}

class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = json.dumps({"result": "ok", "data": OPTIONS}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *args):
        pass

server = http.server.HTTPServer(("0.0.0.0", 0), Handler)
with open(sys.argv[1], "w") as f:
    f.write(str(server.server_port))
server.serve_forever()
PY
python3 "${work}/stub.py" "${work}/port" &
stub_pid=$!
retry test -s "${work}/port"

echo "Create an old-style database in /share"
"${engine}" run -d --name "${name}-seed" -v "${name}-share:/share" --entrypoint /victoria-metrics-prod \
    "${image}" -storageDataPath=/share/victoria-metrics-data -retentionPeriod=99y > /dev/null
retry "${engine}" exec "${name}-seed" curl -fsS http://127.0.0.1:8428/health
"${engine}" exec "${name}-seed" curl -fsS -d 'legacy value=42' http://127.0.0.1:8428/write
"${engine}" stop -t 30 "${name}-seed" > /dev/null

echo "Start the app"
"${engine}" run -d --name "${name}" --add-host "supervisor:host-gateway" \
    -e "SUPERVISOR_API=http://supervisor:$(cat "${work}/port")" -e SUPERVISOR_TOKEN=test \
    -v "${name}-data:/data" -v "${name}-share:/share" "${image}" > /dev/null
retry in_app curl -fsS http://127.0.0.1:8428/health

echo "Check the version"
in_app curl -fsS http://127.0.0.1:8428/metrics | grep -F "short_version=\"${vm_version}\""

echo "Write and read data"
in_app curl -fsS -d 'smoke value=42' http://127.0.0.1:8428/write
retry has_sample 8428 smoke_value
retry has_sample 8428 legacy_value

echo "Back up and restore"
in_app /start-victoria-metrics backup
in_app vmrestore -src=fs:///data/victoria-metrics-backup/current -storageDataPath=/tmp/restored
"${engine}" exec -d "${name}" /victoria-metrics-prod -storageDataPath=/tmp/restored \
    -retentionPeriod=99y -httpListenAddr=127.0.0.1:18428
retry has_sample 18428 smoke_value
retry has_sample 18428 legacy_value

echo "All checks passed"
