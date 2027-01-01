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

"""Handler for the `config` capability.

Returns the topology configuration the client renders with: the repository
label, the root trunk, the merge-strategy labels, the declarative branch-type
table and the type an unmatched branch falls back to. The type table is the
pack's own, served verbatim, so the rules the client renders are the rules the
write path resolves against.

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


def main() -> int:
    try:
        configuration = branch_ops.load_configuration(Path.cwd())
        result = branch_ops.build_config(configuration)
    except (OSError, ValueError) as error:
        print(f"config: {error}", file=sys.stderr)
        return 1
    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    sys.exit(main())
