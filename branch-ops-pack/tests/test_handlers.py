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

"""The capability handlers over their real stdin/stdout contract.

Handlers are spawned as subprocesses rather than imported, so the executable
bit, the shebang, the working-directory assumption and the stdout discipline
are all under test alongside the payload.
"""

import json
import subprocess
from pathlib import Path

PACK_ROOT = Path(__file__).resolve().parents[1]


def invoke(handler, workspace, parameters=None):
    """Invoke *handler* the way the platform does and return the completed run."""
    return subprocess.run(
        [str(PACK_ROOT / "scripts" / handler)],
        cwd=str(workspace),
        input=json.dumps(parameters or {}),
        capture_output=True,
        text=True,
        check=False,
    )


def test_branch_graph_handler_returns_the_normalized_graph(workspace):
    completed = invoke("branch-graph.py", workspace)
    assert completed.returncode == 0, completed.stderr
    result = json.loads(completed.stdout)
    assert {entry["id"] for entry in result["branches"]} == {
        "master",
        "develop",
        "milestone/v2-auth",
        "task/login-form",
        "release/1.5",
    }


def test_branch_graph_handler_serves_snapshot_and_update_identically(workspace):
    snapshot = json.loads(invoke("branch-graph.py", workspace).stdout)
    update = json.loads(invoke("branch-graph.py", workspace).stdout)
    assert snapshot == update
    assert set(snapshot) == {"branches"}


def test_branch_graph_handler_ignores_parameters_it_is_never_given(workspace):
    # The subscribe capability is parameterless and the platform refuses a
    # non-empty params before the handler runs; the query capability declares
    # none either, so an empty request is the only shape the handler sees.
    completed = invoke("branch-graph.py", workspace, {})
    assert completed.returncode == 0
    assert json.loads(completed.stdout)["branches"]


def test_commits_handler_requires_a_branch_id(workspace):
    completed = invoke("commits.py", workspace, {})
    assert completed.returncode == 1
    assert "branchId" in completed.stderr
    assert completed.stdout == ""


def test_commits_handler_returns_the_branch_payload(workspace):
    completed = invoke("commits.py", workspace, {"branchId": "task/login-form"})
    assert completed.returncode == 0, completed.stderr
    result = json.loads(completed.stdout)
    assert result["branchId"] == "task/login-form"
    assert result["commits"]


def test_config_handler_returns_the_topology_configuration(workspace):
    completed = invoke("config.py", workspace)
    assert completed.returncode == 0, completed.stderr
    result = json.loads(completed.stdout)
    assert set(result) == {
        "repoLabel",
        "root",
        "strategyLabels",
        "types",
        "fallbackType",
    }
    assert result["types"]
    assert result["fallbackType"] in [entry["id"] for entry in result["types"]]


def test_handlers_fail_loudly_outside_a_repository(tmp_path):
    completed = invoke("branch-graph.py", tmp_path)
    assert completed.returncode == 1
    assert completed.stdout == ""
    assert completed.stderr.strip()
