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
# Start the app of a Linux package on a display of its own, and fail unless it opens its window and
# stays open. No server and no keyring is there, as on a computer where nothing is set up yet.
#
# Needs Xvfb and xwininfo (x11-utils). No window opens on the screen of the user.
#
# Usage:
#   tool/verify-linux-package.sh <package.tar.gz>

set -euo pipefail

PACKAGE="$(readlink -f "${1:?name the package}")"
WINDOW_SECONDS=45
STAY_SECONDS=5

scratch="$(mktemp -d)"
display_pid=""
app_pid=""

cleanup() {
    for pid in "${app_pid}" "${display_pid}"; do
        [ -z "${pid}" ] || kill "${pid}" 2>/dev/null || true
    done
    rm -rf "${scratch}"
}
trap cleanup EXIT

fail() {
    echo "FAIL: $*" >&2
    [ ! -s "${scratch}/app.log" ] || tail -n 20 "${scratch}/app.log" >&2
    exit 1
}

for program in Xvfb xwininfo; do
    command -v "${program}" >/dev/null || fail "${program} is not installed"
done

tar -xzf "${PACKAGE}" -C "${scratch}"
app="$(echo "${scratch}"/branch_atlas-*/app/branch_atlas)"
[ -x "${app}" ] || fail "the package holds no app"

mkfifo "${scratch}/display"
Xvfb -displayfd 3 -screen 0 1280x800x24 -nolisten tcp 3<>"${scratch}/display" 2>/dev/null &
display_pid=$!
read -r -t 20 number <"${scratch}/display" || fail "Xvfb did not start"

mkdir "${scratch}/home"
# A Wayland desktop would get the window otherwise, whatever DISPLAY says.
env -u WAYLAND_DISPLAY -u DBUS_SESSION_BUS_ADDRESS HOME="${scratch}/home" XDG_CONFIG_HOME="${scratch}/home/.config" \
    XDG_DATA_HOME="${scratch}/home/.local/share" XDG_RUNTIME_DIR="${scratch}/home" \
    DISPLAY=":${number}" GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1 "${app}" >"${scratch}/app.log" 2>&1 &
app_pid=$!

for _ in $(seq "${WINDOW_SECONDS}"); do
    kill -0 "${app_pid}" 2>/dev/null || fail "the app stopped before it opened a window"
    if DISPLAY=":${number}" xwininfo -root -tree 2>/dev/null | grep -qi "branch.atlas"; then
        sleep "${STAY_SECONDS}"
        kill -0 "${app_pid}" 2>/dev/null || fail "the app stopped right after it opened its window"
        echo "The app of $(basename "${PACKAGE}") starts."
        exit 0
    fi
    sleep 1
done
fail "the app opened no window within ${WINDOW_SECONDS} seconds"
