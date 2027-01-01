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
"""Keep the pinned copy of the git-ops pipelines in branch-ops-pack.

The pipelines that integrate and update a branch are developed in the git-ops repository.
branch-ops-pack includes one fixed version of them, named by branch-ops-pack/git-ops.json, so that
Atlas needs no second pack. The copy carries this pack's name, because a project can also have
git-ops itself installed, in another version, and Artalized takes one source per pack name.

Subcommands:
  check            fail when a copied file differs from the pin
  update           copy the commit --ref of the git-ops checkout --source, and write the pin

Standard library only. The upgrade procedure is in branch-ops-pack/README.md.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
PACK = "branch-ops-pack"
PIN = f"{PACK}/git-ops.json"
REPOSITORY = "https://github.com/Artalized/git-ops"
DEFAULT_SOURCE = REPO_ROOT.parent / "git-ops"

# The app finds the pipelines by these file names.
PIPELINES = {"land": "integrate", "update": "update", "clean-up": "clean-up"}
# Those with an AI review, which a binding resolves.
REVIEWED = ("land", "update")

NODES = (
    "abort",
    "apply-integration",
    "branch-review",
    "confidence-gate",
    "delete-merged",
    "describe-change",
    "escalate",
    "precheck",
    "push",
    "run-tests",
)
SOURCES = (
    "LICENSE",
    "contracts/branch-review.json",
    "mock-workflows",
    "scripts/branch_topology.py",
    "scripts/landed_work.py",
    "scripts/merged_branches.py",
    "scripts/pipeline_ops.py",
    "scripts/topology.json",
    *(f"nodes/{node}" for node in NODES),
    *(f"pipelines/{name}.yaml" for name in PIPELINES),
    *(f"bindings/{name}.{profile}.binding.yaml" for name in REVIEWED for profile in ("default", "escalate", "mock")),
)

_NAMES = "|".join(PIPELINES)
_REWRITES = (
    (re.compile(r"\bgit-ops:"), lambda _: "branch-ops:"),
    (re.compile(r"^(  pack: )artalized/git-ops$", re.MULTILINE), lambda match: f"{match[1]}branch-atlas/branch-ops"),
    (re.compile(rf"^(  (?:id|pipeline): )({_NAMES})$", re.MULTILINE), lambda match: match[1] + PIPELINES[match[2]]),
)


class GitOpsError(Exception):
    """The pin, the copy or the git-ops checkout is not usable."""


def target_of(source: str) -> str:
    """The path of a git-ops file inside branch-ops-pack."""
    return re.sub(rf"^(pipelines|bindings)/({_NAMES})\.", lambda match: f"{match[1]}/{PIPELINES[match[2]]}.", source)


def rewritten(source: str, content: bytes) -> bytes:
    """The file as this pack carries it. Only YAML names the pack or a pipeline."""
    if not source.endswith(".yaml"):
        return content
    text = content.decode("utf-8")
    for pattern, replacement in _REWRITES:
        text = pattern.sub(replacement, text)
    return text.encode("utf-8")


def _git(checkout: Path, *arguments: str) -> bytes:
    completed = subprocess.run(["git", "-C", str(checkout), *arguments], capture_output=True, check=False)
    if completed.returncode != 0:
        raise GitOpsError(f"git {arguments[0]} in {checkout}: {completed.stderr.decode().strip()}")
    return completed.stdout


def read_commit(checkout: Path, commit: str) -> dict[str, tuple[bytes, bool]]:
    """Every copied file of a git-ops commit: path in this pack, content, and whether it is executable."""
    files = {}
    for source in SOURCES:
        listing = _git(checkout, "ls-tree", "-r", "-z", commit, "--", source).decode("utf-8")
        entries = [entry for entry in listing.split("\0") if entry]
        if not entries:
            raise GitOpsError(f"{commit[:10]} has no {source}")
        for entry in entries:
            details, path = entry.split("\t", 1)
            mode, _, blob = details.split()
            files[target_of(path)] = (rewritten(path, _git(checkout, "cat-file", "blob", blob)), mode == "100755")
    return files


def digest(content: bytes) -> str:
    return hashlib.sha256(content).hexdigest()


def read_pin(root: Path) -> dict:
    return json.loads((root / PIN).read_text(encoding="utf-8"))


def check(root: Path) -> None:
    """Compare every copied file, and look for files that the pin does not name."""
    pack = root / PACK
    pinned = read_pin(root)["files"]
    changed = [path for path, sha in pinned.items() if not (pack / path).is_file() or digest((pack / path).read_bytes()) != sha]
    copied = (path for folder in ("nodes", "pipelines", "bindings", "contracts", "mock-workflows") for path in (pack / folder).rglob("*"))
    unknown = [
        path.relative_to(pack).as_posix()
        for path in copied
        if path.is_file() and "__pycache__" not in path.parts and path.relative_to(pack).as_posix() not in pinned
    ]
    if changed or unknown:
        raise GitOpsError(
            f"{PACK} differs from the pinned git-ops: {', '.join(sorted(changed + unknown))}. "
            "Change git-ops and run `tool/git_ops.py update`"
        )


def update(root: Path, checkout: Path, ref: str) -> None:
    """Replace the copy with *ref*, and remove what the previous version had and this one lacks."""
    pack = root / PACK
    commit = _git(checkout, "rev-parse", "--verify", f"{ref}^{{commit}}").decode().strip()
    version = json.loads(_git(checkout, "show", f"{commit}:manifest.json"))["version"]
    files = read_commit(checkout, commit)
    previous = read_pin(root)["files"] if (root / PIN).is_file() else {}
    for path in previous.keys() - files.keys():
        (pack / path).unlink(missing_ok=True)
    for path, (content, executable) in files.items():
        target = pack / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(content)
        target.chmod(0o755 if executable else 0o644)
    pin = {
        "repository": REPOSITORY,
        "commit": commit,
        "version": version,
        "files": {path: digest(content) for path, (content, _) in sorted(files.items())},
    }
    (root / PIN).write_text(json.dumps(pin, indent=2) + "\n", encoding="utf-8")
    print(f"{PACK} now carries git-ops {version} at {commit[:10]}")


def main(arguments: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=("check", "update"))
    parser.add_argument("--root", type=Path, default=REPO_ROOT, help="the repository to work on")
    parser.add_argument("--source", type=Path, default=DEFAULT_SOURCE, help="a git-ops checkout (default: beside this one)")
    parser.add_argument("--ref", default="origin/main", help="the git-ops commit to copy (default: origin/main)")
    options = parser.parse_args(arguments)
    try:
        if options.command == "check":
            check(options.root)
        else:
            update(options.root, options.source, options.ref)
    except (GitOpsError, OSError, KeyError, ValueError) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
