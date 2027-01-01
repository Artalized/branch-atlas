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
# Opt-in proof that the platform's extension sandbox is transparent to this
# add-on.
#
# Drives the existing live harness (tool/verify-real-server.sh, which runs
# tool/verify_real_server.py and then app/tool/verify_live_client.dart) twice
# against a governed loopback Artalized instance -- once with
# ARTALIZED_SANDBOX=enforced and once with ARTALIZED_SANDBOX=disabled -- and
# compares the two transcripts with tool/compare_sandbox_runs.py. The client's
# own read binding (pack.query branch-graph retrieval) and its supervised write
# binding (a pipeline run through its terminal status) are therefore observed
# under both modes rather than assumed equivalent.
#
# This is not a second harness: it is a driver over the one that exists. It
# commits no credential (the loopback identities come from the platform's
# --dev-identities fixture) and is not part of the default hermetic
# `flutter test` suite.
#
# Usage:
#   tool/verify-sandbox-equivalence.sh [--artalized-repo <path>] [--ref <git-ref>]
#                                      [--port <port>] [--log-dir <path>]
#                                      [--python <interpreter>]
#
# --python is passed to both runs, so the only difference between them stays the
# sandbox mode. It is worth setting on a host whose default interpreter is a
# uv-managed CPython under ~/.local/share/uv: the engine binds its virtualenv
# into the namespace but not what the venv's `python` symlink points at, so
# every console script in that venv has a shebang a confined execution cannot
# resolve, and the enforced run stops on that host precondition. Pointing it at
# an interpreter under the base runtime (/usr), which the sandbox binds
# read-only, gets past that particular limit. It is left unset by default so the
# comparison runs the environment the harness otherwise builds.
#
# Exit status:
#   0  the two modes produced equivalent results
#   1  the modes disagreed, or a run genuinely failed -- including a
#      disagreement among the checks the enforced run reported while confinement
#      still held, which is reported even when that run afterwards stopped on a
#      host precondition
#   2  usage error
#   3  the enforced run could not establish confinement for a named
#      host-capability reason (no bwrap, unprivileged user namespaces denied,
#      an unresolvable interpreter shebang) and everything it reported before
#      that point agreed -- only what it could not observe is unanswered, which
#      is neither a pass nor an equivalence failure

set -uo pipefail

tool_root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
artalized_repo=""
ref=""
port=""
log_dir=""
python_interpreter=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --artalized-repo) artalized_repo="$2"; shift 2 ;;
        --ref) ref="$2"; shift 2 ;;
        --port) port="$2"; shift 2 ;;
        --log-dir) log_dir="$2"; shift 2 ;;
        --python) python_interpreter="$2"; shift 2 ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
done

# Deliberately not under /tmp, for the same reason the harness itself avoids it:
# the transcripts outlive the run so a failure can be read afterwards.
if [[ -z "$log_dir" ]]; then
    log_dir="${HOME}/.cache/artalized-branch-atlas/sandbox-equivalence"
fi
mkdir -p "$log_dir"

# The transcripts are truncated by `tee` on every run, but a server log is only
# copied out when the harness got far enough to install its cleanup trap and
# start a server. Without this, a run that fails before that point leaves a
# previous invocation's log in place, and the comparator would classify this
# run's failure from stale text -- exactly the accident that would let an
# ordinary failure be reported as a host precondition.
: > "$log_dir/enforced.server.log"
: > "$log_dir/disabled.server.log"

harness_arguments=()
[[ -n "$artalized_repo" ]] && harness_arguments+=(--artalized-repo "$artalized_repo")
[[ -n "$ref" ]] && harness_arguments+=(--ref "$ref")
[[ -n "$port" ]] && harness_arguments+=(--port "$port")
[[ -n "$python_interpreter" ]] && harness_arguments+=(--python "$python_interpreter")

run_mode() {
    local mode="$1"
    local transcript="$log_dir/$mode.transcript"
    local server_log="$log_dir/$mode.server.log"

    echo "=== Driving the live verification with ARTALIZED_SANDBOX=$mode ==="
    "$tool_root/verify-real-server.sh" "${harness_arguments[@]}" \
        --sandbox "$mode" --keep-server-log "$server_log" 2>&1 | tee "$transcript"
    return "${PIPESTATUS[0]}"
}

# The enforced run goes first: when the host cannot confine at all, that is the
# outcome worth reporting, and there is no point spending a second full run to
# reach it.
run_mode enforced
enforced_exit=$?
run_mode disabled
disabled_exit=$?

echo "=== Comparing the two runs ==="
python3 "$tool_root/compare_sandbox_runs.py" \
    --enforced-transcript "$log_dir/enforced.transcript" \
    --disabled-transcript "$log_dir/disabled.transcript" \
    --enforced-log "$log_dir/enforced.server.log" \
    --enforced-exit "$enforced_exit" \
    --disabled-exit "$disabled_exit"
verdict=$?

echo "Transcripts: $log_dir"
exit "$verdict"
