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
# Build the Linux package in a container with the oldest Ubuntu that the download supports
# (tool/linux-build.Dockerfile), so that it also starts on systems older than this one.
#
# The container runs `tool/package_app.py linux --require-old-libraries` as the current user, with this
# checkout, this machine's Flutter SDK and the pub cache mounted at their own paths. It has a build
# directory and a .dart_tool of its own: CMake remembers the compiler of an earlier build, and Flutter
# skips the steps that .dart_tool lists as done.
#
# Environment:
#   ARTALIZED_CONTAINER_TOOL   docker or podman; default: the first one that is installed
#   ATLAS_LINUX_BUILD_IMAGE    an image to use instead of building tool/linux-build.Dockerfile
#
# Usage:
#   tool/build-linux-package.sh
#   tool/build-linux-package.sh --check-tool

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "${SCRIPT_DIR}")"
IMAGE="${ATLAS_LINUX_BUILD_IMAGE:-}"

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

container_tool() {
    local tool
    for tool in ${ARTALIZED_CONTAINER_TOOL:-docker podman}; do
        if command -v "${tool}" >/dev/null 2>&1; then
            echo "${tool}"
            return
        fi
    done
    fail "the Linux package is built in a container: install docker or podman"
}

flutter_root() {
    local flutter
    flutter="$(command -v flutter)" || fail "flutter is not on PATH"
    dirname "$(dirname "$(readlink -f "${flutter}")")"
}

main() {
    local tool sdk pub_cache scratch user_options
    tool="$(container_tool)"
    if [ "${1:-}" = "--check-tool" ]; then
        "${tool}" info >/dev/null 2>&1 || fail "${tool} is installed but does not answer; start it, or allow this user to use it"
        return
    fi
    sdk="$(flutter_root)"
    pub_cache="${PUB_CACHE:-${HOME}/.pub-cache}"
    scratch="${REPO_ROOT}/.temp/linux-package-build"
    if [ -z "${IMAGE}" ]; then
        IMAGE="branch-atlas-linux-build"
        echo "Preparing the build container (tool/linux-build.Dockerfile)..."
        "${tool}" build --quiet --tag "${IMAGE}" - <"${SCRIPT_DIR}/linux-build.Dockerfile" >/dev/null
    fi
    rm -rf "${scratch}"
    mkdir -p "${scratch}/build" "${scratch}/dart_tool" "${REPO_ROOT}/app/build" "${REPO_ROOT}/app/.dart_tool" "${pub_cache}"
    # Files that the build writes must belong to this user. Rootless podman needs its own way for that.
    user_options=(--user "$(id -u):$(id -g)")
    [ "${tool}" != "podman" ] || user_options+=(--userns=keep-id)
    "${tool}" run --rm "${user_options[@]}" \
        --volume "${REPO_ROOT}:${REPO_ROOT}" \
        --volume "${scratch}/build:${REPO_ROOT}/app/build" \
        --volume "${scratch}/dart_tool:${REPO_ROOT}/app/.dart_tool" \
        --volume "${sdk}:${sdk}" \
        --volume "${pub_cache}:${pub_cache}" \
        --workdir "${REPO_ROOT}" \
        --env HOME=/tmp \
        --env "PUB_CACHE=${pub_cache}" \
        --env "PATH=${sdk}/bin:/usr/local/bin:/usr/bin:/bin" \
        --env GIT_CONFIG_COUNT=1 --env GIT_CONFIG_KEY_0=safe.directory --env "GIT_CONFIG_VALUE_0=*" \
        "${IMAGE}" \
        python3 tool/package_app.py linux --require-old-libraries
}

main "$@"
