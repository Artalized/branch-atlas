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

"""Shared fixtures: a fixture repository and the packaged configuration."""

from pathlib import Path
from typing import Any

import branch_ops
import fixture_repository
import pytest

PACK_ROOT = Path(__file__).resolve().parents[1]
NO_WORKSPACE = Path("/nonexistent-workspace")


@pytest.fixture
def workspace(tmp_path: Path) -> Path:
    """A workspace whose root is itself the repository the pack reads."""
    return fixture_repository.build(tmp_path / "workspace")


@pytest.fixture
def configuration() -> dict[str, Any]:
    """The packaged topology, with no workspace override applied."""
    return branch_ops.load_configuration(NO_WORKSPACE)


@pytest.fixture
def source(workspace: Path) -> branch_ops.GitSource:
    return branch_ops.GitSource(workspace)
