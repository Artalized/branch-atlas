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

"""The copied git-ops pipelines, as the app and the engine look for them in this pack.

What the pipelines do is tested in the git-ops repository.
"""

import re
from pathlib import Path

import pytest
import yaml

PACK_ROOT = Path(__file__).resolve().parents[1]


@pytest.mark.parametrize("name", ["integrate", "update"])
def test_the_app_finds_each_pipeline(name: str) -> None:
    pipeline = yaml.safe_load((PACK_ROOT / f"pipelines/{name}.yaml").read_text())["pipeline"]
    assert pipeline["id"] == name
    assert pipeline["pack"] == "branch-atlas/branch-ops"
    assert pipeline["user_invocable"] is True
    assert set(pipeline["inputs"]) == {"branch_id", "approval"}
    assert pipeline["inputs"]["approval"]["choices"] == ["when_unsure", "always", "never"]


def test_the_app_finds_the_clean_up() -> None:
    pipeline = yaml.safe_load((PACK_ROOT / "pipelines/clean-up.yaml").read_text())["pipeline"]
    assert (pipeline["id"], pipeline["pack"]) == ("clean-up", "branch-atlas/branch-ops")
    assert pipeline["user_invocable"] is True
    assert set(pipeline["inputs"]) == {"branches"}


@pytest.mark.parametrize("name", ["integrate", "update"])
@pytest.mark.parametrize("profile", ["default", "escalate", "mock"])
def test_each_pipeline_has_its_bindings(name: str, profile: str) -> None:
    path = PACK_ROOT / f"bindings/{name}.{profile}.binding.yaml"
    binding = yaml.safe_load(path.read_text())["binding"]
    assert (binding["pipeline"], binding["profile"]) == (name, profile)


def test_every_reference_stays_inside_this_pack() -> None:
    for path in PACK_ROOT.rglob("*.yaml"):
        text = path.read_text()
        assert "git-ops:" not in text, path
        for reference in re.findall(r"script: branch-ops:(\S+)", text):
            script = PACK_ROOT / reference
            assert script.stat().st_mode & 0o111, script
        for node in re.findall(r"prefab: branch-ops:(\S+)", text):
            assert (PACK_ROOT / "nodes" / node / "node.yaml").is_file(), node
