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

"""The code for the phone and the files behind it."""

import stat
import subprocess

import installation
import phone
import pytest


def test_the_code_is_the_one_that_the_app_reads():
    # app/test/connection_link_test.dart parses the same text.
    assert phone.connection_link(
        address="192.0.2.7", port=8766, project="p-1", credential="a+b/", fingerprint="A" * 43
    ) == (
        "branch-atlas:connect?server=wss%3A%2F%2F192.0.2.7%3A8766"
        "&project=p-1&credential=a%2Bb%2F&certificate=" + "A" * 43
    )


def test_the_certificate_is_made_once_and_is_private(tmp_path):
    fingerprint = phone.ensure_certificate(tmp_path)
    assert len(fingerprint) == 43
    assert phone.ensure_certificate(tmp_path) == fingerprint
    assert stat.S_IMODE((tmp_path / "gateway.pem").stat().st_mode) == 0o600


def test_wsl_without_mirrored_networking_is_explained(monkeypatch):
    monkeypatch.setenv("WSL_DISTRO_NAME", "Ubuntu")
    monkeypatch.setattr(phone.shutil, "which", lambda name: None)
    with pytest.raises(phone.PhoneError, match="networkingMode=mirrored"):
        phone.local_address()


def _pack_commit(target):
    return subprocess.run(
        ["git", "-C", str(target / "branch-ops-pack"), "rev-parse", "HEAD"],
        capture_output=True, text=True, check=True,
    ).stdout


def _package(path, version):
    (path / "branch-ops-pack").mkdir(parents=True)
    (path / "branch-ops-pack/manifest.json").write_text("{}")
    (path / "VERSION").write_text(version)
    (path / "branch-atlas").write_text(version)
    return path


def test_an_archive_is_installed_and_a_newer_one_replaces_it(tmp_path, home):
    target = home / ".local/share/branch-atlas"
    commits = set()
    for version in ("1", "2"):
        package = _package(tmp_path / version, version)
        assert installation.install(package) == target
        assert (home / ".local/bin/branch-atlas").read_text() == version
        commits.add(_pack_commit(target))
    assert len(commits) == 1
    assert [entry.name for entry in target.parent.glob("*branch-atlas*")] == ["branch-atlas"]
    assert installation.install(target) == target
    entry = home / ".local/share/applications/com.artalized.branch_atlas.desktop"
    assert f'Exec="{target}/branch-atlas"' in entry.read_text()


def test_a_checkout_runs_where_it_is(tmp_path, home):
    assert installation.install(tmp_path) == tmp_path
    assert not (home / ".local").exists()
