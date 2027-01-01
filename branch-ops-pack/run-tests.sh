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
# Run the branch-ops pack's own test suite.
#
# The pack is Python and its tests build a real git repository, so they run
# outside the client's hermetic `flutter test` suite -- which stays bound to
# FakeArtalizedSocket -- and need no Artalized checkout and no server.
#
# Usage:
#   branch-ops-pack/run-tests.sh [pytest arguments...]

set -euo pipefail

pack_root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# The handlers import the adapter as a sibling module, exactly as they do when
# the platform spawns them from the deployed scripts directory.
export PYTHONPATH="$pack_root/scripts:$pack_root/tests${PYTHONPATH:+:$PYTHONPATH}"

exec uv run --quiet --with pytest --with pyyaml python -m pytest "$pack_root/tests" "$@"
