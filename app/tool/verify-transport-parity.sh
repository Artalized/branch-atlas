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
# Run the transport-parity checks the way CI and a developer both should:
# the shared conformance suite on the VM and on the web test platform, the
# seam guard, and a web compile of the library.
#
# The two suite runs are the point. The VM run covers the fake peer and the
# real WebSocketChannelTransport over loopback; the web run covers the fake
# peer inside a browser, where no in-process server can be bound. Together they
# show the expectations hold on both targets and that only the peer is
# platform-bound.
#
# Usage:
#   app/tool/verify-transport-parity.sh [--no-build]
#
# Requirements: the Flutter SDK with the web target enabled, and Chrome (the
# `flutter test --platform chrome` runner locates it via CHROME_EXECUTABLE or
# the PATH).

set -euo pipefail

app_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
run_build="yes"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --no-build) run_build="no"; shift ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
done

cd "$app_root"

echo "== seam guard (no platform-bound import above ArtalizedTransport)"
flutter test test/platform_seam_guard_test.dart

echo "== conformance suite on the VM (fake peer + real transport over loopback)"
# --concurrency=1: flutter_tools' test runner silently drops files from a
# directory-glob run at higher concurrency (isolate-teardown race), so the
# default concurrency can report "All tests passed!" while never having
# loaded real_transport_conformance_test.dart or
# endpoint_policy_conformance_test.dart. Pinning concurrency to 1 is the
# confirmed reliable way to load and run all files in the directory.
flutter test --concurrency=1 test/artalized

echo "== conformance suite on the web platform (fake peer, native cases skipped)"
flutter test --platform chrome test/artalized

if [[ "$run_build" == "yes" ]]; then
    echo "== web compile of the library"
    flutter build web --release
fi

echo "transport parity verified"
