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

"""What gets through the gateway, over real TLS to a stand-in for the server."""

import asyncio
import contextlib
import hashlib
import base64
import json
import ssl

import gateway
import phone
import pytest
from websockets.asyncio.client import connect
from websockets.asyncio.server import serve
from websockets.exceptions import ConnectionClosed
from websockets.http11 import Response
from websockets.datastructures import Headers

SIGN_IN = {"type": "auth", "addon_token": "good"}


@contextlib.asynccontextmanager
async def running(tmp_path):
    received = []

    async def handle(connection):
        async for raw in connection:
            received.append(json.loads(raw))
            await connection.send(raw)

    def discovery(connection, request):
        if request.path == "/api":
            body = b'{"service": "artalized"}'
            return Response(200, "OK", Headers({"Content-Length": str(len(body))}), body)
        return None

    fingerprint = phone.ensure_certificate(tmp_path)
    async with serve(handle, "127.0.0.1", 0, process_request=discovery) as server:
        upstream = f"ws://127.0.0.1:{server.sockets[0].getsockname()[1]}"
        proxy = await gateway.start(upstream, 0, tmp_path / "gateway.pem", host="127.0.0.1")
        try:
            port = proxy.sockets[0].getsockname()[1]
            yield port, received, fingerprint
        finally:
            proxy.close()
            await proxy.wait_closed()


def untrusting():
    context = ssl.create_default_context()
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    return context


def dial(port):
    return connect(f"wss://127.0.0.1:{port}", ssl=untrusting(), proxy=None)


def test_an_add_on_sign_in_and_its_requests_pass(tmp_path):
    async def scenario():
        async with running(tmp_path) as (port, received, fingerprint):
            async with dial(port) as client:
                der = client.transport.get_extra_info("ssl_object").getpeercert(True)
                digest = base64.urlsafe_b64encode(hashlib.sha256(der).digest())
                assert digest.decode().rstrip("=") == fingerprint
                await client.send(json.dumps({**SIGN_IN, "id_token": "smuggled"}))
                assert json.loads(await client.recv()) == SIGN_IN
                await client.send(json.dumps({"type": "pack.query"}))
                assert json.loads(await client.recv()) == {"type": "pack.query"}
            assert received == [SIGN_IN, {"type": "pack.query"}]

    asyncio.run(scenario())


@pytest.mark.parametrize(
    "first",
    [
        # The server takes a sign-in without a token from this computer as the owner.
        '{"type": "auth"}',
        '{"type": "auth", "id_token": "x"}',
        '{"type": "auth", "addon_token": ""}',
        '{"type": "auth", "addon_token": null}',
        '{"type": "auth", "addon_token": "good", "addon_token": null}',
        '{"type": "resume", "session_token": "x"}',
        '{"type": "list_projects"}',
        "[]",
        "not json",
    ],
)
def test_nothing_else_reaches_the_server_first(tmp_path, first):
    async def scenario():
        async with running(tmp_path) as (port, received, _):
            async with dial(port) as client:
                await client.send(first)
                with pytest.raises(ConnectionClosed):
                    await client.recv()
            assert received == []

    asyncio.run(scenario())


@pytest.mark.parametrize("verb", ["auth", "resume"])
def test_a_signed_in_phone_cannot_become_someone_else(tmp_path, verb):
    async def scenario():
        async with running(tmp_path) as (port, received, _):
            async with dial(port) as client:
                await client.send(json.dumps(SIGN_IN))
                await client.recv()
                await client.send('{"type": "ok", "type": "%s"}' % verb)
                with pytest.raises(ConnectionClosed):
                    await client.recv()
            assert received == [SIGN_IN]

    asyncio.run(scenario())


def test_discovery_is_served_without_a_sign_in(tmp_path):
    async def scenario():
        async with running(tmp_path) as (port, _, _):
            reader, writer = await asyncio.open_connection(
                "127.0.0.1", port, ssl=untrusting()
            )
            writer.write(b"GET /api HTTP/1.1\r\nHost: x\r\n\r\n")
            answer = await reader.read()
            writer.close()
            assert answer.endswith(b'{"service": "artalized"}')

    asyncio.run(scenario())
