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

"""Opt-in real-server verification of the reconciled add-on surfaces (TC-006).

Drives the published contract against a running Artalized server (stood up per
the platform's add-on developer guide with ``--dev-identities`` on loopback):

- TC-006a discovery: ``GET /api`` advertises the version and auth modes, and
  the client's major-match rule accepts it.
- TC-006b registration: ``addon_register`` with ``addon/manifest.json`` is
  accepted (no ``invalid_manifest`` / ``incompatible_api_major``).
- TC-006c credential: the registration reply yields the credential exactly
  once; it is held in memory and never printed.
- TC-006d connect: ``auth`` with the credential answers ``auth_ok`` with
  ``principal: "addon"``; an invalid credential answers ``auth_error`` /
  ``invalid_addon_credential`` and is not retried.
- TC-006e denial: a grantable verb is denied ``error`` / ``not_authorized``
  before any grant and admitted on the same open connection after the operator
  grants the capability.

Given ``--workspace``, it also drives the whole read path against the branch-ops
pack installed in that workspace and the real git repository underneath it:

- TC-006f project: the workspace registers as a project with the pack installed.
- TC-006g query: ``branch-graph``, ``commits`` and ``config`` are served as
  addressed ``pack.query.result`` envelopes carrying server-normalized records.
- TC-006h refusal: a capability invoked with the other kind's verb is
  ``capability_kind_mismatch``.
- TC-006i refusal: a non-empty ``params`` on ``pack.subscribe`` is
  ``invalid_params``.
- TC-006j subscribe: ``pack.subscribed``, then an initial full-result frame,
  then a further identical-shape frame once the repository's refs change, then
  release on ``pack.unsubscribe``.

It then drives the pack's whole write path against the same installed pack and
the same real repository:

- TC-006k discovery: ``list_pipelines`` carries all pack pipelines, resolved by
  their pack provenance and their pack address rather than by any
  namespaced name, and each is triggerable by its registration id.
- TC-006l refusal: a ``trigger_pipeline`` whose inputs do not satisfy the
  pipeline's declaration answers ``error`` / ``invalid_input`` and creates no
  run.
- TC-006m autonomous integrate: a run whose reviewed confidence clears the
  pack's threshold completes with no human turn and lands the resolved
  integration in the repository.
- TC-006n autonomous update: the same, in the reverse direction, through the
  same prefab set.
- TC-006o escalation: a below-threshold review suspends the run on the
  interactive node, the request carries its decision options, the branches are
  unchanged while it is outstanding, and the run ends strictly on the answer
  given through ``hitl.respond.message`` / ``hitl.respond.accept`` -- with no
  silent rollback and no repository write. A second escalated run answered with
  `proceed` completes and lands the integration.
- TC-006y no approval: with ``approval: never`` the same below-threshold review
  raises no human turn, and a branch that is open in a linked worktree is
  updated there.
- TC-006z clean-up: a merged branch is deleted, and one that is open in a
  worktree stays.

With ``--emit-client-config`` it also hands the resolved connection to the
client-side stage (``app/tool/verify_live_client.dart``), which drives this same
server through the Flutter client's own bindings (TC-006p..TC-006s).

Not part of the default hermetic ``flutter test`` suite. Requires the
``websockets`` package (present in the platform server's environment; run via
``uv run --project <artalized>/server``). Exits 0 iff every check passes.
"""

import argparse
import asyncio
import json
import subprocess
import sys
import urllib.request
from pathlib import Path
from typing import Any

import websockets

OWNER_TOKEN = "demo-owner-token"
PACK_NAME = "branch-ops"
PIPELINE_IDS = {"integrate", "update", "clean-up"}

# The provenance every pipeline this pack ships declares, and the pack address
# they register under. Together they are how the add-on finds its own
# pipelines: the platform resolves a pipeline only by its registration id, so a
# namespaced name is never the address.
PIPELINE_PACK = "branch-atlas/branch-ops"
PIPELINE_ADDRESS_PREFIX = f"{PACK_NAME}:pipelines/"

# The binding profiles the pack ships. `mock` reviews above the pack's
# threshold, so a run on it takes the autonomous path; `escalate` reviews below
# it, so a run on it always reaches the interactive node. Both drive the real
# script nodes -- only the LLM node is substituted.
AUTONOMOUS_PROFILE = "mock"
ESCALATION_PROFILE = "escalate"

TERMINAL_RUN_STATUSES = {"completed", "failed", "cancelled"}

# Frames the server pushes without being asked. They are read deliberately where
# they are the subject of a check, and skipped everywhere a reply is awaited.
PUSH_FRAME_TYPES = {
    "hitl.pending",
    "run_state_changed",
    "node_run_state_changed",
    "node.output_chunk",
    "pack.update",
}

# The wire version of the pack-capability verb family the client is built
# against; every request names it and every reply and pushed frame echoes it.
PACK_CAPABILITY_API_VERSION = 1

# The read-model fields the client decodes, pinned so a served payload that
# drifts from the contract fails here rather than in the app.
BRANCH_FIELDS = {"id", "name", "type", "parentId", "ahead", "behind", "strategy", "merged", "keptBecause"}
COMMIT_FIELDS = {"hash", "message", "author", "mins", "onParent"}

# A reply or the subscription's own snapshot arrives immediately; a watch-driven
# update waits on the server's watch poll, so it gets the longer budget.
FRAME_TIMEOUT_SECONDS = 30.0
WATCH_TIMEOUT_SECONDS = 60.0

# A supervised run spawns a subprocess per node and a scripted agent for the
# review, so it is budgeted in minutes rather than seconds.
RUN_TIMEOUT_SECONDS = 300.0
REPLAY_TIMEOUT_SECONDS = 3
RUN_POLL_SECONDS = 1.0

_failures: list[str] = []


def check(name: str, condition: bool, detail: str = "") -> None:
    """Record and print one PASS/FAIL line."""
    status = "PASS" if condition else "FAIL"
    suffix = f" — {detail}" if detail and not condition else ""
    print(f"{status}  {name}{suffix}")
    if not condition:
        _failures.append(name)


async def send_recv(ws: Any, message: dict[str, Any]) -> dict[str, Any]:
    """Send one request envelope and decode the reply, skipping pushed frames.

    A live run broadcasts state to every authenticated connection, so an
    unsolicited frame can land between a request and its answer. Skipping the
    push types here keeps request and reply paired on a connection that is also
    receiving them.
    """
    await ws.send(json.dumps(message))
    while True:
        frame = json.loads(await ws.recv())
        if frame.get("type") not in PUSH_FRAME_TYPES:
            return frame


async def request(ws: Any, message: dict[str, Any], expected: str) -> dict[str, Any]:
    """Send one request and return its *expected* reply, or the error refusing it.

    Stronger than :func:`send_recv`, and used by the write path, where several
    request/reply exchanges share a connection with a live run's broadcasts: the
    reply is matched by type, so a frame left over from an earlier exchange
    cannot be mistaken for this one's answer.
    """
    await ws.send(json.dumps(message))
    deadline = asyncio.get_running_loop().time() + FRAME_TIMEOUT_SECONDS
    while True:
        remaining = deadline - asyncio.get_running_loop().time()
        if remaining <= 0:
            return {"type": "error", "code": "no_reply", "message": f"no {expected}"}
        try:
            frame = json.loads(await asyncio.wait_for(ws.recv(), timeout=remaining))
        except asyncio.TimeoutError:
            return {"type": "error", "code": "no_reply", "message": f"no {expected}"}
        if frame.get("type") in (expected, "error"):
            return frame


def discovery_url_for(ws_url: str) -> str:
    """Derive the discovery URL exactly as the client does: same host and
    port, https for wss (http for the loopback ws development case), /api."""
    scheme, rest = ws_url.split("://", 1)
    host = rest.split("/", 1)[0]
    http_scheme = "https" if scheme == "wss" else "http"
    return f"{http_scheme}://{host}/api"


async def run(
    ws_url: str,
    manifest_path: Path,
    workspace: Path | None = None,
    client_config: Path | None = None,
) -> int:
    manifest: dict[str, Any] = json.loads(manifest_path.read_text())

    # TC-006a — pre-authentication discovery.
    with urllib.request.urlopen(discovery_url_for(ws_url)) as response:
        document = json.loads(response.read())
    check("TC-006a discovery: served over plain HTTP at /api", True)
    check(
        "TC-006a discovery: advertises public_api_version and major",
        isinstance(document.get("public_api_version"), str)
        and isinstance(document.get("public_api_major"), int),
        json.dumps(document),
    )
    check(
        "TC-006a discovery: connection auth is dev-identities",
        document.get("authentication", {}).get("connection") == "dev-identities",
        json.dumps(document.get("authentication")),
    )
    check(
        "TC-006a discovery: addon auth is registration-token",
        document.get("authentication", {}).get("addon") == "registration-token",
    )
    check(
        "TC-006a discovery: major-match rule accepts the advertised major",
        document.get("public_api_major") == manifest["api_major"],
        f"server major {document.get('public_api_major')} vs pinned {manifest['api_major']}",
    )

    # TC-006b — registration with the manifest (owner action; on a
    # dev-identities loopback server the fixture owner is the operator).
    async with websockets.connect(ws_url) as owner:
        owner_auth = await send_recv(owner, {"type": "auth", "id_token": OWNER_TOKEN})
        check(
            "TC-006b registration: fixture owner authenticates",
            owner_auth.get("type") == "auth_ok",
            json.dumps(owner_auth),
        )
        registered = await send_recv(
            owner,
            {
                "type": "addon_register",
                "identity": manifest["addon"],
                "label": manifest["name"],
                "manifest": manifest,
            },
        )
        check(
            "TC-006b registration: manifest accepted (addon_registered)",
            registered.get("type") == "addon_registered",
            json.dumps({k: v for k, v in registered.items() if k != "credential"}),
        )
        check(
            "TC-006b registration: no invalid_manifest / incompatible_api_major",
            registered.get("code") not in {"invalid_manifest", "incompatible_api_major"},
        )

        # TC-006c — the credential is shown exactly once in the reply; held in
        # memory only, never printed.
        credential = registered.get("credential")
        check(
            "TC-006c credential: issued once in the registration reply",
            isinstance(credential, str) and len(credential) > 0,
        )

        # TC-006d — authenticated connect with the credential; invalid
        # credential is the terminal auth_error, presented exactly once.
        async with websockets.connect(ws_url) as addon:
            addon_auth = await send_recv(addon, {"type": "auth", "addon_token": credential})
            check(
                "TC-006d connect: auth_ok with principal addon",
                addon_auth.get("type") == "auth_ok"
                and addon_auth.get("principal") == "addon"
                and addon_auth.get("user_id") == f"addon:{manifest['addon']}",
                json.dumps(addon_auth),
            )

            # TC-006e — deny-by-default before any grant, admitted on the SAME
            # open connection after the operator grants the capability.
            denied = await send_recv(addon, {"type": "list_projects"})
            check(
                "TC-006e denial: grant-less verb denied error/not_authorized",
                denied.get("type") == "error"
                and denied.get("code") == "not_authorized"
                and denied.get("reason") == "capability_not_granted",
                json.dumps(denied),
            )
            granted = await send_recv(
                owner,
                {
                    "type": "addon_grant_add",
                    "identity": manifest["addon"],
                    "capability": "read",
                    "scope": "*",
                },
            )
            check(
                "TC-006e grant: operator grants read on *",
                granted.get("type") == "addon_grant_added",
                json.dumps(granted),
            )
            allowed = await send_recv(addon, {"type": "list_projects"})
            check(
                "TC-006e admission: same connection admitted after the grant",
                allowed.get("type") == "projects_list",
                json.dumps(allowed),
            )

    async with websockets.connect(ws_url) as impostor:
        bogus_auth = await send_recv(
            impostor, {"type": "auth", "addon_token": "not-a-real-credential"}
        )
        check(
            "TC-006d rejection: invalid credential answers "
            "auth_error/invalid_addon_credential",
            bogus_auth.get("type") == "auth_error"
            and bogus_auth.get("code") == "invalid_addon_credential",
            json.dumps(bogus_auth),
        )

    if workspace is not None:
        project_id = await register_project(ws_url, workspace)
        if project_id is not None:
            await install_pack_into_project(ws_url, project_id)
            await verify_pack_read_path(ws_url, credential, workspace, project_id)
            await verify_pack_write_path(
                ws_url, credential, workspace, project_id, manifest["addon"]
            )
            if client_config is not None:
                # Hand the resolved connection over to the client-side stage so
                # the Flutter client drives this same server through its own
                # bindings rather than a second harness restating the wire.
                #
                # The owner token and the add-on identity ride along because the
                # revocation checks are owner actions that have to be
                # interleaved with client-side requests: a grant revoked between
                # two requests on one open client connection cannot be staged
                # from a process that already exited. It is the loopback
                # dev-identities fixture token, resolved from the harness
                # constant rather than from any tracked configuration.
                client_config.write_text(
                    json.dumps(
                        {
                            "url": ws_url,
                            "credential": credential,
                            "project_id": project_id,
                            "owner_token": OWNER_TOKEN,
                            "addon_identity": manifest["addon"],
                        },
                        indent=2,
                    )
                    + "\n"
                )

    print()
    if _failures:
        print(f"RESULT: {len(_failures)} FAILURE(S): {_failures}")
        return 1
    print("RESULT: ALL PASS")
    return 0


def pack_query(project_id: str, capability: str, params: dict | None = None) -> dict:
    """The `pack.query` request the client sends, addressed by the published triple."""
    request = {
        "type": "pack.query",
        "api_version": PACK_CAPABILITY_API_VERSION,
        "project_id": project_id,
        "pack": PACK_NAME,
        "capability": capability,
    }
    if params is not None:
        request["params"] = params
    return request


def envelope_is_addressed(frame: dict, frame_type: str, capability: str) -> bool:
    """Whether a reply or pushed frame carries the published addressing triple."""
    return (
        frame.get("type") == frame_type
        and frame.get("api_version") == PACK_CAPABILITY_API_VERSION
        and frame.get("pack") == PACK_NAME
        and frame.get("capability") == capability
    )


def branch_is_normalized(branch: Any) -> bool:
    """Whether one branch record carries the read model the client decodes."""
    return (
        isinstance(branch, dict)
        and set(branch) == BRANCH_FIELDS
        and isinstance(branch["id"], str)
        and isinstance(branch["name"], str)
        and isinstance(branch["type"], str)
        and isinstance(branch["parentId"], (str, type(None)))
        and isinstance(branch["ahead"], int)
        and isinstance(branch["behind"], int)
        and isinstance(branch["strategy"], (str, type(None)))
    )


def commit_is_normalized(commit: Any) -> bool:
    """Whether one commit record carries the read model the client decodes."""
    return (
        isinstance(commit, dict)
        and set(commit) == COMMIT_FIELDS
        and isinstance(commit["hash"], str)
        and isinstance(commit["message"], str)
        and isinstance(commit["author"], str)
        and isinstance(commit["mins"], int)
        and isinstance(commit["onParent"], bool)
    )


async def await_terminal_run_state(ws: Any, timeout: float) -> dict | None:
    """Return the `run_state_changed` frame carrying a terminal status.

    A run-scope subscription replays the transitions the run already made, so a
    plain "next `run_state_changed`" wait would return a `pending`/`running`
    frame. Only the terminal frame carries the failure taxonomy the recovered
    `runs.get` route is compared against.
    """
    deadline = asyncio.get_running_loop().time() + timeout
    while True:
        remaining = deadline - asyncio.get_running_loop().time()
        if remaining <= 0:
            return None
        frame = await await_frame(ws, "run_state_changed", remaining)
        if frame is None:
            return None
        if frame.get("status") in TERMINAL_RUN_STATUSES:
            return frame


async def await_frame(ws: Any, frame_type: str, timeout: float) -> dict | None:
    """Return the next frame of *frame_type*, or None once *timeout* elapses."""
    deadline = asyncio.get_running_loop().time() + timeout
    while True:
        remaining = deadline - asyncio.get_running_loop().time()
        if remaining <= 0:
            return None
        try:
            frame = json.loads(await asyncio.wait_for(ws.recv(), timeout=remaining))
        except asyncio.TimeoutError:
            return None
        if frame.get("type") == frame_type:
            return frame


def add_branch(workspace: Path, branch: str, base: str) -> None:
    """Move the repository's refs, which is what the subscribe watch fires on."""
    subprocess.run(
        ["git", "-C", str(workspace), "branch", branch, base],
        check=True,
        capture_output=True,
        text=True,
    )


async def register_project(ws_url: str, workspace: Path) -> str | None:
    """Register the verification workspace as a project and return its id."""
    async with websockets.connect(ws_url) as owner:
        await send_recv(owner, {"type": "auth", "id_token": OWNER_TOKEN})
        added = await send_recv(
            owner,
            {
                "type": "add_project",
                "name": "branch-atlas-verification",
                "workspace_path": str(workspace),
            },
        )
    check(
        "TC-006f project: verification workspace registered",
        added.get("type") == "project_added",
        json.dumps(added),
    )
    return added.get("id")


async def install_pack_into_project(ws_url: str, project_id: str) -> None:
    """Install the pack through the server, which registers the pipelines it ships.

    A pack declares no pipelines: its own `pipelines/` directory is the
    whole index, and the engine reconciles it against its registry on install.
    Reaching a registered pipeline here is therefore the evidence that all
    pipelines register on pack install, with no Artalized core change.
    """
    async with websockets.connect(ws_url) as owner:
        await send_recv(owner, {"type": "auth", "id_token": OWNER_TOKEN})
        # As the branch-atlas command does: without it, every pipeline of the pack is refused.
        granted = await request(
            owner,
            {"type": "pack_grant_add", "capability": "oauth_session", "pack": PACK_NAME},
            "pack_grant_added",
        )
        check(
            "TC-006k permission: the pack may use the Claude login",
            granted.get("type") == "pack_grant_added",
            json.dumps(granted),
        )
        installed = await request(
            owner,
            {
                "type": "install_packs",
                "project_id": project_id,
                "packs": [PACK_NAME],
            },
            "packs_installed",
        )
    check(
        "TC-006k install: all pipelines register on pack install",
        installed.get("type") == "packs_installed"
        and installed.get("pipelines_registered") == len(PIPELINE_IDS)
        and not installed.get("pipeline_errors"),
        json.dumps(installed),
    )
    # The engine's own startup validator answers here, so a definition it would
    # refuse is named once instead of failing every run below.
    readiness = [
        entry
        for entry in installed.get("pipeline_readiness", [])
        if entry.get("pack") == PACK_NAME
    ]
    check(
        "TC-006k readiness: the engine would start all pipelines",
        len(readiness) == len(PIPELINE_IDS) and all(entry["ready"] for entry in readiness),
        json.dumps(readiness),
    )


async def verify_pack_read_path(ws_url: str, credential: str, workspace: Path, project_id: str) -> None:
    """Drive the whole read path against the installed pack and a real repository.

    The workspace already references the pack: the harness declared it through the
    pack's `install.sh`, so reaching a served result here is the evidence that the
    declaration works with no Artalized core change.
    """
    async with websockets.connect(ws_url) as addon:
        await send_recv(addon, {"type": "auth", "addon_token": credential})

        # TC-006g -- the three query capabilities over pack.query.
        graph = await send_recv(addon, pack_query(project_id, "branch-graph"))
        branches = graph.get("result", {}).get("branches", [])
        check(
            "TC-006g branch-graph: served as an addressed pack.query.result",
            envelope_is_addressed(graph, "pack.query.result", "branch-graph"),
            json.dumps(graph),
        )
        check(
            "TC-006g branch-graph: every branch is normalized server-side",
            bool(branches) and all(branch_is_normalized(entry) for entry in branches),
            json.dumps(branches),
        )
        check(
            "TC-006g branch-graph: topology is derived, not raw names",
            any(entry["parentId"] is not None for entry in branches)
            and any(entry["strategy"] is not None for entry in branches),
            json.dumps(branches),
        )

        branch_id = next(
            (entry["id"] for entry in branches if entry["parentId"] is not None),
            branches[0]["id"] if branches else "master",
        )
        commits = await send_recv(
            addon, pack_query(project_id, "commits", {"branchId": branch_id})
        )
        commit_list = commits.get("result", {}).get("commits", [])
        check(
            "TC-006g commits: served for the requested branchId",
            envelope_is_addressed(commits, "pack.query.result", "commits")
            and commits.get("result", {}).get("branchId") == branch_id,
            json.dumps(commits),
        )
        check(
            "TC-006g commits: every commit is normalized server-side",
            bool(commit_list)
            and all(commit_is_normalized(entry) for entry in commit_list),
            json.dumps(commit_list),
        )

        config = await send_recv(addon, pack_query(project_id, "config"))
        check(
            "TC-006g config: served with the client's label and rendering hints",
            envelope_is_addressed(config, "pack.query.result", "config")
            and set(config.get("result", {})) >= {"repoLabel", "root", "strategyLabels"},
            json.dumps(config),
        )

        # TC-006h -- a capability invoked with the other kind's verb is refused.
        mismatch = await send_recv(
            addon,
            {
                "type": "pack.subscribe",
                "api_version": PACK_CAPABILITY_API_VERSION,
                "project_id": project_id,
                "pack": PACK_NAME,
                "capability": "branch-graph",
            },
        )
        check(
            "TC-006h refusal: query capability subscribed to is "
            "capability_kind_mismatch",
            mismatch.get("type") == "error"
            and mismatch.get("code") == "capability_kind_mismatch",
            json.dumps(mismatch),
        )
        live_as_query = await send_recv(
            addon, pack_query(project_id, "branch-graph-live")
        )
        check(
            "TC-006h refusal: subscribe capability queried is "
            "capability_kind_mismatch",
            live_as_query.get("type") == "error"
            and live_as_query.get("code") == "capability_kind_mismatch",
            json.dumps(live_as_query),
        )

        # TC-006i -- a subscribe capability is parameterless.
        parameterized = await send_recv(
            addon,
            {
                "type": "pack.subscribe",
                "api_version": PACK_CAPABILITY_API_VERSION,
                "project_id": project_id,
                "pack": PACK_NAME,
                "capability": "branch-graph-live",
                "params": {"branchId": "master"},
            },
        )
        check(
            "TC-006i refusal: non-empty subscribe params is invalid_params",
            parameterized.get("type") == "error"
            and parameterized.get("code") == "invalid_params",
            json.dumps(parameterized),
        )

        # TC-006j -- acknowledgement, snapshot, then a watch-driven update.
        acknowledgement = await send_recv(
            addon,
            {
                "type": "pack.subscribe",
                "api_version": PACK_CAPABILITY_API_VERSION,
                "project_id": project_id,
                "pack": PACK_NAME,
                "capability": "branch-graph-live",
            },
        )
        check(
            "TC-006j subscribe: answered with pack.subscribed",
            envelope_is_addressed(
                acknowledgement, "pack.subscribed", "branch-graph-live"
            ),
            json.dumps(acknowledgement),
        )
        snapshot = await await_frame(addon, "pack.update", FRAME_TIMEOUT_SECONDS)
        check(
            "TC-006j subscribe: initial full-result frame follows the acknowledgement",
            snapshot is not None
            and envelope_is_addressed(snapshot, "pack.update", "branch-graph-live")
            and set(snapshot.get("result", {})) == {"branches"},
            json.dumps(snapshot),
        )

        add_branch(workspace, "task/verification", "master")
        update = await await_frame(addon, "pack.update", WATCH_TIMEOUT_SECONDS)
        check(
            "TC-006j watch: a git-ref change pushes a further frame",
            update is not None
            and any(
                entry["id"] == "task/verification"
                for entry in update.get("result", {}).get("branches", [])
            ),
            json.dumps(update),
        )
        check(
            "TC-006j watch: snapshot and update are the identical frame shape",
            snapshot is not None
            and update is not None
            and set(snapshot) == set(update)
            and set(snapshot["result"]) == set(update["result"]),
            json.dumps({"snapshot": snapshot, "update": update}),
        )

        released = await send_recv(
            addon,
            {
                "type": "pack.unsubscribe",
                "project_id": project_id,
                "pack": PACK_NAME,
                "capability": "branch-graph-live",
            },
        )
        check(
            "TC-006j unsubscribe: the feed is released",
            released.get("type") == "pack.unsubscribed",
            json.dumps(released),
        )


def run_git(directory: Path, *arguments: str) -> str:
    """Run one git command in *directory* and return what it prints."""
    return subprocess.run(
        ["git", "-C", str(directory), *arguments],
        capture_output=True,
        text=True,
        check=True,
    ).stdout.strip()


def head_of(workspace: Path, branch: str) -> str:
    """Return the commit *branch* points at, or an empty string when absent."""
    completed = subprocess.run(
        ["git", "-C", str(workspace), "rev-parse", "--verify", "--quiet", branch],
        capture_output=True,
        text=True,
        check=False,
    )
    return completed.stdout.strip() if completed.returncode == 0 else ""


def heads_of(workspace: Path, *branches: str) -> dict[str, str]:
    """Return the commit each of *branches* points at."""
    return {branch: head_of(workspace, branch) for branch in branches}


def subject_of(workspace: Path, branch: str) -> str:
    """Return the subject line of *branch*'s tip commit."""
    completed = subprocess.run(
        ["git", "-C", str(workspace), "log", "-1", "--format=%s", branch],
        capture_output=True,
        text=True,
        check=False,
    )
    return completed.stdout.strip() if completed.returncode == 0 else ""


def contains(workspace: Path, ancestor: str, descendant: str) -> bool:
    """Whether *descendant* already carries every commit of *ancestor*."""
    completed = subprocess.run(
        ["git", "-C", str(workspace), "merge-base", "--is-ancestor", ancestor, descendant],
        capture_output=True,
        text=True,
        check=False,
    )
    return completed.returncode == 0


async def grant_write_capabilities(ws_url: str, identity: str) -> None:
    """Grant the add-on the trigger and write capabilities its manifest declares.

    The read path needed only `read`; a supervised write needs `trigger` to start
    a run and `write` to answer the human turn, and each is granted by the
    operator exactly as `read` was.
    """
    async with websockets.connect(ws_url) as owner:
        await send_recv(owner, {"type": "auth", "id_token": OWNER_TOKEN})
        for capability in ("trigger", "write"):
            granted = await request(
                owner,
                {
                    "type": "addon_grant_add",
                    "identity": identity,
                    "capability": capability,
                    "scope": "*",
                },
                "addon_grant_added",
            )
            check(
                f"TC-006k grant: operator grants {capability} on *",
                granted.get("type") == "addon_grant_added",
                json.dumps(granted),
            )


def pack_pipelines(entries: list[dict]) -> dict[str, dict]:
    """Return the pack's own pipelines from a `pipelines_list`, keyed by name.

    A pipeline is recognized by the provenance the server resolved for it and by
    the pack address it registered under -- never by a namespaced name, which the
    platform does not resolve.
    """
    discovered: dict[str, dict] = {}
    for entry in entries:
        config = str(entry.get("pipeline_config", ""))
        if entry.get("pack") != PIPELINE_PACK or not config.startswith(PIPELINE_ADDRESS_PREFIX):
            continue
        discovered[Path(config).stem] = entry
    return discovered


async def count_runs(addon: Any, project_id: str, pipeline_id: str) -> int:
    """Return how many runs the pipeline has, as the server reports them."""
    listed = await request(
        addon,
        {
            "type": "runs.list",
            "project_id": project_id,
            "pipeline_id": pipeline_id,
            "page_size": 100,
        },
        "runs_list",
    )
    return len(listed.get("runs", []))


async def await_run_terminal(
    addon: Any, project_id: str, run_id: str, stop_states: set[str] | None = None
) -> dict:
    """Poll `runs.get` until the run settles into one of *stop_states*, and return it.

    Polling rather than listening is deliberate: the request/response connection
    stays free of pushed frames, so a run's outcome is read the same way whether
    or not the run ever paused. A caller expecting no human turn adds `paused` to
    the states it stops on, so an unexpected escalation is reported at once
    rather than after the whole budget elapses on a run nobody is going to answer.
    """
    states = stop_states if stop_states is not None else TERMINAL_RUN_STATUSES
    deadline = asyncio.get_running_loop().time() + RUN_TIMEOUT_SECONDS
    run: dict = {}
    while asyncio.get_running_loop().time() < deadline:
        answer = await request(
            addon,
            {"type": "runs.get", "project_id": project_id, "run_id": run_id},
            "run",
        )
        run = answer.get("run", {}) if answer.get("type") == "run" else {}
        if run.get("status") in states:
            return run
        await asyncio.sleep(RUN_POLL_SECONDS)
    return run


def run_detail(run: dict) -> str:
    """Return the run's outcome plus every node run that did not complete.

    A failed supervised run is diagnosed by the node that stopped it, so the
    failure line names that node rather than only the run's own status.
    """
    unfinished = [
        {
            "node": entry.get("short_id") or entry.get("node_id"),
            "status": entry.get("status"),
            "error": entry.get("failure_reason"),
        }
        for entry in run.get("node_runs", [])
        if entry.get("status") != "completed"
    ]
    return json.dumps(
        {
            "status": run.get("status"),
            "error": run.get("failure_reason"),
            "nodes": unfinished,
        }
    )


def node_run_ids(run: dict) -> set[str]:
    """Return the short ids of every node run the run recorded."""
    return {
        str(entry.get("short_id") or entry.get("node_id") or "")
        for entry in run.get("node_runs", [])
    }


async def trigger(
    addon: Any, pipeline: dict, inputs: dict, profile: str
) -> tuple[str, dict]:
    """Trigger *pipeline* by its registration id and return the run id and reply."""
    acknowledgement = await request(
        addon,
        {
            "type": "trigger_pipeline",
            "pipeline_id": pipeline["id"],
            "inputs": inputs,
            "binding_profile": profile,
        },
        "pipeline_triggered",
    )
    return str(acknowledgement.get("run_id") or ""), acknowledgement


async def verify_autonomous_run(
    addon: Any,
    workspace: Path,
    project_id: str,
    pipeline: dict,
    case: str,
    branch_id: str,
    target: str,
    profile: str = AUTONOMOUS_PROFILE,
    approval: str | None = None,
) -> None:
    """Drive one autonomous run and assert it wrote *target* with no human turn."""
    inputs = {"branch_id": branch_id}
    if approval is not None:
        inputs["approval"] = approval
    before = head_of(workspace, target)
    run_id, acknowledgement = await trigger(
        addon, pipeline, inputs, profile
    )
    check(
        f"{case}: trigger acknowledged with a run id",
        acknowledgement.get("type") == "pipeline_triggered" and bool(run_id),
        json.dumps(acknowledgement),
    )
    if not run_id:
        return

    run = await await_run_terminal(
        addon, project_id, run_id, TERMINAL_RUN_STATUSES | {"paused"}
    )
    check(
        f"{case}: the run completed autonomously",
        run.get("status") == "completed",
        run_detail(run),
    )
    check(
        f"{case}: no human turn was raised",
        "escalate" not in node_run_ids(run)
        and all(
            entry.get("status") != "hitl_needed" for entry in run.get("node_runs", [])
        ),
        json.dumps(sorted(node_run_ids(run))),
    )
    check(
        f"{case}: the integration landed on {target}",
        head_of(workspace, target) != before,
        f"{target} is still at {before}",
    )


async def verify_escalated_run(
    ws_url: str,
    credential: str,
    addon: Any,
    workspace: Path,
    project_id: str,
    pipeline: dict,
    branch_id: str,
    guarded: tuple[str, ...],
) -> None:
    """Drive one escalated run and answer it through the platform's HITL verbs."""
    before = heads_of(workspace, *guarded)

    async with websockets.connect(ws_url) as events:
        await send_recv(events, {"type": "auth", "addon_token": credential})
        run_id, acknowledgement = await trigger(
            addon, pipeline, {"branch_id": branch_id}, ESCALATION_PROFILE
        )
        check(
            "TC-006o escalation: trigger acknowledged with a run id",
            acknowledgement.get("type") == "pipeline_triggered" and bool(run_id),
            json.dumps(acknowledgement),
        )
        if not run_id:
            return

        # Subscribing after the trigger cannot miss the request: a run-scope
        # subscription replays every outstanding item on acknowledgement.
        subscribed = await request(
            events,
            {"type": "runs.subscribe", "scope": "run", "scope_id": run_id},
            "runs_subscribed",
        )
        check(
            "TC-006o escalation: run subscription acknowledged",
            subscribed.get("type") == "runs_subscribed",
            json.dumps(subscribed),
        )
        pending = await await_frame(events, "hitl.pending", RUN_TIMEOUT_SECONDS)
        check(
            "TC-006o escalation: the run suspends on a human-in-the-loop request",
            pending is not None and bool(pending.get("node_run_id")),
            json.dumps(pending),
        )
        if pending is None:
            return
        check(
            "TC-006o escalation: the request comes from the interactive node",
            pending.get("short_id") == "escalate",
            json.dumps(pending),
        )

    node_run_id = pending["node_run_id"]
    turn_index = pending.get("turn_index", 0)

    prompt = ""
    while True:
        chunk = await request(
            addon,
            {"type": "hitl.get", "run_id": run_id, "node_run_id": node_run_id},
            "hitl.get_chunk",
        )
        if chunk.get("type") != "hitl.get_chunk":
            break
        prompt += str(chunk.get("content", ""))
        if chunk.get("final"):
            break
    check(
        "TC-006o escalation: the request carries its decision options",
        "proceed" in prompt and "abort" in prompt,
        prompt,
    )

    # Suspension is carried by the node run, not by the run row: the interactive
    # node's node run is `hitl_needed` while the request is outstanding, and the
    # run itself is still `running` -- it has a node that has not returned.
    suspended = await request(
        addon,
        {"type": "runs.get", "project_id": project_id, "run_id": run_id},
        "run",
    )
    suspended_run = suspended.get("run", {})
    check(
        "TC-006o escalation: the run is suspended while the request is outstanding",
        suspended_run.get("status") not in TERMINAL_RUN_STATUSES
        and any(
            entry.get("status") == "hitl_needed"
            for entry in suspended_run.get("node_runs", [])
        ),
        run_detail(suspended_run),
    )
    check(
        "TC-006o escalation: the branches are unchanged while the request is "
        "outstanding",
        heads_of(workspace, *guarded) == before,
        json.dumps({"before": before, "now": heads_of(workspace, *guarded)}),
    )

    # The answer is given while a run-scope subscription is open, so the pushed
    # terminal `run_state_changed` is captured alongside the pulled `runs.get`
    # row. The client settles a write from whichever of the two it sees first,
    # so the two must agree on the failure taxonomy -- that equality is asserted
    # here, against the real server, rather than only against the fake.
    async with websockets.connect(ws_url) as events:
        await send_recv(events, {"type": "auth", "addon_token": credential})
        await request(
            events,
            {"type": "runs.subscribe", "scope": "run", "scope_id": run_id},
            "runs_subscribed",
        )

        answered = await request(
            addon,
            {
                "type": "hitl.respond.message",
                "run_id": run_id,
                "node_run_id": node_run_id,
                "turn_index": turn_index,
                "response": "abort",
            },
            "hitl.respond.message_ok",
        )
        check(
            "TC-006o escalation: the decision is accepted as the human's turn",
            answered.get("type") == "hitl.respond.message_ok",
            json.dumps(answered),
        )
        resumed = await request(
            addon,
            {
                "type": "hitl.respond.accept",
                "run_id": run_id,
                "node_run_id": node_run_id,
                "turn_index": turn_index,
            },
            "hitl.respond.accept_ok",
        )
        check(
            "TC-006o escalation: the run resumes only on the human response",
            resumed.get("type") == "hitl.respond.accept_ok",
            json.dumps(resumed),
        )
        terminal_frame = await await_terminal_run_state(events, RUN_TIMEOUT_SECONDS)

    run = await await_run_terminal(addon, project_id, run_id)
    check(
        "TC-006o escalation: the answered run ends as the response directed",
        run.get("status") == "failed" and "aborted" in node_run_ids(run),
        json.dumps({"status": run.get("status"), "nodes": sorted(node_run_ids(run))}),
    )
    check(
        "TC-006o escalation: the terminal run_state_changed names the failure kind",
        terminal_frame is not None and bool(terminal_frame.get("failure_kind")),
        json.dumps(terminal_frame),
    )
    check(
        "TC-006o escalation: the runs.get run row carries the same failure_kind as "
        "the pushed frame, so both settle routes reject with one code",
        terminal_frame is not None
        and run.get("failure_kind") == terminal_frame.get("failure_kind"),
        json.dumps(
            {
                "pushed": (terminal_frame or {}).get("failure_kind"),
                "pulled": run.get("failure_kind"),
            }
        ),
    )
    check(
        "TC-006o escalation: no rollback was needed -- nothing was ever written",
        heads_of(workspace, *guarded) == before,
        json.dumps({"before": before, "after": heads_of(workspace, *guarded)}),
    )


async def verify_approved_run(
    addon: Any,
    workspace: Path,
    project_id: str,
    pipeline: dict,
    branch_id: str,
    lands_on: str,
) -> None:
    """Answer one escalated run with `proceed` and check that the write lands.

    This is the only path through the supervised integration and the publish node.
    """
    run_id, acknowledgement = await trigger(
        addon, pipeline, {"branch_id": branch_id}, ESCALATION_PROFILE
    )
    check(
        "TC-006o approval: trigger acknowledged with a run id",
        acknowledgement.get("type") == "pipeline_triggered" and bool(run_id),
        json.dumps(acknowledgement),
    )
    if not run_id:
        return
    waiting: dict = {}
    deadline = asyncio.get_running_loop().time() + RUN_TIMEOUT_SECONDS
    while not waiting and asyncio.get_running_loop().time() < deadline:
        await asyncio.sleep(RUN_POLL_SECONDS)
        answer = await request(
            addon, {"type": "runs.get", "project_id": project_id, "run_id": run_id}, "run"
        )
        run = answer.get("run", {})
        if run.get("status") in TERMINAL_RUN_STATUSES:
            break
        waiting = next(
            (entry for entry in run.get("node_runs", []) if entry.get("status") == "hitl_needed"),
            {},
        )
    check("TC-006o approval: the run waits for a human", bool(waiting), run_detail(run))
    if not waiting:
        return
    turn = {"run_id": run_id, "node_run_id": waiting["id"], "turn_index": 0}
    await request(
        addon,
        {"type": "hitl.respond.message", **turn, "response": "proceed"},
        "hitl.respond.message_ok",
    )
    await request(addon, {"type": "hitl.respond.accept", **turn}, "hitl.respond.accept_ok")
    run = await await_run_terminal(addon, project_id, run_id)
    check(
        "TC-006o approval: the approved run completes through the publish node",
        run.get("status") == "completed"
        and {"integrate_supervised", "push"} <= set(node_run_ids(run)),
        run_detail(run),
    )
    check(
        f"TC-006o approval: the integration landed on {lands_on}",
        contains(workspace, branch_id, lands_on),
    )


async def replayed_output(ws_url: str, credential: str, run_id: str) -> list[str]:
    """Return the output that a client sees when it subscribes to *run_id*."""
    async with websockets.connect(ws_url) as events:
        await send_recv(events, {"type": "auth", "addon_token": credential})
        subscription = {"type": "runs.subscribe", "scope": "run", "scope_id": run_id}
        await events.send(json.dumps(subscription))
        shown = []
        while chunk := await await_frame(events, "node.output_chunk", REPLAY_TIMEOUT_SECONDS):
            shown.append(str(chunk.get("content")))
    return shown


async def verify_clean_up_run(
    ws_url: str,
    credential: str,
    addon: Any,
    workspace: Path,
    project_id: str,
    pipeline: dict,
    milestone: str,
    worktree: Path,
) -> None:
    """Clean up a squashed branch, and *milestone*, which is open in *worktree*."""
    case, finished = "TC-006z clean-up", "task/finished"
    run_git(worktree, "checkout", "--quiet", "-b", finished)
    (worktree / "finished.txt").write_text("finished\n")
    run_git(worktree, "add", "finished.txt")
    run_git(worktree, "commit", "--quiet", "--message", "Finish the task")
    run_git(worktree, "checkout", "--quiet", milestone)
    run_git(worktree, "merge", "--quiet", "--squash", finished)
    run_git(worktree, "commit", "--quiet", "--message", "Integrate the finished task")
    before = heads_of(workspace, milestone)

    run_id, acknowledgement = await trigger(
        addon, pipeline, {"branches": f"{finished} {milestone}"}, AUTONOMOUS_PROFILE
    )
    check(f"{case}: trigger acknowledged", bool(run_id), json.dumps(acknowledgement))
    if not run_id:
        return
    run = await await_run_terminal(addon, project_id, run_id)
    check(f"{case}: the run completed", run.get("status") == "completed", run_detail(run))
    shown = await replayed_output(ws_url, credential, run_id)
    check(
        f"{case}: the run shows how to bring the branch back",
        any(f"git branch {finished} " in line for line in shown),
        json.dumps(shown),
    )
    check(f"{case}: the merged branch is gone", head_of(workspace, finished) == "")
    check(
        f"{case}: the branch that is open in a worktree stays",
        heads_of(workspace, milestone) == before,
    )


async def verify_pack_write_path(
    ws_url: str,
    credential: str,
    workspace: Path,
    project_id: str,
    identity: str,
) -> None:
    """Drive the pack's supervised write path against the real installed pack.

    Every git operation here is performed by the pack's own script nodes inside
    real runs on a real server; nothing in this harness writes to the repository.
    The mock binding profiles substitute the review LLM only -- a script node is
    always dispatched to the real shell -- so the integration a run lands is the
    one the shipped prefabs actually perform.
    """
    await grant_write_capabilities(ws_url, identity)

    async with websockets.connect(ws_url) as addon:
        await send_recv(addon, {"type": "auth", "addon_token": credential})

        # TC-006k -- all pipelines registered on pack install, discoverable by
        # provenance and pack address.
        listed = await request(
            addon, {"type": "list_pipelines", "project_id": project_id}, "pipelines_list"
        )
        discovered = pack_pipelines(listed.get("pipelines", []))
        check(
            "TC-006k discovery: all pack pipelines registered on install",
            set(discovered) == PIPELINE_IDS,
            json.dumps(sorted(discovered)),
        )
        check(
            "TC-006k discovery: each pipeline is addressed by its registration id",
            all(bool(entry.get("id")) for entry in discovered.values())
            and all(entry.get("user_invocable") for entry in discovered.values()),
            json.dumps(listed.get("pipelines")),
        )
        if set(discovered) != PIPELINE_IDS:
            return
        integrate, update = discovered["integrate"], discovered["update"]

        # TC-006l -- a trigger that does not satisfy the declared inputs is
        # refused before a run exists.
        before_runs = await count_runs(addon, project_id, integrate["id"])
        refused = await request(
            addon,
            {"type": "trigger_pipeline", "pipeline_id": integrate["id"]},
            "pipeline_triggered",
        )
        check(
            "TC-006l refusal: an undeclared-input trigger answers invalid_input",
            refused.get("type") == "error" and refused.get("code") == "invalid_input",
            json.dumps(refused),
        )
        check(
            "TC-006l refusal: the refused trigger created no run",
            await count_runs(addon, project_id, integrate["id"]) == before_runs,
        )

        # TC-006m / TC-006n -- the autonomous paths, in both directions, through
        # the same prefab set. The integrate lands a squash on the milestone,
        # which is what leaves the task branch behind its parent for the update.
        await verify_autonomous_run(
            addon,
            workspace,
            project_id,
            integrate,
            "TC-006m autonomous integrate",
            "task/login-form",
            "milestone/v2-auth",
        )
        check(
            "TC-006m autonomous integrate: the resolved squash strategy was applied",
            subject_of(workspace, "milestone/v2-auth")
            == "Integrate task/login-form (squashed)",
            subject_of(workspace, "milestone/v2-auth"),
        )
        await verify_autonomous_run(
            addon,
            workspace,
            project_id,
            update,
            "TC-006n autonomous update",
            "task/login-form",
            "task/login-form",
        )
        check(
            "TC-006n autonomous update: the branch now carries its parent's commits",
            contains(workspace, "milestone/v2-auth", "task/login-form"),
        )

        # TC-006o -- the escalated path, answered through the HITL verbs.
        await verify_escalated_run(
            ws_url,
            credential,
            addon,
            workspace,
            project_id,
            integrate,
            "milestone/v2-auth",
            ("milestone/v2-auth", "develop"),
        )
        await verify_approved_run(
            addon, workspace, project_id, integrate, "milestone/v2-auth", "develop"
        )

        # TC-006y -- the approved integration left the milestone behind develop.
        worktree = workspace / ".worktrees" / "milestone"
        run_git(workspace, "worktree", "add", str(worktree), "milestone/v2-auth")
        await verify_autonomous_run(
            addon,
            workspace,
            project_id,
            update,
            "TC-006y no approval, in a worktree",
            "milestone/v2-auth",
            "milestone/v2-auth",
            profile=ESCALATION_PROFILE,
            approval="never",
        )
        check(
            "TC-006y no approval, in a worktree: its files are the updated ones",
            run_git(worktree, "status", "--porcelain") == "",
            run_git(worktree, "status", "--porcelain"),
        )
        await verify_clean_up_run(
            ws_url,
            credential,
            addon,
            workspace,
            project_id,
            discovered["clean-up"],
            "milestone/v2-auth",
            worktree,
        )
        run_git(workspace, "worktree", "remove", "--force", str(worktree))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--url", required=True, help="server WebSocket URL, e.g. ws://127.0.0.1:8765")
    parser.add_argument(
        "--manifest",
        default="addon/manifest.json",
        help="path to the add-on manifest (default: addon/manifest.json)",
    )
    parser.add_argument(
        "--emit-client-config",
        default=None,
        help=(
            "write the resolved {url, credential, project_id} as JSON to this "
            "path, so the client-side verification stage can address the same "
            "server and project"
        ),
    )
    parser.add_argument(
        "--workspace",
        default=None,
        help=(
            "path to a git workspace with the branch-ops pack installed; when "
            "given, the pack read path is verified against it too"
        ),
    )
    args = parser.parse_args()
    workspace = Path(args.workspace) if args.workspace else None
    client_config = Path(args.emit_client_config) if args.emit_client_config else None
    sys.exit(
        asyncio.run(run(args.url, Path(args.manifest), workspace, client_config))
    )


if __name__ == "__main__":
    main()
