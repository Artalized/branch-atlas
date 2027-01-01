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

"""Keep one copy of the package in the home folder.

The archive can be run from where it was unpacked. That copies it here first,
because Artalized reads the pack from the package at every run, and a folder in
Downloads does not last. Running a newer archive replaces the copy.
"""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

DESKTOP_ENTRY = """\
[Desktop Entry]
Type=Application
Name=Branch Atlas
Comment=Git branch overview and integration control
Exec="{command}"
Icon={icon}
Terminal=false
Categories=Development;
StartupWMClass=com.artalized.branch_atlas
"""


def data_home() -> Path:
    return Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share")


def install(package: Path) -> Path:
    """Install *package* when it is an unpacked archive; return where to run it."""
    target = data_home() / "branch-atlas"
    is_checkout = not (package / "VERSION").is_file()
    if is_checkout or package == target.resolve():
        return package
    target.parent.mkdir(parents=True, exist_ok=True)
    fresh = target.with_name(f".branch-atlas.new.{os.getpid()}")
    old = target.with_name(f".branch-atlas.old.{os.getpid()}")
    shutil.copytree(package, fresh, symlinks=True)
    commit_pack(fresh / "branch-ops-pack")
    if target.exists():
        os.rename(target, old)
    os.rename(fresh, target)
    shutil.rmtree(old, ignore_errors=True)
    add_command(target)
    add_menu_entry(target)
    print(f"Installed Branch Atlas {(target / 'VERSION').read_text().strip()}. "
          "From now on, start it with: branch-atlas")
    return target.resolve()


def commit_pack(pack: Path) -> None:
    """Make the pack a git checkout, which is what Artalized reads a pack from.

    The fixed author and date give the same content the same commit, so that
    installing the same version again changes nothing for Artalized.
    """
    moment = "2026-01-01T00:00:00Z"
    environment = {
        **{name: value for name, value in os.environ.items() if not name.startswith("GIT_")},
        "GIT_CONFIG_GLOBAL": os.devnull,
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_AUTHOR_DATE": moment,
        "GIT_COMMITTER_DATE": moment,
    }
    identity = ["-c", "user.name=Branch Atlas", "-c", "user.email=branch-atlas@localhost"]
    for arguments in (
        ["init", "--quiet", "--initial-branch=main"],
        ["add", "--all", "--force"],
        [*identity, "commit", "--quiet", "--message", "Packaged branch-ops pack"],
    ):
        subprocess.run(["git", "-C", str(pack), *arguments], check=True, env=environment)


def add_command(target: Path) -> None:
    command = Path.home() / ".local/bin/branch-atlas"
    command.parent.mkdir(parents=True, exist_ok=True)
    if command.is_symlink() or not command.exists():
        command.unlink(missing_ok=True)
        command.symlink_to(target / "branch-atlas")


def add_menu_entry(target: Path) -> None:
    entry = data_home() / "applications/com.artalized.branch_atlas.desktop"
    entry.parent.mkdir(parents=True, exist_ok=True)
    entry.write_text(
        DESKTOP_ENTRY.format(command=target / "branch-atlas", icon=target / "icon.png")
    )
