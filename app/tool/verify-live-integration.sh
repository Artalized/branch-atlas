#!/usr/bin/env bash
# Copyright 2026 Dennis Logghe
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
# Opt-in integration run of the packaged app against a real Artalized endpoint
# serving the installed Branch-Ops pack, on web and on Android.
#
# The hermetic conformance suite (app/tool/verify-transport-parity.sh) proves
# the fake and the real transport agree inside a test VM or a headless page.
# This run is the part that cannot be faked: the real app, on a real browser or
# device, using that platform's own WebSocket. It completes one read path (the
# branch graph rendered from the live snapshot) and one write path (an action
# dispatched as a supervised pipeline and reconciled from run status).
#
# Usage:
#   app/tool/verify-live-integration.sh --target web|android \
#     --url <ws endpoint> --credential <token> --project-id <id> \
#     [--branch <branch id or name>]
#
# Requirements
#   web:
#     * Chrome, and a `chromedriver` matching its major version on the PATH.
#     * chromedriver running on port 4444: `chromedriver --port=4444`
#       (this script starts one if the port is free and stops it afterwards).
#     * The browser is launched with web security relaxed, because the server
#       serves no CORS headers on the pre-authentication discovery GET; see the
#       comment on the web branch below.
#   android:
#     * A connected device or a running emulator (`adb devices` lists exactly
#       one), with the Android SDK on the PATH.
#     * Reachability. A loopback endpoint on the developer host is NOT reachable
#       from a device as written: the policy in endpoint_policy.dart admits
#       plaintext ws:// only against loopback, and 10.0.2.2 (the emulator's
#       alias for the host) is a remote host to that policy, so it is refused.
#       The supported route is `adb reverse`, which makes the host's port appear
#       on the device's own loopback and therefore satisfies the same policy on
#       both targets. This script sets that up automatically for a loopback URL.
#
# Example (against the local reference server from tool/verify-real-server.sh):
#   app/tool/verify-live-integration.sh --target android \
#     --url ws://127.0.0.1:8971 --credential "$TOKEN" --project-id "$PROJECT"

set -euo pipefail

app_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
target=""
url=""
credential=""
project_id=""
branch=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --target) target="$2"; shift 2 ;;
        --url) url="$2"; shift 2 ;;
        --credential) credential="$2"; shift 2 ;;
        --project-id) project_id="$2"; shift 2 ;;
        --branch) branch="$2"; shift 2 ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
done

if [[ -z "$target" || -z "$url" || -z "$credential" || -z "$project_id" ]]; then
    echo "ERROR: --target, --url, --credential and --project-id are required" >&2
    exit 2
fi

cd "$app_root"

defines=(
    "--dart-define=ATLAS_BACKEND=live"
    "--dart-define=ATLAS_SERVER_URL=$url"
    "--dart-define=ATLAS_CREDENTIAL=$credential"
    "--dart-define=ATLAS_PROJECT_ID=$project_id"
)
if [[ -n "$branch" ]]; then
    defines+=("--dart-define=ATLAS_BRANCH=$branch")
fi

endpoint_port="$(printf '%s' "$url" | sed -n 's|.*:\([0-9][0-9]*\).*|\1|p')"
endpoint_host="$(printf '%s' "$url" | sed -n 's|^[a-z]*://\([^:/]*\).*|\1|p')"

driver_pid=""
reverse_port=""
cleanup() {
    if [[ -n "$driver_pid" ]] && kill -0 "$driver_pid" 2> /dev/null; then
        kill "$driver_pid" 2> /dev/null || true
        wait "$driver_pid" 2> /dev/null || true
    fi
    if [[ -n "$reverse_port" ]]; then
        adb reverse --remove "tcp:$reverse_port" 2> /dev/null || true
    fi
}
trap cleanup EXIT

case "$target" in
    web)
        if ! command -v chromedriver > /dev/null; then
            echo "ERROR: chromedriver is not on the PATH; install one matching Chrome's major version" >&2
            exit 2
        fi
        if ! curl -sf http://127.0.0.1:4444/status > /dev/null 2>&1; then
            chromedriver --port=4444 > /dev/null 2>&1 &
            driver_pid="$!"
            for _ in $(seq 1 30); do
                curl -sf http://127.0.0.1:4444/status > /dev/null 2>&1 && break
                sleep 0.2
            done
        fi
        # The page is served from an ephemeral localhost port, so the endpoint
        # is a different origin to the browser. The WebSocket itself — the thing
        # under test — is exempt from the same-origin policy, but the
        # pre-authentication discovery `GET /api` in front of it is not, and the
        # Artalized server sends no `Access-Control-Allow-Origin`, so the browser
        # refuses that fetch before the socket is ever opened. Relaxing web
        # security for this run isolates that to the one HTTP request; it changes
        # nothing about the socket the run exists to exercise.
        browser_profile="$(mktemp -d)"
        flutter drive \
            --driver=test_driver/integration_test.dart \
            --target=integration_test/live_transport_test.dart \
            -d web-server \
            --browser-name=chrome \
            --headless \
            --web-browser-flag=--disable-web-security \
            --web-browser-flag="--user-data-dir=$browser_profile" \
            "${defines[@]}"
        rm -rf "$browser_profile"
        ;;
    android)
        device_count="$(adb devices | awk 'NR>1 && $2=="device"' | wc -l)"
        if [[ "$device_count" -ne 1 ]]; then
            echo "ERROR: expected exactly one connected Android device or emulator, found $device_count" >&2
            exit 2
        fi
        # A device's loopback is its own, so the host's endpoint has to be
        # projected onto it. `adb reverse` does exactly that, and keeps the
        # endpoint loopback from the client's point of view — which is what the
        # TLS policy requires for a plaintext ws:// endpoint.
        case "$endpoint_host" in
            127.0.0.1 | localhost | ::1)
                if [[ -z "$endpoint_port" ]]; then
                    echo "ERROR: a loopback endpoint must name its port so it can be reversed" >&2
                    exit 2
                fi
                adb reverse "tcp:$endpoint_port" "tcp:$endpoint_port" > /dev/null
                reverse_port="$endpoint_port"
                ;;
        esac
        flutter test integration_test/live_transport_test.dart "${defines[@]}"
        ;;
    *)
        echo "ERROR: --target must be web or android" >&2
        exit 2
        ;;
esac

echo "live integration run completed on $target"
