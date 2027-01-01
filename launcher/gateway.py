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

"""Let a phone in the local network reach the Artalized server on this computer.

The server listens on this computer only, and it trusts a caller from this
computer as the owner. A plain port forward would therefore make everyone in the
network the owner. This gateway passes on one thing: a connection that signs in
with an add-on credential, and nothing that could change who it is afterwards.
What the add-on may do is for the server to decide.

Usage: gateway.py <configuration directory>
"""

from __future__ import annotations

import asyncio
import json
import logging
import ssl
import sys
import urllib.request
from http import HTTPStatus
from pathlib import Path
from typing import Any

from websockets.asyncio.client import connect
from websockets.asyncio.server import Server, ServerConnection, serve
from websockets.datastructures import Headers
from websockets.exceptions import ConnectionClosed
from websockets.http11 import Request, Response

SIGN_IN_SECONDS = 10
MAXIMUM_WAITING = 32
# The verbs that decide who a connection is. The server takes them at any time.
IDENTITY_VERBS = {"auth", "resume"}
POLICY_VIOLATION = 1008
TRY_AGAIN_LATER = 1013

_CLOSING_ERRORS = (ConnectionClosed, OSError, asyncio.TimeoutError)


class Gateway:
    def __init__(self, upstream: str) -> None:
        self.upstream = upstream.rstrip("/")
        self._waiting = 0

    async def answer_discovery(
        self, connection: ServerConnection, request: Request
    ) -> Response | None:
        """Serve `GET /api`, which holds no secret, and leave the rest to the socket."""
        if request.path != "/api":
            return None
        try:
            body = await asyncio.to_thread(self._read_discovery)
        except OSError:
            return connection.respond(HTTPStatus.BAD_GATEWAY, "The Artalized server is not running.\n")
        headers = Headers(
            {
                "Content-Type": "application/json",
                "Content-Length": str(len(body)),
                "Connection": "close",
            }
        )
        return Response(HTTPStatus.OK, "OK", headers, body)

    def _read_discovery(self) -> bytes:
        url = self.upstream.replace("ws", "http", 1) + "/api"
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        with opener.open(url, timeout=5) as answer:
            return answer.read()

    async def handle(self, phone: ServerConnection) -> None:
        if self._waiting >= MAXIMUM_WAITING:
            await phone.close(TRY_AGAIN_LATER)
            return
        self._waiting += 1
        try:
            token = sign_in_token(await asyncio.wait_for(phone.recv(), SIGN_IN_SECONDS))
        except _CLOSING_ERRORS:
            token = None
        finally:
            self._waiting -= 1
        if token is None:
            await phone.close(POLICY_VIOLATION, "sign in with an add-on credential")
            return
        try:
            async with connect(self.upstream, proxy=None, max_size=None) as server:
                # Written here, so that nothing else the phone sent gets through.
                await server.send(json.dumps({"type": "auth", "addon_token": token}))
                await self._relay(phone, server)
        except _CLOSING_ERRORS:
            await phone.close(TRY_AGAIN_LATER)

    async def _relay(self, phone: ServerConnection, server: Any) -> None:
        async def to_server() -> None:
            async for raw in phone:
                message = decode(raw)
                if message is None or message.get("type") in IDENTITY_VERBS:
                    await phone.close(POLICY_VIOLATION)
                    return
                # Encoded again, so that the server reads what was checked here.
                await server.send(json.dumps(message))

        async def to_phone() -> None:
            async for raw in server:
                await phone.send(raw)

        tasks = [asyncio.create_task(to_server()), asyncio.create_task(to_phone())]
        _, pending = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
        for task in pending:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)


def decode(raw: str | bytes) -> dict[str, Any] | None:
    try:
        message = json.loads(raw)
    except (ValueError, RecursionError):
        return None
    return message if isinstance(message, dict) else None


def sign_in_token(raw: str | bytes) -> str | None:
    """Return the credential of an add-on sign-in, or None for anything else."""
    message = decode(raw)
    if message is None or message.get("type") != "auth":
        return None
    token = message.get("addon_token")
    return token if isinstance(token, str) and token else None


async def start(upstream: str, port: int, certificate: Path, host: str | None = None) -> Server:
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.minimum_version = ssl.TLSVersion.TLSv1_2
    tls.load_cert_chain(certificate)
    gateway = Gateway(upstream)
    return await serve(
        gateway.handle,
        host,
        port,
        ssl=tls,
        process_request=gateway.answer_discovery,
    )


async def run(directory: Path) -> None:
    state = json.loads((directory / "phone.json").read_text(encoding="utf-8"))
    server = await start(state["server"], state["port"], directory / "gateway.pem")
    await server.serve_forever()


if __name__ == "__main__":
    # Scans and broken connections are normal on an open port, not news.
    logging.basicConfig(level=logging.WARNING)
    logging.getLogger("websockets").setLevel(logging.CRITICAL)
    try:
        asyncio.run(run(Path(sys.argv[1])))
    except KeyboardInterrupt:
        pass
