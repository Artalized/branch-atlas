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
# Run the verification tooling's own unit tests.
#
# These cover the logic the live harness depends on but that needs no server --
# today, the sandbox-mode transcript comparison. They run outside the client's
# hermetic `flutter test` suite, which stays bound to FakeArtalizedSocket, and
# need no Artalized checkout.
#
# Usage:
#   tool/run-tests.sh [pytest arguments...]

set -euo pipefail

tool_root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# The tests import the comparator as a plain module, exactly as the equivalence
# driver invokes it from this directory.
export PYTHONPATH="$tool_root${PYTHONPATH:+:$PYTHONPATH}"

exec uv run --quiet --with pytest --with pyyaml python -m pytest "$tool_root/tests" "$@"
