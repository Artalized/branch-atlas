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
# Run every check: by hand, and from tool/release.sh. GitHub runs the same ones
# (.github/workflows/ci.yml). It needs Flutter, uv, git and bubblewrap.
#
# Usage:
#   tool/check.sh

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${REPO_ROOT}"

python3 tool/git_ops.py check
python3 tool/house_style.py check
launcher/run-tests.sh -q
tool/run-tests.sh -q
branch-ops-pack/run-tests.sh -q
cd app
flutter pub get
flutter analyze --no-fatal-infos
flutter test
