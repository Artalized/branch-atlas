#!/usr/bin/env python3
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
"""Write what the downloads folder of a release says about it: latest.json and SHA256SUMS.

The website reads latest.json for its download button. This script uploads nothing;
tool/release.sh does.

Usage:
    tool/release_manifest.py --package FILE --tag vX.Y.Z --stage DIR --base-url URL
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import quote

PACKAGE_NAME = re.compile(r"branch_atlas-(?P<build>(?P<version>\d+\.\d+\.\d+)\+\d+)-linux-x64\.tar\.gz")


def describe(package: Path, tag: str, base_url: str, now: datetime) -> dict:
    """Describe *package* as the release *tag*, in the form that the website reads."""
    match = PACKAGE_NAME.fullmatch(package.name)
    if match is None:
        raise ValueError(f"{package.name} is not a publishable Linux package")
    if tag != f"v{match['version']}":
        raise ValueError(f"{package.name} is not {tag}")
    release_url = f"{base_url.rstrip('/')}/{tag}/"
    return {
        "version": match["version"],
        "build": match["build"],
        "tag": tag,
        "published_at": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "release_url": release_url,
        "assets": [
            {
                "platform": "linux",
                "name": package.name,
                "url": release_url + quote(package.name),
                "sha256": hashlib.sha256(package.read_bytes()).hexdigest(),
                "size": package.stat().st_size,
            }
        ],
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--package", required=True, type=Path)
    parser.add_argument("--tag", required=True)
    parser.add_argument("--stage", required=True, type=Path)
    parser.add_argument("--base-url", required=True)
    options = parser.parse_args(argv)
    try:
        manifest = describe(options.package, options.tag, options.base_url, datetime.now(timezone.utc))
    except (OSError, ValueError) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1
    (options.stage / "latest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    sums = "".join(f"{asset['sha256']}  {asset['name']}\n" for asset in manifest["assets"])
    (options.stage / options.tag / "SHA256SUMS").write_text(sums, encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
