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

import json
import shutil
import subprocess
from pathlib import Path

import git_ops
import pytest


def _git(checkout: Path, *arguments: str) -> None:
    identity = ("-c", "user.name=Test", "-c", "user.email=test@artalized.test")
    subprocess.run(["git", "-C", str(checkout), *identity, *arguments], check=True, capture_output=True)


@pytest.fixture
def source(tmp_path: Path) -> Path:
    """A git-ops checkout with every file that the pack copies, and one that it does not."""
    checkout = tmp_path / "git-ops"
    folders = {"mock-workflows": "review.yaml"}
    folders.update({f"nodes/{node}": "scripts/run.py" for node in git_ops.NODES})
    for name in git_ops.SOURCES:
        path = checkout / name / folders[name] if name in folders else checkout / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(f"{name}\n")
    (checkout / "nodes/push/scripts/run.py").chmod(0o755)
    (checkout / "nodes/commit").mkdir()
    (checkout / "nodes/commit/node.yaml").write_text("type: agent\n")
    (checkout / "scripts/integration.py").write_text("used by a pipeline that the pack does not copy\n")
    (checkout / "manifest.json").write_text('{"version": "1.2.3"}')
    (checkout / "pipelines/land.yaml").write_text(
        "pipeline:\n  id: land\n  pack: artalized/git-ops\n  nodes:\n    push:\n      prefab: git-ops:push\n"
    )
    (checkout / "bindings/land.mock.binding.yaml").write_text("binding:\n  pipeline: land\n")
    _git(checkout, "init", "--quiet")
    _git(checkout, "add", ".")
    _git(checkout, "commit", "--quiet", "--message", "Pipelines")
    return checkout


@pytest.fixture
def root(tmp_path: Path, source: Path) -> Path:
    root = tmp_path / "atlas"
    (root / git_ops.PACK).mkdir(parents=True)
    git_ops.update(root, source, "HEAD")
    return root


def test_the_copy_in_this_repository_matches_its_pin() -> None:
    git_ops.check(git_ops.REPO_ROOT)


def test_the_copy_carries_the_names_of_this_pack(root: Path) -> None:
    pack = root / git_ops.PACK
    assert (pack / "pipelines/integrate.yaml").read_text() == (
        "pipeline:\n  id: integrate\n  pack: branch-atlas/branch-ops\n  nodes:\n    push:\n      prefab: branch-ops:push\n"
    )
    assert (pack / "bindings/integrate.mock.binding.yaml").read_text() == "binding:\n  pipeline: integrate\n"
    assert (pack / "nodes/push/scripts/run.py").stat().st_mode & 0o111
    assert not (pack / "nodes/commit").exists()
    assert not (pack / "scripts/integration.py").exists()
    assert json.loads((root / git_ops.PIN).read_text())["version"] == "1.2.3"
    git_ops.check(root)


@pytest.mark.parametrize("path", ["nodes/push/scripts/run.py", "nodes/extra/node.yaml"])
def test_an_edited_or_added_file_is_refused(root: Path, path: str) -> None:
    edited = root / git_ops.PACK / path
    edited.parent.mkdir(parents=True, exist_ok=True)
    edited.write_text("edited here\n")
    with pytest.raises(git_ops.GitOpsError, match=path):
        git_ops.check(root)


def test_a_file_that_git_ops_dropped_is_removed(root: Path, source: Path) -> None:
    (source / "nodes/push/scripts/new.py").write_text("new\n")
    (source / "nodes/push/scripts/run.py").unlink()
    _git(source, "add", "--all")
    _git(source, "commit", "--quiet", "--message", "Rename")
    git_ops.update(root, source, "HEAD")
    assert [path.name for path in (root / git_ops.PACK / "nodes/push/scripts").iterdir()] == ["new.py"]


def test_a_missing_source_stops_before_anything_is_written(root: Path, source: Path) -> None:
    before = (root / git_ops.PIN).read_bytes()
    shutil.rmtree(source / "nodes/push")
    _git(source, "commit", "--quiet", "--all", "--message", "Remove a node")
    with pytest.raises(git_ops.GitOpsError, match="nodes/push"):
        git_ops.update(root, source, "HEAD")
    assert (root / git_ops.PIN).read_bytes() == before
