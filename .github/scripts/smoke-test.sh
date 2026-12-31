#!/usr/bin/env bash
# Usage: smoke-test.sh <image> <VictoriaMetrics tag>
# Starts the app the way Home Assistant does, migrates an old /share database,
# writes and reads data, then checks backups, restores, the health check and
# how it handles bad settings.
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
    "${engine}" rm -f "${name}" "${name}-seed" "${name}-bad" > /dev/null 2>&1 || true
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

echo "Check the start order"
grep -x "startup: services" "$(dirname "$0")/../../victoria-metrics/config.yaml"

# Stand-in for the Supervisor API, which the app reads its options from.
cat > "${work}/stub.py" <<'PY'
import http.server, json, sys

# Containers whose token is "bad" get an argument VictoriaMetrics rejects.
OPTIONS = {"retention": "99y", "additionalArguments": "-dedup.minScrapeInterval=1ms",
           "enableHTTPAuth": False, "enablePrometheusScrape": False, "backupToShare": False}

class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        options = dict(OPTIONS)
        if self.headers.get("Authorization") == "Bearer bad":
            options["additionalArguments"] = "-noSuchFlag=1"
        body = json.dumps({"result": "ok", "data": options}).encode()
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

# Run a shell command on the app's data while the app is stopped.
on_data() {
    "${engine}" run --rm -v "${name}-data:/data" --entrypoint /bin/bash "${image}" -ec "$1"
}
healthy() {
    [ "$("${engine}" inspect "${name}" --format '{{.State.Health.Status}}')" = healthy ]
}
stopped_with_error() {
    local state log
    state="$("${engine}" inspect "$1" --format '{{.State.Running}} {{.State.ExitCode}}')"
    log="$("${engine}" logs "$1" 2>&1)"
    [[ "${state}" == false\ [1-9]* && "${log}" == *"$2"* ]]
}
api="http://supervisor:$(cat "${work}/port")"

# Checked at the end. Started now so it runs alongside the other checks.
"${engine}" run -d --name "${name}-bad" --add-host "supervisor:host-gateway" \
    -e "SUPERVISOR_API=${api}" -e SUPERVISOR_TOKEN=bad "${image}" > /dev/null

echo "Create an old-style database in /share"
"${engine}" run -d --name "${name}-seed" -v "${name}-share:/share" --entrypoint /victoria-metrics-prod \
    "${image}" -storageDataPath=/share/victoria-metrics-data -retentionPeriod=99y > /dev/null
retry "${engine}" exec "${name}-seed" curl -fsS http://127.0.0.1:8428/health
"${engine}" exec "${name}-seed" curl -fsS -d 'legacy value=42' http://127.0.0.1:8428/write
"${engine}" stop -t 30 "${name}-seed" > /dev/null

echo "Start the app"
"${engine}" run -d --name "${name}" --add-host "supervisor:host-gateway" \
    -e "SUPERVISOR_API=${api}" -e SUPERVISOR_TOKEN=test \
    -v "${name}-data:/data" -v "${name}-share:/share" "${image}" > /dev/null
retry in_app curl -fsS http://127.0.0.1:8428/health

echo "Check the version"
in_app curl -fsS http://127.0.0.1:8428/metrics | grep -F "short_version=\"${vm_version}\""

echo "Write and read data"
in_app curl -fsS -d 'smoke value=42' http://127.0.0.1:8428/write
retry has_sample 8428 smoke_value
retry has_sample 8428 legacy_value

echo "Check that Home Assistant would see the app as healthy"
retry healthy

echo "Back up"
in_app /start-victoria-metrics backup

echo "Keep the existing database when a backup copy is present"
in_app curl -fsS -d 'later value=42' http://127.0.0.1:8428/write
retry has_sample 8428 later_value
"${engine}" stop -t 30 "${name}" > /dev/null
"${engine}" start "${name}" > /dev/null
retry has_sample 8428 later_value

echo "Restore after a Home Assistant restore, which has no live database"
"${engine}" stop -t 30 "${name}" > /dev/null
on_data 'rm -rf /data/victoria-metrics-data'
"${engine}" start "${name}" > /dev/null
retry has_sample 8428 smoke_value
retry has_sample 8428 legacy_value
if has_sample 8428 later_value; then
    echo "Found data written after the backup, so this was not a restore" >&2
    exit 1
fi

echo "Finish a restore that was interrupted"
"${engine}" stop -t 30 "${name}" > /dev/null
on_data 'rm -rf /data/victoria-metrics-data/data; touch /data/victoria-metrics-data/restore-in-progress'
"${engine}" start "${name}" > /dev/null
retry has_sample 8428 smoke_value

echo "Refuse to start empty when the backup copy is broken"
"${engine}" stop -t 30 "${name}" > /dev/null
on_data 'rm -rf /data/victoria-metrics-data; rm /data/victoria-metrics-backup/current/backup_complete.ignore'
"${engine}" start "${name}" > /dev/null
retry stopped_with_error "${name}" "Could not restore the database"

echo "Stop with an error when VictoriaMetrics rejects a setting"
retry stopped_with_error "${name}-bad" "check the additionalArguments option"

echo "All checks passed"
