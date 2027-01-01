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

"""Connect the Android app: the certificate, the code and the gateway process."""

from __future__ import annotations

import base64
import datetime
import hashlib
import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import time
from pathlib import Path
from urllib.parse import urlencode

import segno
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID

DEFAULT_PORT = 8766
GATEWAY = Path(__file__).resolve().parent / "gateway.py"
SERVICE = "branch-atlas-phone.service"
CERTIFICATE_DAYS = 3650
START_SECONDS = 15

WSL_HELP = """\
This is WSL, and Windows does not pass connections from your phone on to it.
Turn that on once:
  1. Put these two lines in the file .wslconfig in your Windows user folder:
         [wsl2]
         networkingMode=mirrored
  2. In PowerShell as administrator, let the phone through:
         New-NetFirewallHyperVRule -Name BranchAtlas -DisplayName "Branch Atlas" `
             -Direction Inbound -Protocol TCP -LocalPorts 8766 `
             -VMCreatorId '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}'
  3. Run `wsl --shutdown`, open WSL again and repeat this command."""


class PhoneError(Exception):
    """Something that keeps the phone from connecting, worded for the user."""


def local_address() -> str:
    """Return the address of this computer in the local network."""
    if wsl_is_isolated():
        raise PhoneError(WSL_HELP)
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
        try:
            # Picks the outgoing interface. A datagram socket sends nothing here.
            probe.connect(("192.0.2.1", 9))
            address = probe.getsockname()[0]
        except OSError:
            address = "127.0.0.1"
    if address.startswith("127."):
        raise PhoneError("This computer is not in a network. Connect it to the same Wi-Fi as the phone.")
    return address


def wsl_is_isolated() -> bool:
    if "WSL_DISTRO_NAME" not in os.environ:
        return False
    if shutil.which("wslinfo") is None:
        return True
    mode = subprocess.run(
        ["wslinfo", "--networking-mode"], capture_output=True, text=True, check=False
    )
    return mode.stdout.strip() != "mirrored"


def ensure_certificate(directory: Path) -> str:
    """Create the certificate of this computer once; return its fingerprint.

    The code carries the fingerprint, and the app accepts this certificate and
    no other. That is stronger than a public authority and needs no domain.
    """
    path = directory / "gateway.pem"
    if not path.is_file():
        key = ec.generate_private_key(ec.SECP256R1())
        name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "Branch Atlas")])
        now = datetime.datetime.now(datetime.timezone.utc)
        certificate = (
            x509.CertificateBuilder()
            .subject_name(name)
            .issuer_name(name)
            .public_key(key.public_key())
            .serial_number(x509.random_serial_number())
            .not_valid_before(now - datetime.timedelta(days=1))
            .not_valid_after(now + datetime.timedelta(days=CERTIFICATE_DAYS))
            .sign(key, hashes.SHA256())
        )
        content = key.private_bytes(
            serialization.Encoding.PEM,
            serialization.PrivateFormat.PKCS8,
            serialization.NoEncryption(),
        ) + certificate.public_bytes(serialization.Encoding.PEM)
        temporary = path.with_name(f".{path.name}.{os.getpid()}")
        descriptor = os.open(temporary, os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600)
        with os.fdopen(descriptor, "wb") as handle:
            handle.write(content)
        os.replace(temporary, path)
    certificate = x509.load_pem_x509_certificate(path.read_bytes())
    digest = hashlib.sha256(certificate.public_bytes(serialization.Encoding.DER)).digest()
    return base64.urlsafe_b64encode(digest).decode().rstrip("=")


def connection_link(
    *, address: str, port: int, project: str, credential: str, fingerprint: str
) -> str:
    """Return what the code holds. app/lib/data/connection_link.dart reads it."""
    host = f"[{address}]" if ":" in address else address
    return "branch-atlas:connect?" + urlencode(
        {
            "server": f"wss://{host}:{port}",
            "project": project,
            "credential": credential,
            "certificate": fingerprint,
        }
    )


def show(link: str, address: str, port: int) -> None:
    print()
    segno.make(link, error="l").terminal(out=sys.stdout, compact=True)
    print("Open Branch Atlas on your phone, tap Scan code and point it here.")
    print(f"The phone reaches this computer at {address}, port {port}, so both have to be in")
    print("the same network. The code signs in to your server: do not share a picture of it.")


def start(directory: Path) -> None:
    """Run the gateway as a user service, or in the background without one."""
    stop(directory)
    port = json.loads((directory / "phone.json").read_text())["port"]
    if port_is_open(port):
        raise PhoneError(f"Port {port} is in use. Choose another one with --port.")
    if not (start_service(directory) and wait_for_port(port)):
        start_process(directory)
        if not wait_for_port(port):
            raise PhoneError(
                f"The connection for the phone did not start. See {directory / 'phone.log'}."
            )


def resume(directory: Path) -> None:
    """Start the gateway again after a restart, once a phone was connected."""
    state = directory / "phone.json"
    if state.is_file() and not port_is_open(json.loads(state.read_text())["port"]):
        try:
            start(directory)
        except PhoneError as error:
            print(error, file=sys.stderr)


def stop(directory: Path) -> None:
    if shutil.which("systemctl"):
        systemctl("disable", "--now", SERVICE)
        service_path().unlink(missing_ok=True)
    pid_path = directory / "phone.pid"
    try:
        pid = int(pid_path.read_text())
        command = Path(f"/proc/{pid}/cmdline").read_bytes()
        # The number may belong to another program by now.
        if str(GATEWAY).encode() in command:
            os.kill(pid, signal.SIGTERM)
            for _ in range(50):
                if not Path(f"/proc/{pid}").exists():
                    break
                time.sleep(0.1)
    except (OSError, ValueError):
        pass
    pid_path.unlink(missing_ok=True)


def service_path() -> Path:
    base = os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config"
    return Path(base) / "systemd/user" / SERVICE


def start_service(directory: Path) -> bool:
    if shutil.which("systemctl") is None or systemctl("show-environment") != 0:
        return False
    path = service_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    command = " ".join(f'"{part}"' for part in gateway_command(directory))
    path.write_text(
        "[Unit]\nDescription=Branch Atlas connection for the phone\n\n"
        f"[Service]\nExecStart={command}\nRestart=on-failure\nRestartSec=5\n\n"
        "[Install]\nWantedBy=default.target\n"
    )
    systemctl("daemon-reload")
    return systemctl("enable", "--now", SERVICE) == 0


def start_process(directory: Path) -> None:
    with (directory / "phone.log").open("ab") as output:
        process = subprocess.Popen(
            gateway_command(directory),
            stdin=subprocess.DEVNULL,
            stdout=output,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )
    (directory / "phone.pid").write_text(str(process.pid))


def gateway_command(directory: Path) -> list[str]:
    return [sys.executable, str(GATEWAY), str(directory)]


def systemctl(*arguments: str) -> int:
    return subprocess.run(
        ["systemctl", "--user", *arguments], capture_output=True, check=False
    ).returncode


def port_is_open(port: int) -> bool:
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=1):
            return True
    except OSError:
        return False


def wait_for_port(port: int) -> bool:
    deadline = time.monotonic() + START_SECONDS
    while time.monotonic() < deadline:
        if port_is_open(port):
            return True
        time.sleep(0.2)
    return False
