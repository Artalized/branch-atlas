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

"""Unit tests for the sandbox-mode transcript comparison."""

import pytest
from compare_sandbox_runs import (
    EXIT_DIFFERENCE,
    EXIT_EQUIVALENT,
    EXIT_HOST_PRECONDITION,
    classify_host_precondition,
    compare_runs,
    evaluate,
    normalize_detail,
    parse_transcript,
    report_shared_checks,
    shared_check_differences,
)

PYTHON_STAGE = """
Starting the dev-identities server on 127.0.0.1:8971 ...
PASS  TC-006a discovery: the discovery document advertises the version
PASS  TC-006g query: branch-graph is served as an addressed envelope
"""

DART_STAGE = """
PASS  TC-006p read: the client read model carries the served branch graph  -- 4 branches
PASS  TC-006r write: the reconcile arrived on the live subscription  -- 2 pushed frames during the write
"""


ENGINE_SANDBOX_INIT_FAILURE = (
    "Node 'review' could not be started: the extension sandbox failed to initialise "
    "(bwrap: execvp /home/user/.venv/bin/artalized-mock-agent: No such file or directory). "
    "This is a host configuration problem, not a failure of the node's own code."
)


def transcript(*stages: str) -> str:
    return "\n".join(stages)


def test_parse_transcript_reads_both_stage_formats():
    parsed = parse_transcript(transcript(PYTHON_STAGE, DART_STAGE))

    assert set(parsed) == {
        "TC-006a discovery: the discovery document advertises the version",
        "TC-006g query: branch-graph is served as an addressed envelope",
        "TC-006p read: the client read model carries the served branch graph",
        "TC-006r write: the reconcile arrived on the live subscription",
    }
    assert all(result.status == "PASS" for result in parsed.values())
    assert (
        parsed["TC-006p read: the client read model carries the served branch graph"].detail
        == "4 branches"
    )


def test_parse_transcript_ignores_non_check_output():
    parsed = parse_transcript("Server ready: discovery answering\nRESULT: ALL PASS\n")

    assert parsed == {}


def test_parse_transcript_keeps_the_last_verdict_for_a_repeated_label():
    parsed = parse_transcript("FAIL  TC-001 a check\nPASS  TC-001 a check\n")

    assert parsed["TC-001 a check"].status == "PASS"


@pytest.mark.parametrize(
    "detail",
    [
        "run 7b3f2a10-9c4d-4e2f-8a1b-0c9d8e7f6a5b settled",
        "run 3f9ac21 settled",
        "run started 2026-08-12T09:15:04 settled",
        "run settled in 12.4s",
        "run settled after 2 pushed frames",
    ],
)
def test_normalize_detail_masks_run_identity_and_timing(detail):
    assert "<masked>" in normalize_detail(detail)


def test_normalize_detail_keeps_material_content():
    normalized = normalize_detail("ahead 0 -> 0, behind 1 -> 2")

    assert normalized == "ahead 0 -> 0, behind 1 -> 2"


def test_compare_runs_tolerates_run_identity_and_timing():
    enforced = parse_transcript("PASS  TC-006r write: settled  -- run 3f9ac21 in 12.4s")
    disabled = parse_transcript("PASS  TC-006r write: settled  -- run 8b21cd4 in 31.9s")

    assert compare_runs(enforced, disabled) == []


def test_compare_runs_reports_a_material_detail_difference():
    enforced = parse_transcript("PASS  TC-006p read: graph served  -- 4 branches")
    disabled = parse_transcript("PASS  TC-006p read: graph served  -- 5 branches")

    differences = compare_runs(enforced, disabled)

    assert len(differences) == 1
    assert "detail differs for TC-006p read: graph served" in differences[0]


def test_compare_runs_reports_a_verdict_difference():
    enforced = parse_transcript("FAIL  TC-006g query: served")
    disabled = parse_transcript("PASS  TC-006g query: served")

    assert compare_runs(enforced, disabled) == [
        "verdict differs for TC-006g query: served: enforced=FAIL disabled=PASS"
    ]


def test_compare_runs_reports_a_check_missing_from_one_run():
    enforced = parse_transcript("PASS  TC-006g query: served\nPASS  TC-006j subscribe: released")
    disabled = parse_transcript("PASS  TC-006g query: served")

    assert compare_runs(enforced, disabled) == [
        "check only present under enforced: TC-006j subscribe: released"
    ]


@pytest.mark.parametrize(
    ("output", "expected"),
    [
        ("ERROR: bwrap not found on PATH", "bwrap-missing"),
        ("bwrap: setting up uid map: Permission denied", "user-namespaces-denied"),
        ("the kernel denies unprivileged user namespaces", "user-namespaces-denied"),
        ("/usr/bin/env: 'python3.13': bad interpreter", "interpreter-unresolvable"),
        ("engine refused to start: a sandbox could not be established", "sandbox-unavailable"),
        (ENGINE_SANDBOX_INIT_FAILURE, "interpreter-unresolvable"),
    ],
)
def test_classify_host_precondition_names_the_reason(output, expected):
    assert classify_host_precondition(output) == expected


def test_classify_host_precondition_is_none_for_an_ordinary_failure():
    assert classify_host_precondition("FAIL  TC-006m autonomous integrate: the run failed") is None


def test_evaluate_passes_when_both_modes_agree():
    both = transcript(PYTHON_STAGE, DART_STAGE)

    status, lines = evaluate(both, both, enforced_exit=0, disabled_exit=0)

    assert status == EXIT_EQUIVALENT
    assert lines[0].startswith("EQUIVALENT: 4 checks agree")


def test_evaluate_fails_on_a_disagreement():
    enforced = "PASS  TC-006p read: graph served  -- 4 branches"
    disabled = "PASS  TC-006p read: graph served  -- 5 branches"

    status, lines = evaluate(enforced, disabled, enforced_exit=0, disabled_exit=0)

    assert status == EXIT_DIFFERENCE
    assert any("detail differs" in line for line in lines)


def test_evaluate_fails_when_a_run_reported_a_failing_check():
    enforced = "FAIL  TC-006m autonomous integrate: completed"
    disabled = "FAIL  TC-006m autonomous integrate: completed"

    status, lines = evaluate(enforced, disabled, enforced_exit=0, disabled_exit=0)

    assert status == EXIT_DIFFERENCE
    assert any("failing checks" in line for line in lines)


def test_evaluate_reports_a_host_precondition_distinguishably():
    status, lines = evaluate(
        "",
        DART_STAGE,
        enforced_exit=1,
        disabled_exit=0,
        enforced_log="bwrap: setting up uid map: Permission denied",
    )

    assert status == EXIT_HOST_PRECONDITION
    assert "user-namespaces-denied" in lines[0]


def test_evaluate_does_not_excuse_an_unexplained_enforced_failure():
    status, lines = evaluate(
        "FAIL  TC-006m autonomous integrate: completed",
        DART_STAGE,
        enforced_exit=1,
        disabled_exit=0,
        enforced_log="the run failed on its review gate",
    )

    assert status == EXIT_DIFFERENCE
    assert "no recognised host-capability reason" in lines[0]


def test_evaluate_fails_when_the_disabled_run_failed():
    status, lines = evaluate(PYTHON_STAGE, "", enforced_exit=0, disabled_exit=1)

    assert status == EXIT_DIFFERENCE
    assert "the disabled run failed" in lines[0]


def test_evaluate_fails_when_a_transcript_carried_no_checks():
    status, lines = evaluate(PYTHON_STAGE, "no checks here", enforced_exit=0, disabled_exit=0)

    assert status == EXIT_DIFFERENCE
    assert "carried no checks" in lines[0]


def test_report_shared_checks_counts_agreement_without_claiming_a_verdict():
    enforced = "PASS  TC-006g query: served\nFAIL  TC-006m integrate: completed"
    disabled = "PASS  TC-006g query: served\nPASS  TC-006m integrate: completed"

    lines = report_shared_checks(enforced, disabled)

    assert lines[0] == (
        "Informational: 1 of 2 shared checks agreed before confinement could not be established."
    )
    assert any("Informational difference: verdict differs" in line for line in lines)


def test_report_shared_checks_handles_a_run_that_produced_nothing():
    assert report_shared_checks("", DART_STAGE) == ["Informational: the two runs shared no checks."]


def test_evaluate_reports_shared_checks_alongside_the_host_precondition():
    enforced = "PASS  TC-006g query: served\nbwrap: setting up uid map: Permission denied"
    disabled = "PASS  TC-006g query: served"

    status, lines = evaluate(enforced, disabled, enforced_exit=1, disabled_exit=0)

    assert status == EXIT_HOST_PRECONDITION
    assert any("1 of 1 shared checks agreed" in line for line in lines)


def test_shared_check_differences_compares_only_the_checks_both_runs_reached():
    enforced = "PASS  TC-006g query: served  -- 4 branches"
    disabled = "PASS  TC-006g query: served  -- 4 branches\nPASS  TC-006r write: settled"

    differences, shared_count = shared_check_differences(enforced, disabled)

    assert differences == []
    assert shared_count == 1


def test_evaluate_fails_on_a_read_check_disagreement_under_a_host_precondition():
    enforced = (
        "PASS  TC-006p read: graph served  -- 4 branches\n"
        "bwrap: setting up uid map: Permission denied"
    )
    disabled = "PASS  TC-006p read: graph served  -- 5 branches"

    status, lines = evaluate(enforced, disabled, enforced_exit=1, disabled_exit=0)

    assert status == EXIT_DIFFERENCE
    assert "disagreed on checks observed under confinement" in lines[0]
    assert "user-namespaces-denied" in lines[1]
    assert any("detail differs for TC-006p read: graph served" in line for line in lines)


def test_evaluate_fails_on_a_verdict_disagreement_reported_before_confinement_failed():
    enforced = (
        "FAIL  TC-006g query: branch-graph is served as an addressed envelope\n"
        "the extension sandbox failed to initialise (bad interpreter)"
    )
    disabled = "PASS  TC-006g query: branch-graph is served as an addressed envelope"

    status, lines = evaluate(enforced, disabled, enforced_exit=1, disabled_exit=0)

    assert status == EXIT_DIFFERENCE
    assert any("verdict differs" in line for line in lines)


def test_evaluate_keeps_the_precondition_for_checks_that_failed_after_confinement_failed():
    """The write-path checks fail *because* the sandbox failed; that is the precondition."""
    enforced = (
        "PASS  TC-006g query: served\n"
        "FAIL  TC-006m autonomous integrate: the run completed autonomously  "
        "-- the extension sandbox failed to initialise (bwrap: execvp /venv/bin/agent: "
        "No such file or directory)\n"
        "FAIL  TC-006m autonomous integrate: the integration landed on milestone/v2-auth"
    )
    disabled = (
        "PASS  TC-006g query: served\n"
        "PASS  TC-006m autonomous integrate: the run completed autonomously\n"
        "PASS  TC-006m autonomous integrate: the integration landed on milestone/v2-auth"
    )

    status, lines = evaluate(enforced, disabled, enforced_exit=1, disabled_exit=0)

    assert status == EXIT_HOST_PRECONDITION
    assert any("1 of 3 shared checks agreed" in line for line in lines)


def test_evaluate_escalates_a_non_failure_disagreement_when_only_the_log_names_the_reason():
    enforced = "PASS  TC-006p read: graph served  -- 4 branches"
    disabled = "PASS  TC-006p read: graph served  -- 5 branches"

    status, lines = evaluate(
        enforced,
        disabled,
        enforced_exit=1,
        disabled_exit=0,
        enforced_log="bwrap: setting up uid map: Permission denied",
    )

    assert status == EXIT_DIFFERENCE
    assert any("detail differs" in line for line in lines)


def test_evaluate_excuses_an_enforced_failure_when_only_the_log_names_the_reason():
    enforced = "PASS  TC-006g query: served\nFAIL  TC-006m integrate: completed"
    disabled = "PASS  TC-006g query: served\nPASS  TC-006m integrate: completed"

    status, _ = evaluate(
        enforced,
        disabled,
        enforced_exit=1,
        disabled_exit=0,
        enforced_log="bwrap: setting up uid map: Permission denied",
    )

    assert status == EXIT_HOST_PRECONDITION
