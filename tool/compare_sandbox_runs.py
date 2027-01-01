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

"""Compare two live-verification transcripts taken under different sandbox modes.

The add-on's stake in the platform's extension sandbox is that confinement is
transparent to it: the client's own read and write bindings must observe the
same thing whether the engine runs pack code confined or directly on the host.
``tool/verify-sandbox-equivalence.sh`` produces the two transcripts by driving
``tool/verify-real-server.sh`` once with ``--sandbox enforced`` and once with
``--sandbox disabled``; this module decides whether they agree.

Three outcomes are kept distinct, because collapsing them is exactly how a
confinement guarantee stops being verified:

- **Equivalent** (exit 0) -- every check appears in both runs with the same
  verdict, and every detail agrees once run identity and timing are masked.
- **Difference** (exit 1) -- a check is missing, disagrees, or carries a
  materially different detail; also a genuine failure inside either run. This
  outcome wins even when the enforced run later stopped on a host precondition,
  for the checks it reported while confinement still held -- the read binding is
  served by a confined capability handler on every host, so its verdict is
  always answerable.
- **Host precondition** (exit 3) -- the enforced run could not establish
  confinement for a named host-capability reason (no ``bwrap``, unprivileged
  user namespaces denied, an unresolvable interpreter shebang) *and* every check
  it reported before that point agreed with the disabled run. This is not a pass
  and not an equivalence failure: only what the enforced run could not observe
  is unanswered.
"""

import argparse
import re
import sys
from dataclasses import dataclass
from pathlib import Path

EXIT_EQUIVALENT = 0
EXIT_DIFFERENCE = 1
EXIT_USAGE = 2
EXIT_HOST_PRECONDITION = 3

# One PASS/FAIL line as both verification stages print it. The Python stage
# separates its detail with an em dash, the Dart stage with a double hyphen.
_CHECK_LINE = re.compile(r"^(PASS|FAIL)\s\s(?P<body>.+?)\s*$")
_DETAIL_SEPARATOR = re.compile(r"\s+(?:--|—)\s+")

# Tokens that legitimately differ between two runs of the same sequence: a run
# is a fresh run with its own identity, and it takes its own amount of time and
# delivers its pushed frames on its own schedule. Everything else must agree.
_VOLATILE_TOKENS = [
    re.compile(r"\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b", re.IGNORECASE),
    re.compile(r"\b[0-9a-f]{7,40}\b", re.IGNORECASE),
    re.compile(r"\b\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:\.\d+)?\b"),
    re.compile(r"\b\d+(?:\.\d+)?\s?(?:ms|s|sec|seconds|m|min|minutes)\b"),
    re.compile(r"\b\d+\s+(?:pushed\s+)?frames?\b"),
]

_HOST_PRECONDITIONS = [
    (
        "bwrap-missing",
        re.compile(r"bwrap[^\n]{0,60}not found|no such file[^\n]{0,40}bwrap|requires[^\n]{0,40}bwrap", re.IGNORECASE),
    ),
    (
        "user-namespaces-denied",
        re.compile(
            r"unprivileged user namespace|user namespaces?[^\n]{0,40}(?:denied|disabled|not permitted)"
            r"|bwrap:[^\n]{0,80}(?:namespace|uid map|permission denied)",
            re.IGNORECASE,
        ),
    ),
    (
        "interpreter-unresolvable",
        # execvp reporting ENOENT on a path that exists on the host is how a
        # missing shebang interpreter surfaces from inside the namespace: the
        # script is bound, the interpreter its first line names is not.
        re.compile(
            r"bad interpreter|exec format error|interpreter[^\n]{0,40}not (?:found|resolve)"
            r"|sandbox failed to initiali[sz]e|execvp[^\n]{0,200}no such file or directory",
            re.IGNORECASE,
        ),
    ),
    (
        "sandbox-unavailable",
        re.compile(
            r"sandbox[^\n]{0,60}(?:could not be established|cannot be established|unavailable)"
            r"|refus\w+ to start[^\n]{0,60}sandbox|host configuration",
            re.IGNORECASE,
        ),
    ),
]


@dataclass(frozen=True)
class CheckResult:
    """One verification check as a transcript reported it."""

    label: str
    status: str
    detail: str


def normalize_detail(detail: str) -> str:
    """Mask run-identity and timing tokens so only material content compares.

    A second run of the same sequence mints new run ids, lands new commit
    hashes, takes its own time, and delivers pushed frames on its own schedule.
    Those are the differences the comparison is required to tolerate; masking
    them here is what keeps every other difference a failure.
    """
    normalized = detail
    for pattern in _VOLATILE_TOKENS:
        normalized = pattern.sub("<masked>", normalized)
    return " ".join(normalized.split())


def parse_transcript(text: str) -> dict[str, CheckResult]:
    """Extract the PASS/FAIL checks a verification transcript reported.

    Later occurrences of a label overwrite earlier ones, matching how both
    stages treat a repeated check: the last verdict is the one that stands.
    """
    results: dict[str, CheckResult] = {}
    for line in text.splitlines():
        match = _CHECK_LINE.match(line)
        if match is None:
            continue
        parts = _DETAIL_SEPARATOR.split(match.group("body"), maxsplit=1)
        label = parts[0].strip()
        detail = normalize_detail(parts[1]) if len(parts) > 1 else ""
        results[label] = CheckResult(label=label, status=match.group(1), detail=detail)
    return results


def compare_runs(
    enforced: dict[str, CheckResult],
    disabled: dict[str, CheckResult],
) -> list[str]:
    """Return one description per material difference between the two runs."""
    differences: list[str] = []
    for label in sorted(set(enforced) - set(disabled)):
        differences.append(f"check only present under enforced: {label}")
    for label in sorted(set(disabled) - set(enforced)):
        differences.append(f"check only present under disabled: {label}")
    for label in sorted(set(enforced) & set(disabled)):
        left, right = enforced[label], disabled[label]
        if left.status != right.status:
            differences.append(
                f"verdict differs for {label}: enforced={left.status} disabled={right.status}"
            )
        elif left.detail != right.detail:
            differences.append(
                f"detail differs for {label}: enforced='{left.detail}' disabled='{right.detail}'"
            )
    return differences


def classify_host_precondition(*texts: str) -> str | None:
    """Name the host-capability reason confinement could not be established.

    Returns ``None`` when nothing in the given output points at one, which is
    what keeps a genuine equivalence failure from being excused as a host
    limitation.
    """
    haystack = "\n".join(text for text in texts if text)
    if not haystack:
        return None
    for name, pattern in _HOST_PRECONDITIONS:
        if pattern.search(haystack):
            return name
    return None


def _read(path: Path | None) -> str:
    """Return the file's text, or the empty string when it is absent."""
    if path is None or not path.is_file():
        return ""
    return path.read_text(errors="replace")


def shared_check_differences(enforced_text: str, disabled_text: str) -> tuple[list[str], int]:
    """Compare only the checks both runs reached; return the differences and the shared count.

    A run that stopped early still reached checks, and those checks were
    genuinely observed under both modes. Comparing them is what keeps the read
    binding -- served by the confined pack capability handler and reached on
    every host -- answerable even when the write path was never reached.
    """
    enforced = parse_transcript(enforced_text)
    disabled = parse_transcript(disabled_text)
    shared = sorted(set(enforced) & set(disabled))
    differences = compare_runs(
        {label: enforced[label] for label in shared},
        {label: disabled[label] for label in shared},
    )
    return differences, len(shared)


def _precondition_marker_index(lines: list[str]) -> int | None:
    """Index of the first line naming a host-capability reason, or ``None``."""
    for index, line in enumerate(lines):
        for _, pattern in _HOST_PRECONDITIONS:
            if pattern.search(line):
                return index
    return None


def confinement_scoped_differences(enforced_text: str, disabled_text: str) -> list[str]:
    """Return the differences a named host precondition cannot account for.

    Amendment AC-007 makes the read binding's equivalence verdict required on
    every host: it is served by the confined pack capability handler and both
    runs reach it. Only the write path may be left unanswered where confinement
    cannot be established. So a disagreement among the checks the enforced run
    reported *before* confinement failed is an equivalence failure, while the
    checks it reported afterwards are downstream of that failure and are left to
    the informational report.
    """
    enforced_lines = enforced_text.splitlines()
    marker = _precondition_marker_index(enforced_lines)
    disabled = parse_transcript(disabled_text)
    if marker is None:
        # The reason was named only by the server log, so the point at which
        # confinement failed cannot be located in the transcript. Any check the
        # enforced run failed may be that failure surfacing; every other
        # disagreement still stands.
        enforced = {
            label: result
            for label, result in parse_transcript(enforced_text).items()
            if result.status != "FAIL"
        }
    else:
        enforced = parse_transcript("\n".join(enforced_lines[:marker]))

    shared = sorted(set(enforced) & set(disabled))
    return compare_runs(
        {label: enforced[label] for label in shared},
        {label: disabled[label] for label in shared},
    )


def report_shared_checks(enforced_text: str, disabled_text: str) -> list[str]:
    """Describe how the checks both runs did reach compare.

    Used only when the enforced run stopped on a host precondition and those
    shared checks agreed. It reports what was observed up to that point without
    claiming a verdict: the exit status still says the full comparison was not
    made.
    """
    differences, shared_count = shared_check_differences(enforced_text, disabled_text)
    if shared_count == 0:
        return ["Informational: the two runs shared no checks."]

    agreed = shared_count - len(differences)
    summary = (
        f"Informational: {agreed} of {shared_count} shared checks agreed before "
        "confinement could not be established."
    )
    lines = [summary]
    lines.extend(f"Informational difference: {difference}" for difference in differences)
    return lines


def evaluate(
    enforced_text: str,
    disabled_text: str,
    enforced_exit: int,
    disabled_exit: int,
    enforced_log: str = "",
) -> tuple[int, list[str]]:
    """Resolve the two runs into one exit status and its reported lines."""
    if enforced_exit != 0:
        precondition = classify_host_precondition(enforced_text, enforced_log)
        if precondition is not None:
            # Checks the enforced run reported while confinement still held were
            # genuinely observed under both modes. A disagreement among them is
            # an equivalence failure the host precondition does not excuse: it
            # is the read binding, which every host reaches, saying the two
            # modes were not the same.
            unexcused = confinement_scoped_differences(enforced_text, disabled_text)
            if unexcused:
                return EXIT_DIFFERENCE, [
                    "FAIL: the two sandbox modes disagreed on checks observed under confinement",
                    f"(the enforced run then stopped on a host precondition: {precondition})",
                    *unexcused,
                ]
            return EXIT_HOST_PRECONDITION, [
                f"HOST PRECONDITION: the enforced run could not establish confinement ({precondition})",
                "The comparison was not made. This is neither a pass nor an equivalence failure.",
                *report_shared_checks(enforced_text, disabled_text),
            ]
        return EXIT_DIFFERENCE, [
            f"FAIL: the enforced run failed (exit {enforced_exit}) for no recognised host-capability reason",
        ]
    if disabled_exit != 0:
        return EXIT_DIFFERENCE, [f"FAIL: the disabled run failed (exit {disabled_exit})"]

    enforced = parse_transcript(enforced_text)
    disabled = parse_transcript(disabled_text)
    if not enforced or not disabled:
        return EXIT_DIFFERENCE, ["FAIL: a transcript carried no checks to compare"]

    failed = sorted(
        label
        for source in (enforced, disabled)
        for label, result in source.items()
        if result.status == "FAIL"
    )
    if failed:
        return EXIT_DIFFERENCE, [f"FAIL: a run reported failing checks: {failed}"]

    differences = compare_runs(enforced, disabled)
    if differences:
        return EXIT_DIFFERENCE, ["FAIL: the two sandbox modes did not agree:", *differences]
    return EXIT_EQUIVALENT, [
        f"EQUIVALENT: {len(enforced)} checks agree under enforced and disabled confinement",
    ]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--enforced-transcript", required=True, type=Path)
    parser.add_argument("--disabled-transcript", required=True, type=Path)
    parser.add_argument("--enforced-log", type=Path, default=None)
    parser.add_argument("--enforced-exit", type=int, required=True)
    parser.add_argument("--disabled-exit", type=int, required=True)
    args = parser.parse_args()

    status, lines = evaluate(
        _read(args.enforced_transcript),
        _read(args.disabled_transcript),
        args.enforced_exit,
        args.disabled_exit,
        _read(args.enforced_log),
    )
    for line in lines:
        print(line)
    sys.exit(status)


if __name__ == "__main__":
    main()
