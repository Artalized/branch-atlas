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

"""Unit tests for the sandbox-equivalence driver script.

The driver is exercised with stand-ins for the two programs it calls, so the
behaviour under test is the driver's own bookkeeping rather than a live run.
"""

import shutil
import stat
import subprocess
from pathlib import Path

import pytest

DRIVER = Path(__file__).resolve().parent.parent / "verify-sandbox-equivalence.sh"

STALE_LOG_TEXT = "bwrap: setting up uid map: Permission denied\n"

STUB_HARNESS = """#!/usr/bin/env bash
# Stands in for verify-real-server.sh. Fails before any server is started, so
# it never writes the --keep-server-log destination -- the situation that used
# to leave a previous invocation's log in place.
echo "PASS  TC-000 stub: the stub harness ran"
exit 1
"""

STUB_COMPARATOR = """#!/usr/bin/env python3
import sys

for index, argument in enumerate(sys.argv):
    if argument == "--enforced-log":
        sys.stdout.write(open(sys.argv[index + 1]).read())
sys.exit(0)
"""


def _write_executable(path: Path, text: str) -> None:
    path.write_text(text)
    path.chmod(path.stat().st_mode | stat.S_IXUSR)


@pytest.fixture
def driver_root(tmp_path: Path) -> Path:
    """A directory holding the real driver beside stubs for the tools it calls."""
    root = tmp_path / "tool"
    root.mkdir()
    shutil.copy(DRIVER, root / DRIVER.name)
    _write_executable(root / "verify-real-server.sh", STUB_HARNESS)
    _write_executable(root / "compare_sandbox_runs.py", STUB_COMPARATOR)
    return root


def test_driver_truncates_a_stale_server_log_before_running(driver_root: Path, tmp_path: Path):
    log_dir = tmp_path / "logs"
    log_dir.mkdir()
    (log_dir / "enforced.server.log").write_text(STALE_LOG_TEXT)
    (log_dir / "disabled.server.log").write_text(STALE_LOG_TEXT)

    completed = subprocess.run(
        [str(driver_root / DRIVER.name), "--log-dir", str(log_dir)],
        capture_output=True,
        text=True,
        check=False,
    )

    assert (log_dir / "enforced.server.log").read_text() == ""
    assert (log_dir / "disabled.server.log").read_text() == ""
    assert "Permission denied" not in completed.stdout


def test_driver_creates_empty_server_logs_when_none_exist(driver_root: Path, tmp_path: Path):
    log_dir = tmp_path / "fresh-logs"

    subprocess.run(
        [str(driver_root / DRIVER.name), "--log-dir", str(log_dir)],
        capture_output=True,
        text=True,
        check=False,
    )

    assert (log_dir / "enforced.server.log").read_text() == ""
    assert (log_dir / "disabled.server.log").read_text() == ""
