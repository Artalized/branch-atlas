#!/usr/bin/env python3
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

"""Handler for the `commits` capability.

Takes `params.branchId` and returns the commits that branch would bring on
integration, with those already reachable from its parent flagged rather than
dropped so the inspector can dim them in place.

The handler contract: request parameters arrive as a JSON object on stdin, the
result is a JSON document on stdout, diagnostics go to stderr, and a non-zero
exit means the capability could not be served.
"""

import json
import sys
from pathlib import Path

# Resolved from the pack's own scripts directory, which Python puts on the path
# as the directory of the spawned script.
import branch_ops


def read_parameters() -> dict:
    """Read the request parameters from stdin, tolerating an empty request."""
    raw = sys.stdin.read().strip()
    if not raw:
        return {}
    parameters = json.loads(raw)
    if not isinstance(parameters, dict):
        raise ValueError("capability parameters must be a JSON object")
    return parameters


def main() -> int:
    try:
        parameters = read_parameters()
    except (json.JSONDecodeError, ValueError) as error:
        print(f"commits: invalid parameters: {error}", file=sys.stderr)
        return 1

    branch_id = parameters.get("branchId")
    if not isinstance(branch_id, str) or not branch_id:
        print("commits: params.branchId is required", file=sys.stderr)
        return 1

    workspace_root = Path.cwd()
    try:
        configuration = branch_ops.load_configuration(workspace_root)
        source = branch_ops.GitSource(
            branch_ops.repository_path_for(workspace_root, configuration)
        )
        result = branch_ops.build_commits(source, configuration, branch_id)
    except (branch_ops.GitError, OSError, ValueError) as error:
        print(f"commits: {error}", file=sys.stderr)
        return 1
    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    sys.exit(main())
