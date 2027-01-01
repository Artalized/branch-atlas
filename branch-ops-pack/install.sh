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
# Make an Artalized workspace use this checkout of the branch-ops pack.
#
# Declares the pack as a referenced pack in the workspace's dependencies.json:
# the platform reads it in place from this checkout, so nothing is copied and an
# edit here takes effect on the next run.
#
# Usage:
#   branch-ops-pack/install.sh --workspace <path>
#   branch-ops-pack/install.sh --config-root <path>
#
# --workspace is a project that keeps its configuration in <path>/.artalized.
# --config-root is the configuration directory itself, for a project registered
# with `artalized project add` (print it with `artalized project root`).

set -euo pipefail

pack_root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repository_url="https://github.com/Artalized/branch-atlas.git"
config_root=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --workspace) config_root="$2/.artalized"; shift 2 ;;
        --config-root) config_root="$2"; shift 2 ;;
        --help | -h)
            sed -n '4,18p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
done

if [[ -z "$config_root" ]]; then
    echo "ERROR: --workspace or --config-root is required" >&2
    exit 2
fi
if [[ ! -d "$config_root" ]]; then
    echo "ERROR: no Artalized configuration at '$config_root'; register or deploy the project first" >&2
    exit 2
fi

python3 - "$config_root/dependencies.json" "$pack_root" "$repository_url" \
    "$(git -C "$pack_root" rev-parse HEAD)" <<'PY'
import json
import sys
from pathlib import Path

target, pack_root, repository_url, commit = sys.argv[1:]
path = Path(target)
name = json.loads((Path(pack_root) / "manifest.json").read_text())["name"]
document = json.loads(path.read_text()) if path.is_file() else {}
others = [
    entry
    for entry in document.get("packs", [])
    if (entry if isinstance(entry, str) else entry["name"]) != name
]
entry = {"name": name, "git": repository_url, "ref": commit, "checkout": pack_root}
document["packs"] = [*others, entry]
path.write_text(json.dumps(document, indent=2) + "\n")
print(f"Declared {name} in {path}")
print(f"Register its pipelines with: artalized pack register --project <project-id> --pack {name}")
PY
