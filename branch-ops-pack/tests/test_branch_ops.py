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

"""The git-source adapter and server-side topology derivation."""

import json
from pathlib import Path

import branch_ops
import fixture_repository
import pytest
from fixture_repository import add_clean_task, git

PACK_ROOT = Path(__file__).resolve().parents[1]


def branch_by_id(graph, branch_id):
    return next(entry for entry in graph["branches"] if entry["id"] == branch_id)


def test_graph_lists_every_local_branch(source, configuration):
    graph = branch_ops.build_graph(source, configuration)
    assert sorted(entry["id"] for entry in graph["branches"]) == [
        "develop",
        "master",
        "milestone/v2-auth",
        "release/1.5",
        "task/login-form",
    ]


def test_topology_is_derived_server_side(source, configuration):
    graph = branch_ops.build_graph(source, configuration)
    derived = {
        entry["id"]: (entry["type"], entry["parentId"], entry["strategy"])
        for entry in graph["branches"]
    }
    assert derived == {
        "master": ("master", None, None),
        "develop": ("develop", "master", "merge"),
        "milestone/v2-auth": ("milestone", "develop", "merge"),
        "task/login-form": ("task", "milestone/v2-auth", "squash"),
        "release/1.5": ("release", "master", "merge"),
    }


def test_ahead_and_behind_counts_match_the_fixture_divergence(source, configuration):
    graph = branch_ops.build_graph(source, configuration)
    counts = {
        entry["id"]: (entry["ahead"], entry["behind"]) for entry in graph["branches"]
    }
    assert counts == {
        "master": (0, 0),
        "develop": (2, 0),
        "milestone/v2-auth": (3, 0),
        "task/login-form": (3, 1),
        "release/1.5": (1, 0),
    }


def test_counts_are_parent_relative_despite_a_configured_upstream(
    source, configuration, workspace
):
    # A configured git upstream never displaces the derived parent: the counts
    # always describe the edge the graph draws and the write actions gate on.
    fixture_repository.git(
        workspace, "branch", "task/tracked", "milestone/v2-auth"
    )
    fixture_repository.git(
        workspace, "branch", "--set-upstream-to", "master", "task/tracked"
    )
    graph = branch_ops.build_graph(source, configuration)
    tracked = branch_by_id(graph, "task/tracked")
    assert tracked["parentId"] == "milestone/v2-auth"
    assert (tracked["ahead"], tracked["behind"]) == (0, 0)


def test_a_clone_with_tracking_branches_still_reports_parent_divergence(
    tmp_path, configuration
):
    # The case the workspace actually runs in: every local branch tracks its own
    # remote counterpart, so upstream-relative counts would be 0/0 everywhere.
    origin = fixture_repository.build(tmp_path / "origin")
    clone = tmp_path / "clone"
    fixture_repository.git(tmp_path, "clone", "--quiet", str(origin), str(clone))
    for name in ("develop", "milestone/v2-auth", "task/login-form"):
        fixture_repository.git(clone, "branch", "--track", name, f"origin/{name}")
    graph = branch_ops.build_graph(branch_ops.GitSource(clone), configuration)
    assert (
        branch_by_id(graph, "develop")["ahead"],
        branch_by_id(graph, "develop")["behind"],
    ) == (2, 0)
    assert (
        branch_by_id(graph, "task/login-form")["ahead"],
        branch_by_id(graph, "task/login-form")["behind"],
    ) == (3, 1)


def test_nearest_ancestor_picks_the_most_recent_milestone(
    source, configuration, workspace
):
    fixture_repository.git(
        workspace, "checkout", "--quiet", "-b", "milestone/v2-billing", "develop"
    )
    fixture_repository.commit(workspace, "Proration calculator")
    fixture_repository.git(
        workspace, "checkout", "--quiet", "-b", "task/invoice-pdf"
    )
    fixture_repository.commit(workspace, "Invoice PDF renderer")
    graph = branch_ops.build_graph(source, configuration)
    assert branch_by_id(graph, "task/invoice-pdf")["parentId"] == "milestone/v2-billing"
    assert branch_by_id(graph, "task/login-form")["parentId"] == "milestone/v2-auth"


def test_a_task_branched_off_the_fallback_is_not_attributed_to_a_milestone(
    source, configuration, workspace
):
    # The task carries no commit from any milestone, so it belongs to the
    # declared fallback even though it shares a merge base with every milestone.
    fixture_repository.git(workspace, "checkout", "--quiet", "develop")
    fixture_repository.commit(workspace, "Rotate service credentials")
    fixture_repository.git(
        workspace, "checkout", "--quiet", "-b", "task/standalone"
    )
    fixture_repository.commit(workspace, "Standalone chore")
    graph = branch_ops.build_graph(source, configuration)
    assert branch_by_id(graph, "task/standalone")["parentId"] == "develop"


def test_unmatched_upstream_falls_back_to_the_root_trunk(source, workspace):
    configuration = branch_ops.load_configuration(Path("/nonexistent-workspace"))
    configuration["types"] = [
        entry for entry in configuration["types"] if entry["id"] != "develop"
    ]
    fixture_repository.git(workspace, "branch", "--delete", "--force", "develop")
    graph = branch_ops.build_graph(source, configuration)
    assert branch_by_id(graph, "milestone/v2-auth")["parentId"] == "master"


def _repository(path, trunk, *others):
    path.mkdir()
    fixture_repository.git(path, "init", "--quiet", f"--initial-branch={trunk}")
    fixture_repository.git(path, "config", "user.email", "pack@artalized.test")
    fixture_repository.git(path, "config", "user.name", "Pack Author")
    fixture_repository.commit(path, "Initial commit")
    for name in others:
        fixture_repository.git(path, "branch", name)
    return path


@pytest.mark.parametrize(
    ("trunk", "others", "remote_default", "expected"),
    [
        ("main", ["feature/cart"], None, "main"),
        ("main", ["develop", "feature/cart"], None, "main"),
        ("main", ["develop", "feature/cart"], "develop", "main"),
        ("main", ["master", "feature/cart"], "master", "master"),
        ("stable", ["feature/cart"], "stable", "stable"),
        ("trunk", ["feature/cart"], None, "trunk"),
        ("only", [], None, "only"),
    ],
)
def test_the_trunk_is_found_without_configuration(
    tmp_path, trunk, others, remote_default, expected
):
    repository = _repository(tmp_path / "shop", trunk, *others)
    if remote_default:
        fixture_repository.git(
            repository, "update-ref", f"refs/remotes/origin/{remote_default}", "HEAD"
        )
        fixture_repository.git(
            repository,
            "symbolic-ref",
            "refs/remotes/origin/HEAD",
            f"refs/remotes/origin/{remote_default}",
        )
    configuration = branch_ops.load_configuration(repository)
    assert configuration["root"] == expected
    assert configuration["repoLabel"] == "shop"

    graph = branch_ops.build_graph(branch_ops.GitSource(repository), configuration)
    assert branch_by_id(graph, expected)["type"] == "master"
    assert branch_by_id(graph, expected)["parentId"] is None
    if others:
        parent = "develop" if "develop" in others else expected
        assert branch_by_id(graph, "feature/cart")["parentId"] == parent


def test_explicit_parent_override_wins(source, configuration):
    configuration["parents"] = {"task/login-form": "develop"}
    graph = branch_ops.build_graph(source, configuration)
    assert branch_by_id(graph, "task/login-form")["parentId"] == "develop"


def test_empty_repository_yields_an_empty_graph(tmp_path, configuration):
    empty = tmp_path / "empty"
    empty.mkdir()
    fixture_repository.git(empty, "init", "--quiet", "--initial-branch=master")
    graph = branch_ops.build_graph(branch_ops.GitSource(empty), configuration)
    assert graph == {"branches": []}


def test_commits_flag_those_already_on_the_parent(source, configuration):
    result = branch_ops.build_commits(source, configuration, "task/login-form")
    assert result["branchId"] == "task/login-form"
    ahead = [entry for entry in result["commits"] if not entry["onParent"]]
    assert [entry["message"] for entry in ahead] == [
        "Accessibility labels",
        "Password reveal toggle",
        "Inline validation states",
    ]
    assert any(entry["onParent"] for entry in result["commits"])
    assert all(entry["author"] == "Fixture Author" for entry in result["commits"])
    assert all(entry["mins"] >= 0 for entry in result["commits"])
    assert all(entry["hash"] for entry in result["commits"])


def test_a_branch_named_like_a_folder_is_read(source, configuration):
    graph = branch_ops.build_graph(source, configuration)
    commits = branch_ops.build_commits(source, configuration, "task/login-form")
    (source.repository_path / "task" / "login-form").mkdir(parents=True)
    assert branch_ops.build_commits(source, configuration, "task/login-form") == commits
    assert branch_ops.build_graph(source, configuration) == graph


def test_commits_on_a_root_branch_are_never_flagged(source, configuration):
    result = branch_ops.build_commits(source, configuration, "master")
    assert result["commits"]
    assert not any(entry["onParent"] for entry in result["commits"])


def test_commits_without_type_rules_treat_every_branch_as_a_root(source, configuration):
    # A workspace override of `types` to an empty list is a supported
    # configuration: it derives no topology, so no commit is on a parent.
    configuration["types"] = []
    result = branch_ops.build_commits(source, configuration, "task/login-form")
    assert result["branchId"] == "task/login-form"
    assert result["commits"]
    assert not any(entry["onParent"] for entry in result["commits"])


def test_without_type_rules_a_parent_override_derives_no_topology_either(
    source, configuration
):
    # An explicit parent override must not resurrect topology on the commits
    # path that the graph path does not report: both derive nothing when the
    # configuration carries no type rules.
    configuration["types"] = []
    configuration["parents"] = {"task/login-form": "master"}
    graph = branch_ops.build_graph(source, configuration)
    assert branch_by_id(graph, "task/login-form")["parentId"] is None
    result = branch_ops.build_commits(source, configuration, "task/login-form")
    assert result["commits"]
    assert not any(entry["onParent"] for entry in result["commits"])


def test_commits_honour_the_configured_limit(source, configuration):
    configuration["commitLimit"] = 2
    result = branch_ops.build_commits(source, configuration, "task/login-form")
    assert len(result["commits"]) == 2


def test_commits_for_an_unknown_branch_are_empty(source, configuration):
    result = branch_ops.build_commits(source, configuration, "task/does-not-exist")
    assert result == {"branchId": "task/does-not-exist", "commits": []}


def test_config_payload_carries_labels_and_rendering_hints(configuration):
    result = branch_ops.build_config(configuration)
    assert result["root"] == "master"
    assert result["repoLabel"]
    assert result["strategyLabels"]["squash"] == "squash & merge"


def test_config_payload_serves_the_full_topology_type_table(configuration):
    result = branch_ops.build_config(configuration)
    assert result["types"] == configuration["types"]
    assert result["fallbackType"] == configuration["fallbackType"]
    for served in result["types"]:
        assert set(served) == {"id", "label", "match", "upstream", "strategy"}
    task = next(entry for entry in result["types"] if entry["id"] == "task")
    assert task["match"] == "^task/"
    assert task["strategy"] == "squash"
    assert task["upstream"] == {
        "rule": "nearest-ancestor",
        "among": "milestone",
        "fallback": "develop",
    }


def test_an_unmatched_branch_is_classified_with_the_declared_fallback_type(
    source, configuration, workspace
):
    fixture_repository.git(workspace, "checkout", "--quiet", "master")
    fixture_repository.git(workspace, "checkout", "--quiet", "-b", "spike/no-pattern")
    fixture_repository.commit(workspace, "Exploratory spike")
    graph = branch_ops.build_graph(source, configuration)
    unmatched = branch_by_id(graph, "spike/no-pattern")
    assert unmatched["type"] == configuration["fallbackType"]
    # The last-declared type is what the implicit fallback would have picked.
    assert unmatched["type"] != configuration["types"][-1]["id"]
    assert unmatched["strategy"] == "squash"


def test_a_fallback_type_naming_no_known_type_is_refused_at_load_time(tmp_path):
    workspace = tmp_path / "workspace"
    (workspace / ".artalized").mkdir(parents=True)
    (workspace / ".artalized" / "branch-ops.json").write_text(
        json.dumps({"fallbackType": "nonexistent"})
    )
    with pytest.raises(ValueError, match="fallbackType"):
        branch_ops.load_configuration(workspace)


def test_workspace_overrides_the_packaged_configuration(tmp_path):
    workspace = tmp_path / "workspace"
    (workspace / ".artalized").mkdir(parents=True)
    (workspace / ".artalized" / "branch-ops.json").write_text(
        json.dumps({"repoLabel": "acme / web-platform"})
    )
    configuration = branch_ops.load_configuration(workspace)
    assert configuration["repoLabel"] == "acme / web-platform"
    assert configuration["root"] == "master"
    assert (
        branch_ops.repository_path_for(workspace, configuration) == workspace.resolve()
    )


def test_a_redirected_repository_path_is_refused(tmp_path):
    # The platform's git.refs watch observes the workspace root only, so a
    # redirected repository would serve a live feed that never updates.
    with pytest.raises(ValueError, match="repositoryPath"):
        branch_ops.repository_path_for(tmp_path, {"repositoryPath": "repo"})


def test_repository_path_defaults_to_the_workspace_root(tmp_path):
    configuration = branch_ops.load_configuration(tmp_path)
    assert branch_ops.repository_path_for(tmp_path, configuration) == tmp_path.resolve()


def test_git_failure_is_reported_as_a_git_error(tmp_path):
    source = branch_ops.GitSource(tmp_path)
    with pytest.raises(branch_ops.GitError):
        source.run("rev-parse", "HEAD")


def test_declared_handlers_exist_and_are_executable():
    declaration = json.loads((PACK_ROOT / "capabilities.json").read_text())
    for capability in declaration["capabilities"]:
        handler = PACK_ROOT / capability["handler"]["path"]
        assert handler.is_file()
        assert handler.stat().st_mode & 0o111


def squash_task(workspace, name):
    git(workspace, "checkout", "--quiet", "milestone/v2-auth")
    git(workspace, "merge", "--squash", name)
    git(workspace, "commit", "--quiet", "--message", f"Integrate {name} (squashed)")


def is_merged(source, configuration, name):
    return branch_by_id(branch_ops.build_graph(source, configuration), name)["merged"]


def ahead_of(source, configuration, name):
    return branch_by_id(branch_ops.build_graph(source, configuration), name)["ahead"]


def test_a_squashed_branch_has_nothing_left_to_integrate(source, configuration, workspace):
    task = add_clean_task(workspace)
    assert ahead_of(source, configuration, task) > 0
    assert not is_merged(source, configuration, task)

    squash_task(workspace, task)
    assert ahead_of(source, configuration, task) == 0
    assert is_merged(source, configuration, task)
    listed = branch_ops.build_commits(source, configuration, task)["commits"]
    assert all(entry["onParent"] for entry in listed)

    # An update brings the squash commit in as a merge, which is no new work.
    git(workspace, "checkout", "--quiet", task)
    git(workspace, "merge", "--quiet", "--no-edit", "milestone/v2-auth")
    assert ahead_of(source, configuration, task) == 0


def test_the_graph_says_which_branches_a_clean_up_keeps(source, configuration, workspace):
    git(workspace, "branch", "requirements")
    git(workspace, "checkout", "--quiet", "task/login-form")
    kept = {
        branch["name"]: branch["keptBecause"]
        for branch in branch_ops.build_graph(source, configuration)["branches"]
    }
    assert kept["requirements"] == "long-lived"
    assert kept["task/login-form"] == f"open in {workspace}"
    assert kept["develop"] is None


def test_a_reverted_squash_can_be_integrated_again(source, configuration, workspace):
    task = add_clean_task(workspace)
    squash_task(workspace, task)
    git(workspace, "revert", "--no-edit", "HEAD")
    assert ahead_of(source, configuration, task) > 0


def change_widget(workspace, content, message="Rework the widget"):
    (workspace / "widget.txt").write_text(content)
    git(workspace, "commit", "--quiet", "--all", "--message", message)


def test_a_squash_is_recognised_after_the_parent_changed_the_same_lines(source, configuration, workspace):
    task = add_clean_task(workspace)
    squash_task(workspace, task)
    change_widget(workspace, "Something else\n")
    change_widget(workspace, "Something else again\n")

    assert is_merged(source, configuration, task)
    assert ahead_of(source, configuration, task) == 0
    listed = branch_ops.build_commits(source, configuration, task)["commits"]
    assert all(entry["onParent"] for entry in listed)


def test_a_squash_that_was_reverted_and_replaced_is_not_merged(source, configuration, workspace):
    task = add_clean_task(workspace)
    squash_task(workspace, task)
    git(workspace, "revert", "--no-edit", "HEAD")
    (workspace / "widget.txt").write_text("Another widget\n")
    git(workspace, "add", "widget.txt")
    git(workspace, "commit", "--quiet", "--message", "Another widget")
    assert not is_merged(source, configuration, task)


def test_a_branch_that_went_on_after_its_squash_is_not_merged(source, configuration, workspace):
    task = add_clean_task(workspace)
    squash_task(workspace, task)
    change_widget(workspace, "Something else\n")
    git(workspace, "checkout", "--quiet", task)
    change_widget(workspace, "More work\n", "More work")
    assert not is_merged(source, configuration, task)


def test_a_conflict_without_a_squash_is_not_merged(source, configuration):
    assert not is_merged(source, configuration, "task/login-form")


def test_a_binary_file_in_conflict_never_counts_as_merged(source, configuration, workspace):
    task = "task/logo"
    git(workspace, "checkout", "--quiet", "-b", task, "milestone/v2-auth")
    (workspace / "logo.png").write_bytes(b"\0one")
    git(workspace, "add", "logo.png")
    git(workspace, "commit", "--quiet", "--message", "Add the logo")
    git(workspace, "checkout", "--quiet", "milestone/v2-auth")
    (workspace / "logo.png").write_bytes(b"\0two")
    git(workspace, "add", "logo.png")
    git(workspace, "commit", "--quiet", "--message", "Add another logo")
    assert not is_merged(source, configuration, task)


def test_the_squash_check_writes_nothing_to_the_repository(source, configuration, workspace):
    add_clean_task(workspace)
    objects = workspace / ".git/objects"
    before = sorted(objects.rglob("*"))
    branch_ops.build_graph(source, configuration)
    assert sorted(objects.rglob("*")) == before
