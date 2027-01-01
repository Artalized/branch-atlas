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

"""Unit tests for what the packaging command refuses and how it names a build."""

import zipfile

import package_app
import pytest
from package_app import (
    SIGNING_VARIABLES,
    PackagingError,
    artifact_name,
    bundle_is_complete,
    check_endpoint,
    check_signing,
    main,
    read_identity,
)

URL = "wss://atlas.example.com/ws"


@pytest.fixture(autouse=True)
def no_build(monkeypatch):
    """No test may start a build or see the caller's signing environment."""

    def refuse(command):
        raise AssertionError(f"a refused request must not run {command}")

    monkeypatch.setattr(package_app, "run", refuse)
    monkeypatch.setenv("ANDROID_HOME", "/sdk")
    for name in (*SIGNING_VARIABLES, "ATLAS_CREDENTIAL"):
        monkeypatch.delenv(name, raising=False)


def signing_environment(tmp_path):
    keystore = tmp_path / "test.p12"
    keystore.write_bytes(b"")
    return dict.fromkeys(SIGNING_VARIABLES, "x") | {
        "ARTALIZED_ANDROID_KEYSTORE_PATH": str(keystore)
    }


@pytest.mark.parametrize("target", ["web", "android"])
@pytest.mark.parametrize("extra", [[], ["--not-publishable"]])
def test_a_credential_in_the_environment_is_refused(monkeypatch, capsys, target, extra):
    monkeypatch.setenv("ATLAS_CREDENTIAL", "s3cret")
    assert main([target, "--server-url", URL, "--project-id", "p", *extra]) == 1
    error = capsys.readouterr().err
    assert "ATLAS_CREDENTIAL" in error
    assert "s3cret" not in error


def test_there_is_no_option_to_pass_a_credential():
    with pytest.raises(SystemExit):
        main(["web", "--server-url", URL, "--project-id", "p", "--credential", "x"])


@pytest.mark.parametrize(
    "url",
    [
        "wss://user:s3cret@atlas.example.com",
        f"{URL}?token=s3cret",
        f"{URL}#s3cret",
    ],
)
def test_a_credential_in_the_url_is_refused_and_not_repeated(url):
    with pytest.raises(PackagingError) as refusal:
        check_endpoint(url, publishable=False)
    assert "s3cret" not in str(refusal.value)


@pytest.mark.parametrize(
    "url", ["", "/ws", "https://atlas.example.com", "ws://atlas.example.com"]
)
def test_an_endpoint_the_app_would_refuse_is_refused(url):
    with pytest.raises(PackagingError):
        check_endpoint(url, publishable=False)


@pytest.mark.parametrize("url", ["ws://127.0.0.1:8971", "wss://localhost/ws"])
def test_a_development_endpoint_needs_the_not_publishable_flag(url):
    with pytest.raises(PackagingError, match="--not-publishable"):
        check_endpoint(url, publishable=True)
    check_endpoint(url, publishable=False)


@pytest.mark.parametrize(
    "arguments",
    [
        ["web"],
        ["web", "--server-url", URL],
        ["linux", "--server-url", URL],
        ["linux", "--project-id", "p"],
        ["linux", "--server-url", URL, "--project-id", " "],
    ],
)
def test_half_a_connection_and_a_web_bundle_without_one_are_refused(capsys, arguments):
    assert main(arguments) == 1
    assert "--server-url and --project-id" in capsys.readouterr().err


def test_the_desktop_package_names_only_files_that_exist():
    for source, _ in package_app.LINUX_CONTENTS:
        assert (package_app.REPO_ROOT / source).is_file()


def test_a_missing_signing_key_is_refused_by_name(capsys):
    assert main(["android"]) == 1
    error = capsys.readouterr().err
    assert all(name in error for name in SIGNING_VARIABLES)


@pytest.mark.parametrize("publishable", [True, False])
def test_half_a_signing_key_is_refused(tmp_path, publishable):
    environment = signing_environment(tmp_path)
    del environment["ARTALIZED_ANDROID_KEY_ALIAS"]
    with pytest.raises(PackagingError, match=r"not set: ARTALIZED_ANDROID_KEY_ALIAS$"):
        check_signing(environment, publishable=publishable)


def test_a_complete_or_deliberately_absent_key_is_accepted(tmp_path):
    check_signing(signing_environment(tmp_path), publishable=True)
    check_signing({}, publishable=False)


def test_the_identity_comes_from_the_pubspec_and_labels_the_file():
    pubspec = (package_app.APP_ROOT / "pubspec.yaml").read_text(encoding="utf-8")
    identity = read_identity(pubspec)
    assert identity.display_name == "Branch Atlas"
    name = f"{identity.package}-{identity.version}"
    assert artifact_name(identity, "web", publishable=True) == f"{name}-web"
    assert (
        artifact_name(identity, "web", publishable=False)
        == f"{name}-NOT-PUBLISHABLE-web"
    )


def test_a_pubspec_without_an_identity_is_refused():
    with pytest.raises(PackagingError, match="display_name"):
        read_identity("name: x\n")


def test_a_bundle_is_complete_only_with_both_symbol_files(tmp_path):
    bundle = tmp_path / "app.aab"
    assert not bundle_is_complete(bundle)
    with zipfile.ZipFile(bundle, "w") as archive:
        archive.writestr("symbols/arm64-v8a/libflutter.so.sym", "")
    assert not bundle_is_complete(bundle)
    with zipfile.ZipFile(bundle, "a") as archive:
        archive.writestr("symbols/arm64-v8a/libapp.so.sym", "")
    assert bundle_is_complete(bundle)


@pytest.mark.parametrize(("needed", "refused"), [(b"GLIBC_2.35", False), (b"GLIBC_2.39", True)])
def test_an_app_for_a_newer_linux_only_is_refused(tmp_path, needed, refused):
    (tmp_path / "branch_atlas").write_bytes(b"\0" + needed + b"\0")
    if refused:
        with pytest.raises(PackagingError, match="GLIBC_2.39"):
            package_app.check_libraries(tmp_path, required=True)
    package_app.check_libraries(tmp_path, required=not refused)
