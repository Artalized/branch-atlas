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

"""The launcher's own steps, without a server."""

import subprocess

import branch_atlas
import pytest


def git(*arguments):
    return subprocess.run(
        ["git", *map(str, arguments)], capture_output=True, text=True, check=True
    ).stdout.strip()


def make_repository(tmp_path, monkeypatch, global_configuration):
    configuration = tmp_path / "global"
    configuration.write_text(global_configuration, encoding="utf-8")
    monkeypatch.setenv("GIT_CONFIG_GLOBAL", str(configuration))
    monkeypatch.setenv("GIT_CONFIG_NOSYSTEM", "1")
    monkeypatch.delenv("GIT_CONFIG_COUNT", raising=False)
    repository = tmp_path / "repository"
    git("init", repository)
    return repository


def test_only_the_name_and_email_reach_the_pack(tmp_path, monkeypatch):
    repository = make_repository(
        tmp_path,
        monkeypatch,
        "[user]\n\tname = Ada\n\temail = ada@example.invalid\n[credential]\n\thelper = store\n",
    )
    branch_atlas.share_git_identity(repository, tmp_path / "config")
    listed = git("config", "--file", tmp_path / "config/home/.gitconfig", "--list")
    assert listed.splitlines() == ["user.name=Ada", "user.email=ada@example.invalid"]


def test_a_missing_identity_is_explained(tmp_path, monkeypatch, capsys):
    repository = make_repository(tmp_path, monkeypatch, "")
    branch_atlas.share_git_identity(repository, tmp_path / "config")
    assert "git config --global user.email" in capsys.readouterr().out


def test_the_app_reaches_the_local_server_past_a_proxy():
    environment = branch_atlas.without_local_proxy(
        {"https_proxy": "http://proxy.invalid", "NO_PROXY": "example.invalid"}
    )
    assert environment["no_proxy"] == "example.invalid,127.0.0.1,localhost"
    assert environment["https_proxy"] == "http://proxy.invalid"


def test_only_libraries_that_the_app_misses_are_reported(tmp_path, monkeypatch):
    app = tmp_path / "app/branch_atlas"
    plugin = tmp_path / "app/lib/libplugin.so"
    plugin.parent.mkdir(parents=True)
    app.touch()
    plugin.touch()
    ldd = tmp_path / "bin/ldd"
    ldd.parent.mkdir()
    ldd.write_text(
        "#!/bin/sh\n"
        'case "$1" in\n'
        "  *.so) echo 'libflutter_linux_gtk.so => not found' ;;\n"
        "  *) echo 'libflutter_linux_gtk.so => /app/lib/libflutter_linux_gtk.so (0x1)'\n"
        "     echo 'libsecret-1.so.0 => not found' ;;\n"
        "esac\n",
        encoding="utf-8",
    )
    ldd.chmod(0o755)
    monkeypatch.setenv("PATH", str(ldd.parent), prepend=":")
    assert branch_atlas.missing_libraries(app) == ["libsecret-1.so.0"]


def test_a_missing_python_is_explained_before_anything_is_set_up(tmp_path, monkeypatch):
    monkeypatch.setattr(branch_atlas, "find_repository", lambda: tmp_path)
    monkeypatch.setattr(branch_atlas, "confirm", lambda *_: pytest.fail("asked to set up"))
    of_artalized = tmp_path / "artalized/bin"
    of_artalized.mkdir(parents=True)
    (of_artalized / "python3").touch(mode=0o755)
    monkeypatch.setenv("PATH", str(of_artalized))
    monkeypatch.setattr(branch_atlas, "SYSTEM_PATH", str(tmp_path / "system"))
    with pytest.raises(branch_atlas.SetupError, match="sudo apt install python3"):
        branch_atlas.set_up(assume_yes=True)


def test_the_pack_gets_its_permission_before_the_user_signs_in(tmp_path, monkeypatch, capsys):
    calls = []
    monkeypatch.setattr(branch_atlas, "artalized", lambda *arguments: calls.append(arguments))
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(tmp_path))
    monkeypatch.delenv("ANTHROPIC_API_KEY", raising=False)
    branch_atlas.allow_claude_login()
    assert calls == [("pack", "grant", "--capability", "oauth_session", "--pack", "branch-ops")]
    assert "sign in to Claude Code" in capsys.readouterr().out
