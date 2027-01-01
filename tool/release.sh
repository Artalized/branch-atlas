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
# Build a release of the Linux package and publish it in the downloads folder of artalized.com.
#
# In order, the script:
#   1. refuses a tag that is not vX.Y.Z or differs from app/pubspec.yaml, a changelog without that
#      version, uncommitted changes, a tag that exists and a missing place to go;
#   2. runs every check (tool/check.sh);
#   3. builds the package in a container with the oldest supported Ubuntu, and starts its app;
#   4. stages the upload in dist/release/vX.Y.Z/, exactly as it will be on the host;
#   5. uploads the folder of the version, and latest.json last, so that the website never points at a
#      package that is still arriving. Then it downloads all of it again and compares the checksum;
#   6. creates the local tag vX.Y.Z.
#
# --dry-run stops after step 4. It contacts nobody and makes no tag.
#
# Environment (the maintainer's own file, .artalized/private/release.conf, has defaults):
#   ARTALIZED_DEPLOY_HOST, ARTALIZED_DEPLOY_USER   the SSH login of the web host
#   ATLAS_DEPLOY_ROOT                              the downloads folder on it
#   ATLAS_DOWNLOADS_BASE_URL                       the address of that folder
#
# Usage:
#   tool/release.sh [--dry-run] vX.Y.Z

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "${SCRIPT_DIR}")"
SETTINGS="${REPO_ROOT}/.artalized/private/release.conf"
DRY_RUN=0
TAG=""

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

parse_args() {
    local argument
    for argument in "$@"; do
        case "${argument}" in
            --dry-run) DRY_RUN=1 ;;
            v[0-9]*) TAG="${argument}" ;;
            *) fail "unknown argument ${argument}; usage: tool/release.sh [--dry-run] vX.Y.Z" ;;
        esac
    done
    [[ "${TAG}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "name the release as vX.Y.Z"
}

check_repository() {
    [ "${TAG}" = "v${BUILD%%+*}" ] || fail "${TAG} is not the version of app/pubspec.yaml, ${BUILD}"
    grep -q "^## ${TAG#v}\$" CHANGELOG.md || fail "CHANGELOG.md has no section ${TAG#v}"
    [ "${DRY_RUN}" -eq 0 ] || return 0
    [ -z "$(git status --porcelain --untracked-files=no)" ] || fail "commit the changes first"
    ! git rev-parse -q --verify "refs/tags/${TAG}" >/dev/null || fail "tag ${TAG} exists; raise the version"
    [ -n "${ARTALIZED_DEPLOY_HOST:-}" ] && [ -n "${ARTALIZED_DEPLOY_USER:-}" ] && [ -n "${ATLAS_DEPLOY_ROOT:-}" ] \
        || fail "set ARTALIZED_DEPLOY_HOST, ARTALIZED_DEPLOY_USER and ATLAS_DEPLOY_ROOT"
}

# The folder lists its versions, for everyone who needs an older one. Its rewrite rules replace those
# of the folders above it, so that no rule of the website redirects a download.
write_htaccess() {
    cat >"$1" <<'HTACCESS'
Options +Indexes
IndexOptions FancyIndexing HTMLTable NameWidth=* VersionSort SuppressDescription
IndexOrderDefault Descending Name
IndexIgnore .htaccess latest.json *.new ..

<IfModule mod_rewrite.c>
    RewriteEngine On
    RewriteCond %{HTTPS} !=on
    RewriteRule ^ https://%{HTTP_HOST}%{REQUEST_URI} [R=301,L]
</IfModule>
HTACCESS
}

stage() {
    rm -rf "${STAGE}"
    mkdir -p "${STAGE}/${TAG}"
    cp "${PACKAGE}" "${STAGE}/${TAG}/"
    python3 tool/release_manifest.py --package "${PACKAGE}" --tag "${TAG}" --stage "${STAGE}" --base-url "${BASE_URL}"
    write_htaccess "${STAGE}/.htaccess"
}

upload() {
    local remote="${ARTALIZED_DEPLOY_USER}@${ARTALIZED_DEPLOY_HOST}" root="${ATLAS_DEPLOY_ROOT}" remote_shell
    # The host drops a login that follows quickly on another one, so every step shares one connection.
    local options=(-o BatchMode=yes -o StrictHostKeyChecking=yes -o ControlMaster=auto
        -o "ControlPath=${HOME}/.ssh/atlas-release-%C" -o ControlPersist=60)
    remote_shell="ssh $(printf '%q ' "${options[@]}")"
    ! ssh "${options[@]}" "${remote}" "test -e '${root}/${TAG}'" || fail "${root}/${TAG} exists on the host"
    ssh "${options[@]}" "${remote}" "mkdir -p '${root}/${TAG}'"
    rsync -a --checksum -e "${remote_shell}" "${STAGE}/${TAG}/" "${remote}:${root}/${TAG}/"
    rsync -a -e "${remote_shell}" "${STAGE}/.htaccess" "${remote}:${root}/.htaccess"
    rsync -a -e "${remote_shell}" "${STAGE}/latest.json" "${remote}:${root}/latest.json.new"
    ssh "${options[@]}" "${remote}" "mv '${root}/latest.json.new' '${root}/latest.json'"
}

verify_published() {
    local check="${REPO_ROOT}/dist/release/published" name
    name="$(basename "${PACKAGE}")"
    rm -rf "${check}"
    mkdir -p "${check}"
    curl -fsS "${BASE_URL}/latest.json" | cmp - "${STAGE}/latest.json" || fail "the published latest.json differs"
    curl -fsS "${BASE_URL}/${TAG}/SHA256SUMS" -o "${check}/SHA256SUMS"
    curl -fsS "${BASE_URL}/${TAG}/${name//+/%2B}" -o "${check}/${name}"
    (cd "${check}" && sha256sum --check --quiet SHA256SUMS) || fail "the published package differs"
}

main() {
    parse_args "$@"
    cd "${REPO_ROOT}"
    # shellcheck source=/dev/null
    [ ! -f "${SETTINGS}" ] || source "${SETTINGS}"
    BASE_URL="${ATLAS_DOWNLOADS_BASE_URL:-https://artalized.com/downloads/branch-atlas}"
    BUILD="$(sed -n 's/^version:[[:space:]]*\([^[:space:]]*\).*/\1/p' app/pubspec.yaml)"
    PACKAGE="${REPO_ROOT}/dist/${BUILD}/branch_atlas-${BUILD}-linux-x64.tar.gz"
    STAGE="${REPO_ROOT}/dist/release/${TAG}"

    check_repository
    tool/build-linux-package.sh --check-tool
    tool/check.sh
    rm -f "${PACKAGE}"
    tool/build-linux-package.sh
    tool/verify-linux-package.sh "${PACKAGE}"
    stage
    if [ "${DRY_RUN}" -eq 1 ]; then
        echo "Dry run: nothing uploaded and no tag made. The upload would be ${STAGE}."
        return
    fi
    upload
    verify_published
    git tag -a "${TAG}" -m "Branch Atlas ${TAG}"
    echo "Published ${BASE_URL}/${TAG}/ and created the local tag ${TAG}."
}

main "$@"
