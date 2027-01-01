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

"""Set up Branch Atlas for one git repository and open it.

Every step looks at what is there first, so running the command again repairs
what is missing and changes nothing else. All of it uses the public `artalized`
command line. Each device has an identity of its own, so that a lost phone can
be cut off without touching the desktop.
"""

from __future__ import annotations

import argparse
import asyncio
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
from collections.abc import Mapping
from pathlib import Path
from typing import Any

import installation
import phone
import websockets

LAUNCHER_ROOT = Path(__file__).resolve().parent
PACKAGE_ROOT = LAUNCHER_ROOT.parent
PACK = "branch-ops"
DESKTOP = "branch-atlas"
PHONE = "branch-atlas-phone"
DEFAULT_ENDPOINT = "ws://127.0.0.1:8765"
# Where the pack's scripts find python3: the PATH that Artalized gives a sandboxed step. The PATH of
# this launcher starts with the Python of Artalized, which those steps do not see.
SYSTEM_PATH = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
SERVER_START_SECONDS = 40

CONSENT = """\
Branch Atlas will set itself up for {repository}:
  - start the Artalized server now and at every login, if it is not running
  - add the branch-ops pack to this project, which reads, merges and cleans up its branches
  - let the app on this computer see this project and start the pipelines of that pack
  - let the pack use your Claude login for the AI review before a merge"""


class SetupError(Exception):
    """A step that failed, worded for the person at the terminal."""


def configuration_directory() -> Path:
    base = os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config"
    path = Path(base) / "branch-atlas"
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    return path


def read_json(path: Path) -> dict[str, Any]:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def write_private_json(path: Path, value: dict[str, Any]) -> None:
    """Replace *path* in one step with a file that only its owner can read."""
    temporary = path.with_name(f".{path.name}.{os.getpid()}")
    descriptor = os.open(temporary, os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
    with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
        json.dump(value, handle, indent=2)
    os.replace(temporary, path)


def artalized(*arguments: str, check: bool = True, **options: Any) -> subprocess.CompletedProcess:
    completed = subprocess.run(
        ["artalized", *arguments],
        capture_output=True,
        text=True,
        check=False,
        stdin=subprocess.DEVNULL,
        **options,
    )
    if check and completed.returncode != 0:
        detail = (completed.stderr or completed.stdout).strip()
        raise SetupError(f"'artalized {' '.join(arguments[:2])}' failed: {detail}")
    return completed


def find_repository() -> Path:
    """Return the main checkout of the repository in the current directory."""
    completed = subprocess.run(
        ["git", "rev-parse", "--path-format=absolute", "--git-common-dir"],
        capture_output=True,
        text=True,
        check=False,
    )
    if completed.returncode != 0:
        raise SetupError("Run this inside the git repository that you want to see.")
    common = Path(completed.stdout.strip())
    if common.name != ".git":
        raise SetupError("Branch Atlas needs a repository with a working tree.")
    return common.parent.resolve()


def in_repository() -> bool:
    return (
        subprocess.run(["git", "rev-parse"], capture_output=True, check=False).returncode == 0
    )


def server_answers(endpoint: str = DEFAULT_ENDPOINT) -> bool:
    url = endpoint.replace("ws", "http", 1).rstrip("/") + "/api"
    try:
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with opener.open(url, timeout=2) as answer:
            return json.load(answer).get("service") == "artalized"
    except (OSError, ValueError, urllib.error.URLError):
        return False


def claude_is_signed_in() -> bool:
    base = os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude"
    return (Path(base) / ".credentials.json").is_file()


def ensure_server() -> None:
    """Start the server as a user service, or in the background without one."""
    if artalized("server", "info", check=False).returncode == 0:
        return
    print("Starting the Artalized server ...")
    installed = artalized("server", "install", check=False, cwd=Path.home())
    if installed.returncode != 0 or not wait_for_server(10):
        log = configuration_directory() / "server.log"
        with log.open("ab") as output:
            subprocess.Popen(
                ["artalized-server"],
                cwd=Path.home(),
                stdin=subprocess.DEVNULL,
                stdout=output,
                stderr=subprocess.STDOUT,
                start_new_session=True,
            )
        if not wait_for_server(SERVER_START_SECONDS):
            raise SetupError(f"The Artalized server did not start. Its output is in {log}.")
        print("  It runs until you log out or restart: this system has no user services.")


def wait_for_server(seconds: float) -> bool:
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if server_answers():
            return True
        time.sleep(0.5)
    return False


def find_project(repository: Path) -> str | None:
    projects = json.loads(artalized("project", "list", "--json").stdout)
    return next(
        (
            project["id"]
            for project in projects
            if Path(project["workspace"]).resolve() == repository
        ),
        None,
    )


def ensure_project(repository: Path) -> str:
    project = find_project(repository)
    if project is None:
        print(f"Adding {repository.name} to Artalized ...")
        artalized("project", "add", str(repository))
        project = find_project(repository)
    if project is None:
        raise SetupError(f"Artalized did not add the project {repository}.")
    return project


def ensure_pack(repository: Path, project: str) -> None:
    """Declare the pack that came with this package and register its pipelines."""
    config_root = Path(artalized("project", "root", str(repository)).stdout.strip())
    declaration = config_root / "dependencies.json"
    before = declaration.read_bytes() if declaration.is_file() else None
    completed = subprocess.run(
        [str(PACKAGE_ROOT / "branch-ops-pack/install.sh"), "--config-root", str(config_root)],
        capture_output=True,
        text=True,
        check=False,
    )
    if completed.returncode != 0:
        raise SetupError(f"The branch-ops pack was not added: {completed.stderr.strip()}")
    pipelines = json.loads(artalized("project", "pipelines", str(repository), "--json").stdout)
    registered = {
        pipeline["pipeline_config"].rsplit("/", 1)[-1]
        for pipeline in pipelines
        if PACK in pipeline["pipeline_config"]
    }
    share_git_identity(repository, config_root)
    if declaration.read_bytes() == before and {"integrate.yaml", "update.yaml", "clean-up.yaml"} <= registered:
        return
    print("Adding the branch-ops pack ...")
    artalized("pack", "register", "--project", project, "--pack", PACK)


def share_git_identity(repository: Path, config_root: Path) -> None:
    """Give the pack the name and email for its commits.

    Pipelines run in a sandbox that hides the global git configuration. Only
    these two values are copied to the home directory of the project's runs,
    because that file can also name credential helpers.
    """
    shared = config_root / "home/.gitconfig"
    shared.parent.mkdir(parents=True, exist_ok=True)
    for key in ("user.name", "user.email"):
        value = subprocess.run(
            ["git", "-C", str(repository), "config", key],
            capture_output=True,
            text=True,
            check=False,
        ).stdout.strip()
        if not value:
            print(
                "To integrate or update branches, tell git who you are and run this again:\n"
                f'  git config --global {key} "..."'
            )
            continue
        subprocess.run(["git", "config", "--file", str(shared), key, value], check=True)


def allow_claude_login() -> None:
    """Give the pack the permission that it declares, for the AI review.

    Without it, Artalized refuses every pipeline of the pack, also the ones that use no AI. It is
    therefore given before the user signs in to Claude Code too.
    """
    artalized("pack", "grant", "--capability", "oauth_session", "--pack", PACK)
    if not claude_is_signed_in() and not os.environ.get("ANTHROPIC_API_KEY"):
        print("To integrate or update branches, sign in to Claude Code first: run `claude`.")


async def credential_works(endpoint: str, credential: str) -> bool:
    async with websockets.connect(endpoint, proxy=None, open_timeout=10) as connection:
        await connection.send(json.dumps({"type": "auth", "addon_token": credential}))
        answer = json.loads(await asyncio.wait_for(connection.recv(), 10))
    return answer.get("type") == "auth_ok"


def ensure_identity(identity: str, label: str, project: str, saved: dict[str, Any]) -> dict[str, str]:
    """Return the endpoint and a working credential of *identity* for *project*."""
    endpoint, credential = saved.get("server", ""), saved.get("credential", "")
    works = False
    if endpoint and credential and server_answers(endpoint):
        works = asyncio.run(credential_works(endpoint, credential))
    manifest = read_json(PACKAGE_ROOT / "addon/manifest.json")
    manifest["addon"] = identity
    if not works:
        print(f"Connecting {label} ...")
        manifest_path = configuration_directory() / f"{identity}.manifest.json"
        write_private_json(manifest_path, manifest)
        try:
            # Registering again replaces the credential, which is what a lost one needs.
            registered = artalized(
                "addon", "register", identity, "--label", label,
                "--manifest", str(manifest_path), "--json",
            )
        finally:
            manifest_path.unlink(missing_ok=True)
        profile = json.loads(registered.stdout)
        endpoint, credential = profile["endpoint"], profile["credential"]
    for wanted in manifest["capabilities"]:
        # Only this project, although the manifest asks for every one.
        artalized(
            "addon", "grant", identity,
            "--capability", wanted["capability"], "--scope", project,
        )
    return {"server": endpoint, "credential": credential}


def confirm(repository: Path, assume_yes: bool) -> None:
    accepted = configuration_directory() / "accepted.json"
    projects = read_json(accepted).get("projects", [])
    if str(repository) in projects:
        return
    print(CONSENT.format(repository=repository))
    if not assume_yes:
        if not sys.stdin.isatty():
            raise SetupError("Run this in a terminal, or pass --yes to agree.")
        if input("Continue? [Y/n] ").strip().lower() not in ("", "y", "yes"):
            raise SetupError("Nothing was changed.")
    write_private_json(accepted, {"projects": [*projects, str(repository)]})


def set_up(assume_yes: bool) -> str:
    """Bring the server, the project and the pack in order; return the project id."""
    repository = find_repository()
    if shutil.which("python3", path=SYSTEM_PATH) is None:
        raise SetupError(
            "Branch Atlas needs python3, which is not installed.\n"
            "On Ubuntu and Debian: sudo apt install python3"
        )
    confirm(repository, assume_yes)
    ensure_server()
    project = ensure_project(repository)
    ensure_pack(repository, project)
    allow_claude_login()
    return project


def open_desktop(arguments: argparse.Namespace) -> None:
    saved_path = configuration_directory() / "connection.json"
    saved = read_json(saved_path)
    if saved.get("credential") and not in_repository():
        # Opened from the applications menu: show the project of the last time.
        ensure_server()
    else:
        project = set_up(arguments.yes)
        identity = ensure_identity(DESKTOP, "Branch Atlas (desktop)", project, saved)
        write_private_json(saved_path, {**identity, "project": project})
    phone.resume(configuration_directory())
    app = PACKAGE_ROOT / "app/branch_atlas"
    if arguments.no_open:
        print("Branch Atlas is ready.")
        return
    if not app.is_file():
        raise SetupError(f"The desktop app is not in this package ({app} is missing).")
    missing = missing_libraries(app)
    if missing:
        raise SetupError(
            f"The app needs system libraries that are not installed: {', '.join(missing)}.\n"
            "On Ubuntu and Debian: sudo apt install libgtk-3-0 libsecret-1-0 libegl1 libgles2"
        )
    print("Opening Branch Atlas ...")
    subprocess.Popen(
        [str(app)],
        env=without_local_proxy(os.environ),
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )


def without_local_proxy(environment: Mapping[str, str]) -> dict[str, str]:
    """Keep the app from asking a web proxy for the server on this computer."""
    exempt = environment.get("no_proxy") or environment.get("NO_PROXY") or ""
    value = ",".join(filter(None, [exempt, "127.0.0.1", "localhost"]))
    return {**environment, "no_proxy": value, "NO_PROXY": value}


def missing_libraries(app: Path) -> list[str]:
    """Name the libraries that the app cannot start without.

    Only the app itself is asked, which lists what its bundled libraries need too. Asked on its
    own, a bundled library does not find the others, although it does once the app loads it.
    """
    if shutil.which("ldd") is None:
        return []
    listed = subprocess.run(["ldd", str(app)], capture_output=True, text=True, check=False)
    return sorted({line.split()[0] for line in listed.stdout.splitlines() if "not found" in line})


def connect_phone(arguments: argparse.Namespace) -> None:
    directory = configuration_directory()
    if arguments.disconnect:
        phone.stop(directory)
        artalized("addon", "credential-revoke", PHONE, check=False)
        print("The phone is disconnected and can no longer sign in.")
        return
    address = arguments.address or phone.local_address()
    project = set_up(arguments.yes)
    state_path = directory / "phone.json"
    identity = ensure_identity(PHONE, "Branch Atlas (phone)", project, read_json(state_path))
    port = arguments.port or read_json(state_path).get("port") or phone.DEFAULT_PORT
    write_private_json(state_path, {**identity, "project": project, "port": port})
    fingerprint = phone.ensure_certificate(directory)
    phone.start(directory)
    link = phone.connection_link(
        address=address,
        port=port,
        project=project,
        credential=identity["credential"],
        fingerprint=fingerprint,
    )
    phone.show(link, address, port)


def parse_arguments(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        prog="branch-atlas",
        description="See and integrate the branches of the git repository in this directory.",
    )
    parser.add_argument("--yes", action="store_true", help="set up without asking")
    parser.add_argument("--no-open", action="store_true", help="set up, but do not open the app")
    parser.set_defaults(run=open_desktop)
    commands = parser.add_subparsers(metavar="")
    phone_parser = commands.add_parser("phone", help="show the code that connects the Android app")
    # SUPPRESS, or the default here would undo a --yes given before the command.
    phone_parser.add_argument(
        "--yes", action="store_true", default=argparse.SUPPRESS, help="set up without asking"
    )
    phone_parser.add_argument(
        "--address", help="address of this computer for the phone, such as a VPN address"
    )
    phone_parser.add_argument("--port", type=int, help=f"port to use (default {phone.DEFAULT_PORT})")
    phone_parser.add_argument(
        "--disconnect", action="store_true", help="cut the phone off, for example when it is lost"
    )
    phone_parser.set_defaults(run=connect_phone)
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    arguments = parse_arguments(sys.argv[1:] if argv is None else argv)
    try:
        installed = installation.install(PACKAGE_ROOT)
        if installed != PACKAGE_ROOT:
            # Go on in the installed copy: the pack is read from where it lies.
            launcher = str(installed / "launcher" / Path(__file__).name)
            os.execv(sys.executable, [sys.executable, launcher, *(argv or sys.argv[1:])])
        arguments.run(arguments)
    except (SetupError, phone.PhoneError, OSError) as error:
        print(error, file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130
    return 0


if __name__ == "__main__":
    sys.exit(main())
