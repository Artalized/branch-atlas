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

"""Which Artalized the `branch-atlas` command runs on."""

import os
import subprocess
from pathlib import Path

COMMAND = Path(__file__).resolve().parents[1] / "branch-atlas"


def install_artalized(directory, *, complete=True):
    """Fake an installation whose Python names itself instead of the launcher."""
    directory.mkdir(parents=True)
    for name, body in {
        "artalized": "exit 0",
        "python": f'[ "$1" = -c ] && exit {0 if complete else 1}; echo "{directory}"',
    }.items():
        (directory / name).write_text(f"#!/bin/sh\n{body}\n", encoding="utf-8")
        (directory / name).chmod(0o755)
    return directory


def run_command(*path, venv=None):
    environment = {
        "HOME": os.environ["HOME"],
        "PATH": ":".join([*map(str, path), "/usr/bin", "/bin"]),
        **({"VIRTUAL_ENV": str(venv)} if venv else {}),
    }
    return subprocess.run(
        [str(COMMAND)], env=environment, capture_output=True, text=True, check=False
    )


def test_an_active_virtual_environment_does_not_replace_the_installed_one(tmp_path):
    venv = install_artalized(tmp_path / "venv/bin")
    installed = install_artalized(tmp_path / "tool/bin")
    completed = run_command(venv, installed, venv=tmp_path / "venv")
    assert completed.stdout.strip() == str(installed)


def test_the_one_in_the_virtual_environment_serves_when_it_is_the_only_one(tmp_path):
    venv = install_artalized(tmp_path / "venv/bin")
    completed = run_command(venv, venv=tmp_path / "venv")
    assert completed.stdout.strip() == str(venv)


def test_an_incomplete_one_is_passed_over(tmp_path, home):
    incomplete = install_artalized(tmp_path / "incomplete", complete=False)
    installed = install_artalized(home / ".local/bin")
    assert run_command(incomplete).stdout.strip() == str(installed)


def test_what_is_wrong_is_explained(tmp_path):
    missing = run_command()
    assert missing.returncode == 1
    assert "uv tool install artalized" in missing.stderr
    incomplete = run_command(install_artalized(tmp_path / "bin", complete=False))
    assert incomplete.returncode == 1
    assert "--reinstall" in incomplete.stderr
