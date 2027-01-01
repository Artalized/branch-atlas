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

"""Unit tests for what the downloads folder says about a release."""

import hashlib
import json

import pytest
from release_manifest import main

NAME = "branch_atlas-0.1.0+2-linux-x64.tar.gz"
URL = "https://example.com/downloads/branch-atlas"


def write(tmp_path, name, tag="v0.1.0"):
    package = tmp_path / name
    package.write_bytes(b"package")
    stage = tmp_path / "stage"
    (stage / tag).mkdir(parents=True)
    return stage, main(["--package", str(package), "--tag", tag, "--stage", str(stage), "--base-url", URL])


def test_the_manifest_names_the_package_by_address_and_checksum(tmp_path):
    stage, status = write(tmp_path, NAME)
    assert status == 0
    manifest = json.loads((stage / "latest.json").read_text())
    digest = hashlib.sha256(b"package").hexdigest()
    assert (manifest["version"], manifest["build"]) == ("0.1.0", "0.1.0+2")
    assert manifest["assets"] == [
        {
            "platform": "linux",
            "name": NAME,
            "url": f"{URL}/v0.1.0/branch_atlas-0.1.0%2B2-linux-x64.tar.gz",
            "sha256": digest,
            "size": 7,
        }
    ]
    assert (stage / "v0.1.0/SHA256SUMS").read_text() == f"{digest}  {NAME}\n"


@pytest.mark.parametrize(
    ("name", "tag"),
    [("branch_atlas-0.1.0+2-NOT-PUBLISHABLE-linux-x64.tar.gz", "v0.1.0"), (NAME, "v0.2.0")],
)
def test_a_test_build_and_another_version_are_refused(tmp_path, name, tag):
    stage, status = write(tmp_path, name, tag)
    assert status == 1
    assert not (stage / "latest.json").exists()
