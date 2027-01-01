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

"""What Branch Atlas shows of a repository: the graph, the commits and the rules.

The pack's three query capabilities and its one subscribe capability all resolve
to the functions here. The type, parent and strategy of a branch come from
`branch_topology`, which is part of the pinned git-ops copy: the pipelines use
the same rules, so an integration lands where the graph draws its edge.
"""

import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any

from branch_topology import (
    GitError,
    GitSource,
    classify_types,
    fallback_type,
    load_configuration,
    non_empty_lines,
    read_branches,
    resolve_parent,
)
from merged_branches import is_merged, reasons_to_keep

__all__ = [
    "GitError",
    "GitSource",
    "build_commits",
    "build_config",
    "build_graph",
    "load_configuration",
    "repository_path_for",
]

# Records are read back field-by-field with a control character as the
# separator, because a branch name or a commit subject may contain anything a
# whitespace or comma split would misread.
FIELD_SEPARATOR = "\x1f"

_CONCURRENT_MERGE_CHECKS = 8


def repository_path_for(workspace_root: Path | str, configuration: dict[str, Any]) -> Path:
    """Resolve the repository the adapter reads: always the workspace root.

    The pack reads exactly the repository the platform's `git.refs` watch
    observes, and that watch fingerprints the workspace root's own `.git` with no
    path of its own. A redirected repository would leave the two halves watching
    different histories -- refs moving in the configured repository would never
    refresh the live feed, and unrelated activity in the workspace root would
    push spurious ones -- so a non-default `repositoryPath` is refused at load
    time rather than silently serving a subscription that never updates.
    """
    declared = configuration.get("repositoryPath") or "."
    if declared.rstrip("/") not in ("", "."):
        raise ValueError(
            f'repositoryPath must be "." (got "{declared}"): the pack reads the '
            "workspace root, which is the only repository the platform's git.refs "
            "watch observes"
        )
    return Path(workspace_root).resolve()


def build_graph(source: GitSource, configuration: dict[str, Any]) -> dict[str, Any]:
    """Return the normalized branch graph as the capability's result payload."""
    branches = read_branches(source)
    if not branches:
        return {"branches": []}
    _derive_topology(source, branches, configuration)
    _count_divergence(source, branches)
    _mark_merged(source, branches)
    kept = reasons_to_keep(source, configuration)
    payload = [
        {
            "id": branch["id"],
            "name": branch["name"],
            "type": branch["type"],
            "parentId": branch["parentId"],
            "ahead": branch["ahead"],
            "behind": branch["behind"],
            "strategy": branch["strategy"],
            "merged": branch.get("merged", False),
            "keptBecause": kept.get(branch["name"]),
        }
        for branch in branches
    ]
    return {"branches": payload}


def build_commits(source: GitSource, configuration: dict[str, Any], branch_id: str) -> dict[str, Any]:
    """Return the commits *branch_id* would bring on integration.

    A commit already reachable from the branch's parent is flagged `onParent`
    rather than dropped: the inspector dims it instead of hiding it, which is
    what makes the ahead set legible against its context.
    """
    branches = read_branches(source)
    branch = next((entry for entry in branches if entry["id"] == branch_id), None)
    if branch is None:
        # An unknown branch is an empty commit list rather than a failure: the
        # graph a client holds may name a branch that has since been deleted,
        # and an empty list is the honest answer for it.
        return {"branchId": branch_id, "commits": []}

    # Only the requested branch's parent is resolved. The client issues one
    # commits query per branch and the uncorrelated-reply rule serializes them,
    # so deriving the whole graph here would make one app start cost a full
    # topology derivation per branch.
    classify_types(branches, configuration)
    parent_name = resolve_parent(source, branch, branches, configuration)
    parent = next((entry for entry in branches if entry["name"] == parent_name), None)
    ahead_hashes = set()
    if parent is not None and not is_merged(source, branch, parent["name"]):
        ahead_hashes = set(
            non_empty_lines(
                source.run("rev-list", f"{parent['name']}..{branch['name']}", "--")
            )
        )
    limit = int(configuration.get("commitLimit", 30))
    commits = [
        {
            "hash": record["short"],
            "message": record["subject"],
            "author": record["author"],
            "mins": record["mins"],
            "onParent": parent is not None and record["hash"] not in ahead_hashes,
        }
        for record in _read_log(source, branch["name"], limit)
    ]
    return {"branchId": branch_id, "commits": commits}


def build_config(configuration: dict[str, Any]) -> dict[str, Any]:
    """Return the topology configuration the client adopts.

    The type table is served verbatim in its packaged shape, so the rules the
    client renders with are the very rules the write path resolves against and
    the pack keeps a single representation to maintain.
    """
    return {
        "repoLabel": configuration.get("repoLabel", ""),
        "root": configuration.get("root", ""),
        "strategyLabels": configuration.get("strategyLabels", {}),
        "types": configuration.get("types", []),
        "fallbackType": fallback_type(configuration).get("id")
        if configuration.get("types")
        else None,
    }


def _read_log(source: GitSource, branch_name: str, limit: int) -> list[dict[str, Any]]:
    """Return the newest *limit* commits reachable from *branch_name*."""
    log_format = FIELD_SEPARATOR.join(("%H", "%h", "%s", "%an", "%ct"))
    # The trailing `--` is what makes the branch name unambiguously a revision.
    # A repository holding a directory whose name matches a branch -- artalized's
    # own `requirements` is both -- otherwise fails the whole log with git's
    # ambiguous-argument refusal rather than reading the branch.
    lines = non_empty_lines(
        source.run(
            "log", f"--format={log_format}", "--max-count", str(limit), branch_name, "--"
        )
    )
    now = int(time.time())
    records = []
    for line in lines:
        parts = line.split(FIELD_SEPARATOR)
        if len(parts) != 5:
            continue
        full_hash, short_hash, subject, author, committed_at = parts
        records.append(
            {
                "hash": full_hash,
                "short": short_hash,
                "subject": subject,
                "author": author,
                "mins": max(0, (now - int(committed_at)) // 60),
            }
        )
    return records


def _derive_topology(source: GitSource, branches: list[dict[str, Any]], configuration: dict[str, Any]) -> None:
    """Populate `type`, `parentId` and `strategy` from the topology rules."""
    if not configuration.get("types", []):
        return
    classify_types(branches, configuration)
    for branch in branches:
        branch["parentId"] = resolve_parent(source, branch, branches, configuration)


def _count_divergence(source: GitSource, branches: list[dict[str, Any]]) -> None:
    """Count each branch's commits ahead of and behind its derived parent.

    The base is always the derived parent -- the branch the rendered graph draws
    an edge to, and the branch the client's integrate and update actions gate on.
    The configured git upstream is deliberately not preferred: in a cloned
    repository every branch tracks its own remote counterpart, so upstream-
    relative counts would report 0/0 for a branch that has diverged from the
    parent the graph shows it under.
    """
    by_id = {branch["id"]: branch for branch in branches}
    grouped: dict[str, list[dict[str, Any]]] = {}
    for branch in branches:
        parent_id = branch["parentId"]
        if parent_id is None or parent_id not in by_id:
            continue
        grouped.setdefault(by_id[parent_id]["name"], []).append(branch)
    for base, group in grouped.items():
        if not _count_group_in_one_pass(source, base, group):
            _count_group_per_branch(source, base, group)


def _mark_merged(source: GitSource, branches: list[dict[str, Any]]) -> None:
    """Mark each branch whose work its parent already holds.

    Such a branch has nothing ahead, whatever git counts.
    """
    names = {branch["id"]: branch["name"] for branch in branches}
    candidates = [branch for branch in branches if branch["ahead"] and branch["parentId"] in names]
    with ThreadPoolExecutor(_CONCURRENT_MERGE_CHECKS) as executor:
        merged = executor.map(
            lambda branch: is_merged(source, branch, names[branch["parentId"]]),
            candidates,
        )
        for branch, merged_already in zip(candidates, merged, strict=True):
            if merged_already:
                branch["merged"] = True
                branch["ahead"] = 0


def _count_group_in_one_pass(source: GitSource, base: str, group: list[dict[str, Any]]) -> bool:
    """Count a whole group of branches sharing *base* with one git invocation.

    `%(ahead-behind:)` (git 2.41) walks history once for all the refs it is
    given, which keeps a graph of N branches at one invocation per distinct
    parent rather than one per branch. Returns whether the pass produced counts;
    an older git that does not know the atom answers False and leaves the caller
    to fall back.
    """
    ref_format = FIELD_SEPARATOR.join(
        ("%(refname:short)", f"%(ahead-behind:{base})")
    )
    references = [f"refs/heads/{branch['name']}" for branch in group]
    try:
        lines = non_empty_lines(
            source.run("for-each-ref", f"--format={ref_format}", *references)
        )
    except GitError:
        return False
    by_name = {branch["name"]: branch for branch in group}
    counted = 0
    for line in lines:
        name, _, divergence = line.partition(FIELD_SEPARATOR)
        counts = divergence.split()
        if name not in by_name or len(counts) != 2:
            continue
        by_name[name]["ahead"] = int(counts[0])
        by_name[name]["behind"] = int(counts[1])
        counted += 1
    return counted == len(group)


def _count_group_per_branch(source: GitSource, base: str, group: list[dict[str, Any]]) -> None:
    """Count each branch in *group* against *base* with its own rev-list."""
    for branch in group:
        try:
            counts = source.run(
                "rev-list", "--left-right", "--count", f"{base}...{branch['name']}", "--"
            ).split()
        except GitError:
            # A base that no longer resolves leaves the counts at zero rather
            # than failing the whole graph.
            continue
        if len(counts) != 2:
            continue
        branch["behind"] = int(counts[0])
        branch["ahead"] = int(counts[1])
