#!/usr/bin/env bash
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
#
# Opt-in real-server verification of the reconciled add-on surfaces (TC-006).
#
# Stands up the Artalized platform server per the add-on developer guide
# (dev-identities fixture on loopback), then drives verify_real_server.py
# against it: discovery, registration with addon/manifest.json, credential
# issuance, authenticated connect, the grant-less denial / grant / admission
# sequence, the pack read path, and the pack's supervised write path (pipeline
# discovery, the declared-input refusal, an autonomous integrate, an autonomous
# update, and an escalated run answered through the HITL response verbs). It
# then runs the client-side stage, which drives the same server through the
# Flutter client's own GitProvider / GitExecutor bindings (TC-006p..TC-006s),
# and closes with the refusal-and-revocation stage (TC-006t..TC-006x): the
# discovery fail-closed, the invalid-credential refusal, the no-auth refusal
# against a second short-lived instance, and grant then credential revocation
# with no restart of the instance carrying the rest of the run.
# Not part of the default hermetic flutter test suite.
#
# Usage:
#   tool/verify-real-server.sh [--artalized-repo <path>] [--ref <git-ref>] \
#       [--port <port>] [--no-auth-port <port>] [--sandbox enforced|disabled] \
#       [--keep-server-log <path>] [--python <interpreter>] \
#       [--integration <targets>] [--hold]
#
# --sandbox selects the engine's extension-sandbox mode for the server this run
# stands up, so the same sequence can be driven with confinement enforced and
# with it disabled and the two outcomes compared (see
# tool/verify-sandbox-equivalence.sh). It defaults to `disabled` for the reason
# recorded at the server launch below. An unrecognised value is rejected rather
# than passed through, mirroring the engine's own validation -- a typo must not
# silently select the weaker mode.
#
# --python builds the server environment on the given interpreter instead of
# letting uv choose one. It matters under --sandbox enforced: the engine binds
# the engine's own virtualenv into the namespace, but not whatever the venv's
# `python` symlink points at, so a venv built on a uv-managed CPython under
# ~/.local/share/uv leaves every console script in it with a shebang that
# cannot resolve inside the sandbox. Pointing this at an interpreter under the
# base runtime (/usr) -- which the sandbox binds read-only -- is what makes an
# agent node runnable confined.
#
# --keep-server-log copies the server log to the given path before the scratch
# directory is removed, so a caller can classify a host-capability failure
# (absent bwrap, denied user namespaces, an unresolvable interpreter) from what
# the engine itself reported.
#
# --hold keeps the server (and its workspace) alive after the server-side
# TC-006a..TC-006o stage has run, printing the client configuration, so a
# target can be driven against it by hand instead of paying the full setup
# cost per attempt. It skips the TC-006p..TC-006x client-bindings stage below,
# because that stage ends by revoking the printed credential (TC-006x) — which
# would hand the caller a credential the server has already refused before
# they can use it.
#
# --integration adds an opt-in final stage that drives the packaged app against
# this same server on real targets (comma-separated: web, android). It is the
# only stage that exercises the platform's own WebSocket rather than a test-VM
# one; see app/tool/verify-live-integration.sh for its per-target requirements.
#
# Requirements: a checkout of the Artalized platform repository carrying the
# published add-on API and the pack-capability verb family (default ref master,
# where that work has landed), uv, and a free loopback port.

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
artalized_repo="${ARTALIZED_REPO:-$repo_root/../artalized}"
ref="master"
port="8971"
# The short-lived no-auth instance the add-on-path refusal is verified against.
# It is a second server on its own loopback port with its own state DB, so the
# dev-identities instance carrying every other check is never weakened.
no_auth_port=""
sandbox="disabled"
keep_server_log=""
python_interpreter=""
integration_targets=""
hold="no"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --artalized-repo) artalized_repo="$2"; shift 2 ;;
        --ref) ref="$2"; shift 2 ;;
        --port) port="$2"; shift 2 ;;
        --no-auth-port) no_auth_port="$2"; shift 2 ;;
        --sandbox) sandbox="$2"; shift 2 ;;
        --keep-server-log) keep_server_log="$2"; shift 2 ;;
        --python) python_interpreter="$2"; shift 2 ;;
        --integration) integration_targets="$2"; shift 2 ;;
        --hold) hold="yes"; shift ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
done

if [[ -z "$no_auth_port" ]]; then
    no_auth_port="$((port + 1))"
fi

if [[ "$sandbox" != "enforced" && "$sandbox" != "disabled" ]]; then
    echo "ERROR: --sandbox must be 'enforced' or 'disabled', got '$sandbox'" >&2
    exit 2
fi

if ! git -C "$artalized_repo" rev-parse --verify --quiet "$ref" > /dev/null; then
    echo "ERROR: ref '$ref' not found in $artalized_repo" >&2
    exit 2
fi

# Readiness below is probed on the discovery endpoint, so a server left running
# on one of these ports by an earlier run would answer it and the whole sequence
# would silently verify that foreign instance -- with a state DB this run never
# isolated. Refuse to start instead.
for occupied in "$port" "$no_auth_port"; do
    if curl -sf "http://127.0.0.1:$occupied/api" > /dev/null 2>&1; then
        echo "ERROR: something is already serving http://127.0.0.1:$occupied/api;" \
            "stop it or pass --port / --no-auth-port" >&2
        exit 2
    fi
done

# Deliberately not under /tmp: the engine sandboxes an extension with a private
# /tmp, so a scratch checkout there is invisible to the agent node that has to
# execute the mock AI tool out of it. The workspace itself is bound into the
# sandbox explicitly and would have been fine; the interpreter and the tool
# beside it are not.
scratch_root="${HOME}/.cache/artalized-branch-atlas"
mkdir -p "$scratch_root"
workdir="$(mktemp -d "$scratch_root/verify.XXXXXXXX")"
server_pid=""
no_auth_pid=""

# Any listener at all, not just an answering Artalized server: the point is to
# refuse to share the port, whoever holds it.
port_in_use() {
    local probe_port="$1"
    local result=1
    if (exec 3<> "/dev/tcp/127.0.0.1/$probe_port") 2> /dev/null; then
        result=0
    fi
    return "$result"
}

# A server spawns its engine runs as children, so the whole tree is taken down
# leaves-first: an orphan would hold the port for the next run to trip over.
kill_tree() {
    local pid="$1"
    local child
    for child in $(pgrep -P "$pid" 2> /dev/null || true); do
        kill_tree "$child"
    done
    kill "$pid" 2> /dev/null || true
}

cleanup() {
    for pid in "$server_pid" "$no_auth_pid"; do
        if [[ -n "$pid" ]]; then
            kill_tree "$pid"
            wait "$pid" 2> /dev/null || true
        fi
    done
    for cleanup_port in "$port" "$no_auth_port"; do
        for _ in $(seq 1 20); do
            if ! port_in_use "$cleanup_port"; then
                break
            fi
            sleep 0.25
        done
        if port_in_use "$cleanup_port"; then
            echo "WARNING: port $cleanup_port is still held after cleanup; a stray" \
                "server process may have survived." >&2
        fi
    done
    if [[ -n "$keep_server_log" && -f "$workdir/server.log" ]]; then
        cp "$workdir/server.log" "$keep_server_log" || true
    fi
    rm -rf "$workdir"
}
trap cleanup EXIT

# Refuse to race a stranger. Without this the readiness probe below can succeed
# against a foreign listener -- a developer's own server or an orphan from an
# earlier run -- and the whole verification then reports on a process this run
# never started, from source it never built.
if port_in_use "$port"; then
    echo "ERROR: port $port is already in use. Stop the listener holding it," \
        "or pass --port <free-port> to run on another one." >&2
    exit 2
fi

echo "Exporting platform ref '$ref' to a scratch checkout..."
git -C "$artalized_repo" archive "$ref" | tar -x -C "$workdir"

sync_arguments=()
if [[ -n "$python_interpreter" ]]; then
    sync_arguments+=(--python "$python_interpreter")
fi
echo "Syncing the server environment (uv sync ${sync_arguments[*]:-})..."
(cd "$workdir/server" && uv sync --quiet "${sync_arguments[@]}")

# Every platform process of this run gets an empty HOME and a clean environment.
# The platform keeps per-user state under ~/.artalized (registered service
# endpoint, personal packs, config.toml), and the developer's live server owns
# that directory; an ARTALIZED_* or XDG_* variable would point back at it.
platform_home="$workdir/home"
mkdir -p "$platform_home"
platform_python="$workdir/server/.venv/bin/python"
as_isolated=(env -i "HOME=$platform_home" "PATH=$workdir/server/.venv/bin:$PATH" "LANG=${LANG:-C.UTF-8}"
    PYTHONUNBUFFERED=1)

# --config-dir on a git root pins a server to that directory. Without it the
# server looks for its configuration in every parent of its working directory,
# which reaches the real ~/.artalized because the scratch root is under HOME.
for server_config in "$workdir/server-config" "$workdir/no-auth-config"; do
    git init --quiet "$server_config"
done

# A real repository with a real topology, so the pack's derivation and its
# ahead/behind arithmetic are exercised against git rather than a fixture stub.
verification_repo="$workdir/verification-repo"
echo "Building the verification repository at $verification_repo ..."
mkdir -p "$verification_repo"
git -C "$verification_repo" init --quiet --initial-branch=master
git -C "$verification_repo" config user.email "verification@artalized.test"
git -C "$verification_repo" config user.name "Verification Author"
for step in "Initial commit:master:" \
    "Wire feature flags service:develop:master" \
    "Session store abstraction:milestone/v2-auth:develop" \
    "Inline validation states:task/login-form:milestone/v2-auth"; do
    message="${step%%:*}"
    remainder="${step#*:}"
    branch="${remainder%%:*}"
    base="${remainder#*:}"
    if [[ -n "$base" ]]; then
        git -C "$verification_repo" checkout --quiet -b "$branch" "$base"
    fi
    echo "$message" >> "$verification_repo/history.txt"
    git -C "$verification_repo" add history.txt
    git -C "$verification_repo" commit --quiet --message "$message"
done
git -C "$verification_repo" checkout --quiet master

# The workspace must carry a base .artalized/ before a pack can be declared in
# it, and before the server will accept it as a project.
echo "Deploying the base workspace configuration..."
"${as_isolated[@]}" "$workdir/server/.venv/bin/artalized-engine" deploy "$verification_repo"

# The pack is referenced in place, so the server reads this working tree.
echo "Declaring the branch-ops pack in the verification workspace..."
"$repo_root/branch-ops-pack/install.sh" --workspace "$verification_repo"

echo "Starting the dev-identities server on 127.0.0.1:$port ..."
server_log="$workdir/server.log"
# The state DB is isolated per run (--db under the scratch workdir) so every
# verification starts from empty state: deny-by-default is exercised for real
# and the run never reads or pollutes the developer's ~/.artalized/state.db.
# --artalized-root points at the scratch checkout, whose packs/ is the platform
# pack source of the ref under test.
#
# ARTALIZED_SANDBOX is the engine's documented host lever, selected by
# --sandbox. It defaults to `disabled` because the extension sandbox binds only
# the base runtime plus the workspace, and this host's interpreter is a
# uv-managed CPython under ~/.local/share/uv, so the console script of any tool
# installed beside it has a shebang the sandbox cannot resolve. Confinement is
# the platform's concern and not what this harness verifies; the pack's nodes
# are expected to behave identically either way, and they still reach no network
# of their own. That expectation is what --sandbox exists to test rather than
# assume: tool/verify-sandbox-equivalence.sh drives this script in both modes
# and compares the outcomes.
echo "Extension sandbox mode: $sandbox"
(cd "$workdir/server" && exec "${as_isolated[@]}" "ARTALIZED_SANDBOX=$sandbox" \
    "$platform_python" -m artalized_server --config-dir "$workdir/server-config" \
    --dev-identities ../demo/addon-identities.json --port "$port" \
    --artalized-root "$workdir" \
    --db "$workdir/state.db") > "$server_log" 2>&1 &
server_pid=$!

# Readiness is probed on the discovery endpoint itself rather than the startup
# log line, so buffering cannot stall the wait.
await_ready() {
    local ready_port="$1" ready_pid="$2" ready_log="$3"
    local attempt
    for attempt in $(seq 1 120); do
        # Liveness is checked BEFORE the discovery probe: a server that failed to
        # bind has already exited, and probing first would let whoever answers on
        # the port mask that exit. The port was verified free before launch, so
        # an answer here can only come from this run's own server.
        if ! kill -0 "$ready_pid" 2> /dev/null; then
            echo "ERROR: server on port $ready_port exited during startup:" >&2
            cat "$ready_log" >&2
            return 1
        fi
        if curl -sf "http://127.0.0.1:$ready_port/api" > /dev/null 2>&1; then
            return 0
        fi
        sleep 0.5
    done
    echo "ERROR: server on port $ready_port did not become ready within 60s:" >&2
    cat "$ready_log" >&2
    return 1
}

await_ready "$port" "$server_pid" "$server_log"
echo "Server ready: discovery answering on http://127.0.0.1:$port/api"

# The no-auth instance for the add-on-path refusal. It is deliberately a
# separate process with a separate --db: --no-auth and --dev-identities are
# mutually exclusive, and a no-auth server reuses no state from the instance
# above, so a credential left in that instance's store cannot reach this one.
echo "Starting the short-lived no-auth server on 127.0.0.1:$no_auth_port ..."
no_auth_log="$workdir/no-auth-server.log"
(cd "$workdir/server" && exec "${as_isolated[@]}" "ARTALIZED_SANDBOX=$sandbox" \
    "$platform_python" -m artalized_server --config-dir "$workdir/no-auth-config" \
    --no-auth --port "$no_auth_port" \
    --artalized-root "$workdir" \
    --db "$workdir/no-auth-state.db") > "$no_auth_log" 2>&1 &
no_auth_pid=$!
await_ready "$no_auth_port" "$no_auth_pid" "$no_auth_log"
echo "No-auth server ready: discovery answering on http://127.0.0.1:$no_auth_port/api"

client_config="$workdir/client-config.json"

echo "Driving TC-006a..TC-006o against ws://127.0.0.1:$port ..."
(cd "$repo_root" && "$platform_python" -u tool/verify_real_server.py \
    --url "ws://127.0.0.1:$port" --manifest addon/manifest.json \
    --workspace "$verification_repo" --emit-client-config "$client_config")

# The client stage needs real work to integrate: the autonomous runs above left
# the task branch level with its parent. Commit on it so the client's own
# supervised integrate has something to land.
git -C "$verification_repo" checkout --quiet task/login-form
echo "Client-stage change" >> "$verification_repo/history.txt"
git -C "$verification_repo" add history.txt
git -C "$verification_repo" commit --quiet --message "Client-stage change"
git -C "$verification_repo" checkout --quiet master

config_field() {
    python3 -c "import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])" \
        "$client_config" "$1"
}
client_url="$(config_field url)"
client_credential="$(config_field credential)"
client_project="$(config_field project_id)"
client_owner_token="$(config_field owner_token)"
client_addon_identity="$(config_field addon_identity)"

if [[ -n "$integration_targets" ]]; then
    # The integration stage must run before the client stage below: that stage
    # ends by revoking $client_credential (TC-006x), and a revoked credential is
    # terminal — the server refuses every later connect that presents it, which
    # would fail the packaged app before it could even complete its read path.
    # The integration stage needs a branch that is genuinely behind its
    # upstream, so its write path has real work to reconcile. Cut a fresh task
    # branch and leave it behind its parent so this does not collide with the
    # task/login-form work the client stage below uses. The upstream change is
    # written to its own file (not history.txt) so the client stage's later
    # merge of task/login-form into milestone/v2-auth never touches a path this
    # commit also touched.
    integration_branch="task/integration-run"
    git -C "$verification_repo" checkout --quiet -b "$integration_branch" \
        milestone/v2-auth
    git -C "$verification_repo" checkout --quiet milestone/v2-auth
    echo "Integration-stage upstream change" >> "$verification_repo/integration-history.txt"
    git -C "$verification_repo" add integration-history.txt
    git -C "$verification_repo" commit --quiet \
        --message "Integration-stage upstream change"
    git -C "$verification_repo" checkout --quiet master

    IFS=',' read -r -a targets <<< "$integration_targets"
    for integration_target in "${targets[@]}"; do
        echo "Driving the packaged app on $integration_target ..."
        "$repo_root/app/tool/verify-live-integration.sh" \
            --target "$integration_target" \
            --url "$client_url" --credential "$client_credential" \
            --project-id "$client_project" --branch "$integration_branch"
    done
fi

if [[ "$hold" == "yes" ]]; then
    # Holding the server hands the credential to the caller for further manual
    # or scripted driving, so the destructive TC-006p..TC-006x stage below —
    # which ends by revoking it (TC-006x) — is skipped: running it first would
    # print a credential the server has already refused.
    cat <<EOF

Server held on ws://127.0.0.1:$port (workspace $verification_repo).
  --url        $client_url
  --credential $client_credential
  --project-id $client_project
Press Ctrl-C to stop it and remove the scratch workspace.
EOF
    wait "$server_pid"
fi

# The revocation checks in this stage are destructive by design: they revoke
# the add-on's grants and then its credential, so nothing after this could
# authenticate with $client_credential. It is therefore the last stage to run
# against this credential — the integration stage above (if any) has already
# completed, and --hold returns before reaching here.
echo "Driving TC-006p..TC-006x through the Flutter client bindings ..."
(cd "$repo_root/app" && dart run tool/verify_live_client.dart \
    --url "$client_url" --credential "$client_credential" \
    --project-id "$client_project" --branch task/login-form \
    --owner-token "$client_owner_token" \
    --addon-identity "$client_addon_identity" \
    --no-auth-url "ws://127.0.0.1:$no_auth_port" --verbose 1)
