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

"""Handler for the `branch-graph` and `branch-graph-live` capabilities.

One handler serves both, which is the point: a `query` and a `subscribe` differ
in when the platform calls a handler, never in what the handler does. The
subscription's initial snapshot and each of its git-ref-driven updates are the
same call `pack.query` makes, which is what makes every frame a full result with
no incremental delta.

The handler contract: request parameters arrive as a JSON object on stdin, the
result is a JSON document on stdout, diagnostics go to stderr, and a non-zero
exit means the capability could not be served. The process runs with the
workspace root as its working directory.
"""

import json
import sys
from pathlib import Path

# Resolved from the pack's own scripts directory, which Python puts on the path
# as the directory of the spawned script.
import branch_ops


def main() -> int:
    workspace_root = Path.cwd()
    try:
        configuration = branch_ops.load_configuration(workspace_root)
        source = branch_ops.GitSource(
            branch_ops.repository_path_for(workspace_root, configuration)
        )
        result = branch_ops.build_graph(source, configuration)
    except (branch_ops.GitError, OSError, ValueError) as error:
        print(f"branch-graph: {error}", file=sys.stderr)
        return 1
    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    sys.exit(main())
