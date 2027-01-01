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
"""The house-style check fails on every way the pin, the artifact and the Dart file can disagree."""

import json
import shutil

import house_style
import pytest


@pytest.fixture
def root(tmp_path):
    for path in (house_style.PIN, house_style.ARTIFACT, house_style.OUTPUT):
        (tmp_path / path).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(house_style.REPO_ROOT / path, tmp_path / path)
    return tmp_path


def run(root, command="check"):
    return house_style.main([command, "--root", str(root)])


def test_the_repository_is_consistent(root):
    assert run(root) == 0


def test_a_changed_artifact_fails(root, capsys):
    artifact = root / house_style.ARTIFACT
    artifact.write_text(artifact.read_text().replace("#DBCB9F", "#DBCB9E"))
    assert run(root) == 1
    assert "has sha256" in capsys.readouterr().err
    assert run(root, "generate") == 1


def test_a_stale_generated_file_fails_until_it_is_regenerated(root, capsys):
    output = root / house_style.OUTPUT
    output.write_text(output.read_text().replace("0xFFDBCB9F", "0xFFC67139"))
    assert run(root) == 1
    assert "stale" in capsys.readouterr().err
    assert run(root, "generate") == 0
    assert run(root) == 0


@pytest.mark.parametrize("field, value", [("version", "9.9.9"), ("url", "https://example.invalid/v9.9.9/tokens.json")])
def test_a_pin_that_disagrees_with_the_artifact_fails(root, field, value):
    pin = json.loads((root / house_style.PIN).read_text())
    (root / house_style.PIN).write_text(json.dumps({**pin, field: value}))
    assert run(root) == 1


def test_fetch_keeps_the_artifact_when_the_download_does_not_match(root, tmp_path):
    other = tmp_path / "v0.1.0" / "tokens.json"
    other.parent.mkdir()
    other.write_text("{}")
    pin = json.loads((root / house_style.PIN).read_text())
    (root / house_style.PIN).write_text(json.dumps({**pin, "url": other.as_uri()}))
    before = (root / house_style.ARTIFACT).read_bytes()
    assert run(root, "fetch") == 1
    assert (root / house_style.ARTIFACT).read_bytes() == before


def test_css_alpha_moves_to_the_front():
    assert house_style._color("#DBCB9F1F") == "Color(0x1FDBCB9F)"
