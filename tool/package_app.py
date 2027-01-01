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

"""Package Branch Atlas for the Linux desktop, for Android and for the web.

The script builds and writes files under dist/<version>/; it never publishes or
uploads anything. doc/packaging.md explains how to use the results.

    tool/package_app.py linux
    tool/package_app.py android
    tool/package_app.py web     --server-url wss://host/ws --project-id <id>
    tool/package_app.py icons   # only redraw the icons from app/branding/icon.svg

The application id, display name, description and version come from
app/pubspec.yaml and the icons from app/branding/icon.svg.

A packaged file is readable by everyone who gets it, so this script has no way
to put an add-on credential in one, and refuses to run when it is handed one.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import zipfile
from collections.abc import Mapping
from pathlib import Path
from typing import NamedTuple
from urllib.parse import urlsplit

REPO_ROOT = Path(__file__).resolve().parent.parent
APP_ROOT = REPO_ROOT / "app"
DIST_ROOT = REPO_ROOT / "dist"

CREDENTIAL_VARIABLE = "ATLAS_CREDENTIAL"

# Read by app/android/app/build.gradle.kts. The names are the Artalized
# client's, so one signing environment serves both apps.
SIGNING_VARIABLES = (
    "ARTALIZED_ANDROID_KEYSTORE_PATH",
    "ARTALIZED_ANDROID_KEYSTORE_PASSWORD",
    "ARTALIZED_ANDROID_KEY_ALIAS",
    "ARTALIZED_ANDROID_KEY_PASSWORD",
)

# The same hosts as kLoopbackHosts in app/lib/data/artalized/endpoint_policy.dart.
LOOPBACK_HOSTS = {"127.0.0.1", "::1", "localhost"}

NOT_PUBLISHABLE_LABEL = "-NOT-PUBLISHABLE"

LINUX_ICON = "build/linux-icon.png"

# What the desktop package holds next to the app: launcher/branch-atlas sets the
# server side up with it, so one download is all that a user needs.
LINUX_CONTENTS = (
    ("launcher/branch-atlas", "branch-atlas"),
    ("launcher/branch_atlas.py", "launcher/branch_atlas.py"),
    ("launcher/gateway.py", "launcher/gateway.py"),
    ("launcher/installation.py", "launcher/installation.py"),
    ("launcher/phone.py", "launcher/phone.py"),
    ("addon/manifest.json", "addon/manifest.json"),
    ("LICENSE", "LICENSE"),
)

# The newest system library versions that a published Linux package may need: those of Ubuntu 22.04,
# the oldest system that the download supports (tool/linux-build.Dockerfile).
NEWEST_LIBRARY_VERSIONS = {"GLIBC": (2, 35), "GLIBCXX": (3, 4, 30)}
LIBRARY_VERSION = re.compile(rb"\0(GLIBC|GLIBCXX)_(\d+(?:\.\d+)+)(?=\0)")

ICON_SIZES = {
    "web/favicon.png": 32,
    "web/icons/Icon-192.png": 192,
    "web/icons/Icon-512.png": 512,
    "web/icons/Icon-maskable-192.png": 192,
    "web/icons/Icon-maskable-512.png": 512,
    "android/app/src/main/res/mipmap-mdpi/ic_launcher.png": 48,
    "android/app/src/main/res/mipmap-hdpi/ic_launcher.png": 72,
    "android/app/src/main/res/mipmap-xhdpi/ic_launcher.png": 96,
    "android/app/src/main/res/mipmap-xxhdpi/ic_launcher.png": 144,
    "android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png": 192,
}


class PackagingError(Exception):
    """The request was refused or a build step failed."""


class Identity(NamedTuple):
    """What the packages call themselves, as app/pubspec.yaml states it."""

    package: str
    display_name: str
    description: str
    version: str


def read_identity(pubspec: str) -> Identity:
    """Read the identity from the text of app/pubspec.yaml."""

    def value(pattern: str) -> str:
        match = re.search(rf"^{pattern}:[ \t]*(\S.*?)[ \t]*$", pubspec, re.MULTILINE)
        if match is None:
            raise PackagingError(f"app/pubspec.yaml has no '{pattern.strip()}'")
        return match.group(1).strip("\"'")

    return Identity(
        package=value("name"),
        display_name=value("  display_name"),
        description=value("description"),
        version=value("version"),
    )


def check_no_credential(environ: Mapping[str, str]) -> None:
    """Refuse to package while a credential is on offer."""
    if environ.get(CREDENTIAL_VARIABLE):
        raise PackagingError(
            f"{CREDENTIAL_VARIABLE} is set. A credential in a package is readable by "
            "everyone who gets the file, so none is ever embedded. Unset it and retry."
        )


def check_endpoint(url: str, *, publishable: bool) -> None:
    """Refuse an endpoint the app would refuse, or one that must not be shipped."""
    parts = urlsplit(url)
    if parts.username or parts.password or parts.query or parts.fragment:
        # The URL is not repeated here: it may hold the secret being refused.
        raise PackagingError(
            "--server-url must not carry a user name, password, query or fragment: "
            "everything in it is readable in the package"
        )
    loopback = parts.hostname in LOOPBACK_HOSTS
    if not parts.hostname or not (
        parts.scheme == "wss" or (parts.scheme == "ws" and loopback)
    ):
        raise PackagingError(f"--server-url must be a wss:// address, got '{url}'")
    if loopback and publishable:
        raise PackagingError(
            f"'{url}' is a development endpoint; pass --not-publishable to package it "
            "for a local test"
        )


def check_signing(environ: Mapping[str, str], *, publishable: bool) -> None:
    """Refuse an Android build that lacks the release key, naming what is missing.

    A build that is not publishable may leave the whole key out, and is then
    signed with the debug key. Half a key is always a mistake.
    """
    missing = [name for name in SIGNING_VARIABLES if not environ.get(name)]
    if len(missing) == len(SIGNING_VARIABLES) and not publishable:
        return
    if missing:
        raise PackagingError(
            "the Android release key is not configured; not set: " + ", ".join(missing)
        )
    if not Path(environ["ARTALIZED_ANDROID_KEYSTORE_PATH"]).is_file():
        raise PackagingError("ARTALIZED_ANDROID_KEYSTORE_PATH names no file")


def artifact_name(identity: Identity, suffix: str, *, publishable: bool) -> str:
    label = "" if publishable else NOT_PUBLISHABLE_LABEL
    return f"{identity.package}-{identity.version}{label}-{suffix}"


def check_target(args: argparse.Namespace) -> None:
    """Refuse a server without a project and the other way round.

    A package that names neither serves everyone: the app is told where to
    connect by the launcher or by a scanned code. A web page cannot be told, and
    has to come from its server anyway.
    """
    if bool(args.server_url) != bool(args.project_id.strip()):
        raise PackagingError("--server-url and --project-id go together; pass both or none")
    if args.server_url:
        check_endpoint(args.server_url, publishable=not args.not_publishable)
    elif args.target == "web":
        raise PackagingError("a web bundle needs --server-url and --project-id")


def run(command: list[str]) -> None:
    result = subprocess.run(command, cwd=APP_ROOT, check=False)
    if result.returncode != 0:
        raise PackagingError(f"'{' '.join(command[:3])}' failed")


def draw_icons() -> None:
    """Draw every platform icon from app/branding/icon.svg."""
    if shutil.which("convert") is None:
        raise PackagingError("drawing the icons needs ImageMagick's 'convert'")
    for target, size in ICON_SIZES.items():
        # Without -strip and the excluded chunks a PNG holds the time it was
        # drawn, and every run would change the checked-in files.
        run(
            ["convert", "branding/icon.svg", "-resize", f"{size}x{size}", "-strip"]
            + ["-define", "png:exclude-chunks=date,time", f"PNG24:{target}"]
        )


def flutter_build(target: str, args: argparse.Namespace, identity: Identity) -> None:
    command = ["flutter", "build", target, "--release"]
    defines = {
        "ATLAS_BACKEND": "live",
        "ATLAS_DISPLAY_NAME": identity.display_name,
    }
    if args.server_url:
        defines |= {
            "ATLAS_SERVER_URL": args.server_url,
            "ATLAS_PROJECT_ID": args.project_id,
        }
    command += [f"--dart-define={name}={value}" for name, value in defines.items()]
    if target == "web":
        # Without the first flag the page loads its renderer from a Google CDN.
        command += ["--no-web-resources-cdn", f"--base-href={args.base_href}"]
        command += [
            f"--web-define=DISPLAY_NAME={identity.display_name}",
            f"--web-define=DESCRIPTION={identity.description}",
        ]
    run(command)


def newer_library_versions(bundle: Path) -> list[str]:
    """The system library versions that the bundle needs and the oldest supported Linux lacks.

    An ELF file names each version that it needs as a string, such as `GLIBC_2.34`.
    """
    found = set()
    for binary in [bundle / "branch_atlas", *(bundle / "lib").glob("*.so")]:
        for library, number in LIBRARY_VERSION.findall(binary.read_bytes()):
            version = tuple(int(part) for part in number.split(b"."))
            if version > NEWEST_LIBRARY_VERSIONS[library.decode()]:
                found.add(f"{binary.name} needs {library.decode()}_{number.decode()}")
    return sorted(found)


def check_libraries(bundle: Path, *, required: bool) -> None:
    """Refuse, or only report, a bundle that does not start on the oldest supported Linux."""
    too_new = newer_library_versions(bundle)
    if not too_new:
        return
    message = (
        f"the app would not start on Ubuntu 22.04: {', '.join(too_new)}. "
        "Build it with tool/build-linux-package.sh"
    )
    if required:
        raise PackagingError(message)
    print(f"WARNING: {message}", file=sys.stderr)


def package_linux(args: argparse.Namespace, identity: Identity, dist: Path) -> list[Path]:
    flutter_build("linux", args, identity)
    check_libraries(APP_ROOT / "build/linux/x64/release/bundle", required=args.require_old_libraries)
    run(["convert", "branding/icon.svg", "-resize", "256x256", "-strip", f"PNG32:{LINUX_ICON}"])
    name = artifact_name(identity, "linux-x64", publishable=not args.not_publishable)
    archive_path = dist / f"{name}.tar.gz"
    with tempfile.TemporaryDirectory() as scratch:
        root = Path(scratch) / name
        shutil.copytree(APP_ROOT / "build/linux/x64/release/bundle", root / "app")
        shutil.copytree(
            REPO_ROOT / "branch-ops-pack",
            root / "branch-ops-pack",
            ignore=shutil.ignore_patterns("__pycache__", ".pytest_cache", "tests", "run-tests.sh"),
        )
        for source, target in LINUX_CONTENTS:
            (root / target).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(REPO_ROOT / source, root / target)
        shutil.copy2(APP_ROOT / LINUX_ICON, root / "icon.png")
        (root / "VERSION").write_text(f"{identity.version}\n", encoding="utf-8")
        with tarfile.open(archive_path, "w:gz") as archive:
            archive.add(root, arcname=name)
    return [archive_path]


def package_web(args: argparse.Namespace, identity: Identity, dist: Path) -> list[Path]:
    flutter_build("web", args, identity)
    bundle = APP_ROOT / "build/web"
    manifest_path = bundle / "manifest.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    manifest = {
        "name": identity.display_name,
        "short_name": identity.display_name,
        "description": identity.description,
        **manifest,
    }
    manifest_path.write_text(json.dumps(manifest, indent=4) + "\n", encoding="utf-8")
    name = artifact_name(identity, "web", publishable=not args.not_publishable)
    archive_path = dist / f"{name}.tar.gz"
    with tarfile.open(archive_path, "w:gz") as archive:
        archive.add(bundle, arcname=name)
    return [archive_path]


def bundle_is_complete(bundle: Path) -> bool:
    """Whether Gradle finished an App Bundle and split off its debug symbols."""
    if not bundle.is_file():
        return False
    with zipfile.ZipFile(bundle) as archive:
        files = {name.rsplit("/", 1)[-1] for name in archive.namelist()}
    return {"libflutter.so.sym", "libapp.so.sym"} <= files


def build_android_target(
    target: str, output: Path, args: argparse.Namespace, identity: Identity
) -> None:
    # A file left by an earlier build must not pass for the result of this one.
    output.unlink(missing_ok=True)
    try:
        flutter_build(target, args, identity)
    except PackagingError:
        # Flutter inspects a finished App Bundle with the SDK's command-line
        # tools and reports a failure when they are not installed, whatever the
        # bundle holds. Only in that case, make the same inspection here.
        tools = Path(os.environ["ANDROID_HOME"]) / "cmdline-tools"
        if target != "appbundle" or tools.exists() or not bundle_is_complete(output):
            raise
        print(
            "Flutter could not inspect the App Bundle, because the Android SDK has no "
            "command-line tools. This script inspected it instead: it is complete."
        )


def package_android(
    args: argparse.Namespace, identity: Identity, dist: Path
) -> list[Path]:
    packages = []
    for target, output, suffix in (
        ("apk", "flutter-apk/app-release.apk", "android.apk"),
        ("appbundle", "bundle/release/app-release.aab", "android.aab"),
    ):
        built = APP_ROOT / "build/app/outputs" / output
        build_android_target(target, built, args, identity)
        name = artifact_name(identity, suffix, publishable=not args.not_publishable)
        packages.append(Path(shutil.copy2(built, dist / name)))
    return packages


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    targets = parser.add_subparsers(dest="target", required=True)
    targets.add_parser("icons", help="redraw the icons from app/branding/icon.svg")
    for name in ("linux", "web", "android"):
        target = targets.add_parser(name)
        target.add_argument(
            "--server-url", default="", help="wss:// address to build in"
        )
        target.add_argument(
            "--project-id", default="", help="the workspace to show, with --server-url"
        )
        target.add_argument(
            "--not-publishable",
            action="store_true",
            help="a local test build: allows a loopback endpoint and the Android debug "
            "key, and says so in the file name",
        )
        if name == "linux":
            target.add_argument(
                "--require-old-libraries",
                action="store_true",
                help="refuse an app that does not start on Ubuntu 22.04",
            )
        if name == "web":
            target.add_argument(
                "--base-href", default="/", help="path the bundle is served under"
            )
    return parser.parse_args(argv)


def package(args: argparse.Namespace, environ: Mapping[str, str]) -> list[Path]:
    if args.target == "icons":
        draw_icons()
        return []
    publishable = not args.not_publishable
    check_no_credential(environ)
    check_target(args)
    if args.target == "android":
        if not environ.get("ANDROID_HOME"):
            raise PackagingError("ANDROID_HOME is not set; name the Android SDK")
        check_signing(environ, publishable=publishable)
    identity = read_identity((APP_ROOT / "pubspec.yaml").read_text(encoding="utf-8"))
    if args.target != "linux":
        draw_icons()
    dist = DIST_ROOT / identity.version
    dist.mkdir(parents=True, exist_ok=True)
    build = {"linux": package_linux, "web": package_web, "android": package_android}
    return build[args.target](args, identity, dist)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)
    try:
        packages = package(args, os.environ)
    except PackagingError as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1
    for path in packages:
        print(f"packaged: {path}")
    if packages and args.not_publishable:
        print("This is a local test build. Do not publish it.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
