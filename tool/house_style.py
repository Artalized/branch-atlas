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
"""Generate the Dart house-style tokens from the pinned artifact.

house-style/pin.json names the version of the published tokens artifact, its URL and its checksum.
house-style/tokens.json is that artifact, byte for byte. Every generated file comes from it.

Subcommands:
  check            fail when the artifact does not match the pin, or a generated file is stale
  generate         verify the artifact against the pin, then rewrite the generated files
  fetch            download the pinned URL, and replace the artifact when the checksum matches

Standard library only. The upgrade procedure is in doc/house-style.md.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
import textwrap
import urllib.request
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
PIN = "house-style/pin.json"
ARTIFACT = "house-style/tokens.json"
OUTPUT = "app/lib/theme/house_style.g.dart"

_LINE = 80
_PALETTES = (("ramp", "AppColorRamp"), ("status", "StatusPalette"), ("kind", "NodeKindPalette"))
_NUMBERS = (
    ("space", "AppSpacing"),
    ("breakpoint", "AppBreakpointWidths"),
    ("elevation", "AppElevation"),
    ("stroke", "AppStroke"),
    ("opacity", "AppOpacity"),
    ("iconSize", "AppIconSize"),
)


class HouseStyleError(Exception):
    """The pin, the artifact or a generated file is not usable."""


def verify(pin: dict, artifact: bytes) -> dict:
    """The parsed artifact, once its checksum, version and URL agree with the pin."""
    digest = hashlib.sha256(artifact).hexdigest()
    if digest != pin["sha256"]:
        raise HouseStyleError(f"{ARTIFACT} has sha256 {digest}, but {PIN} pins {pin['sha256']}")
    source = json.loads(artifact)
    if source["version"] != pin["version"]:
        raise HouseStyleError(f"{ARTIFACT} is version {source['version']}, but {PIN} pins {pin['version']}")
    if f"/v{pin['version']}/" not in pin["url"]:
        raise HouseStyleError(f"{PIN}: the URL is not the one of version {pin['version']}")
    return source


def load(root: Path) -> dict:
    return verify(json.loads((root / PIN).read_text(encoding="utf-8")), (root / ARTIFACT).read_bytes())


def check(root: Path) -> None:
    expected = render(load(root))
    output = root / OUTPUT
    if not output.is_file() or output.read_text(encoding="utf-8") != expected:
        raise HouseStyleError(f"{OUTPUT} is stale; run `python3 tool/house_style.py generate`")


def generate(root: Path) -> None:
    text = render(load(root))
    (root / OUTPUT).parent.mkdir(parents=True, exist_ok=True)
    (root / OUTPUT).write_text(text, encoding="utf-8")
    print(f"wrote {OUTPUT}")


def fetch(root: Path) -> None:
    pin = json.loads((root / PIN).read_text(encoding="utf-8"))
    with urllib.request.urlopen(pin["url"], timeout=30) as response:
        artifact = response.read()
    verify(pin, artifact)
    (root / ARTIFACT).write_bytes(artifact)
    print(f"wrote {ARTIFACT} from {pin['url']}")


# ---- Dart output ------------------------------------------------------------

_LICENCE_HEADER = """\
// Copyright 2026 Dennis Logghe
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License."""


def render(source: dict) -> str:
    color = source["color"]
    parts = [
        f"{_LICENCE_HEADER}\n\n"
        f"// GENERATED from {ARTIFACT}, version {source['version']}, by tool/house_style.py.\n"
        "// Do not edit: see doc/house-style.md.\n\n"
        "import 'package:flutter/material.dart';\n"
    ]
    parts += [_palette(name, color[group]) for group, name in _PALETTES]
    parts += [_constants(name, source[group], "double", _number) for group, name in _NUMBERS]
    parts.append(_constants("AppRadius", source["radius"], "double", _number))
    parts.append(_constants("AppMotion", source["motion"], "Duration", lambda ms: f"Duration(milliseconds: {ms})"))
    parts.append(_constants("AppTypeFaces", source["face"], "String", lambda name: f"'{name}'"))
    parts.append(_type_scale(source["type"]))
    parts.append(_constants("AppIcons", source["icon"], "IconData", lambda name: f"Icons.{name}"))
    parts.append(_constants("AppStatusIcons", source["statusIcon"], "IconData", lambda name: f"Icons.{name}"))
    return "\n".join(parts)


def _number(value: float) -> str:
    return str(int(value)) if value == int(value) else repr(value)


def _color(value: str) -> str:
    """CSS writes alpha last (#RRGGBBAA); Dart reads it first."""
    return f"Color(0x{value[7:] or 'FF'}{value[1:7]})"


def _doc(text: str | None, indent: int = 0) -> list[str]:
    prefix = " " * indent + "/// "
    return textwrap.wrap(
        text or "", _LINE, initial_indent=prefix, subsequent_indent=prefix, break_long_words=False, break_on_hyphens=False
    )


def _class(name: str, group: dict, members: list[str]) -> str:
    return "\n".join([*_doc(group["description"]), f"class {name} {{", f"  const {name}._();", *members, "}", ""])


def _members(tokens: dict, line) -> list[str]:
    lines: list[str] = []
    for name, token in tokens.items():
        lines += ["", *_doc(token.get("description"), indent=2), line(name, token)]
    return lines


def _constants(name: str, group: dict, dart_type: str, literal) -> str:
    return _class(
        name,
        group,
        _members(group["tokens"], lambda key, token: f"  static const {dart_type} {key} = {literal(token['value'])};"),
    )


def _palette(name: str, group: dict) -> str:
    tokens = group["tokens"]
    lines = [*_doc(group["description"]), f"class {name} {{", f"  const {name}({{"]
    lines += [f"    required this.{token}," for token in tokens]
    lines.append("  });")
    if name == "AppColorRamp":
        lines += ["", "  /// No colour at all, the same in every theme."]
        lines.append("  static const Color transparent = Color(0x00000000);")
    lines += _members(tokens, lambda token, _: f"  final Color {token};")
    for theme in ("dark", "light"):
        lines += ["", f"  static const {name} {theme} = {name}("]
        lines += [f"    {token}: {_color(value[theme])}," for token, value in tokens.items()]
        lines.append("  );")
    lines += ["", "  /// Interpolates every colour."]
    lines += [f"  static {name} lerp({name} a, {name} b, double t) =>", f"      {name}("]
    lines += [f"        {token}: Color.lerp(a.{token}, b.{token}, t)!," for token in tokens]
    lines += ["      );", "}", ""]
    return "\n".join(lines)


def _type_scale(group: dict) -> str:
    def style(name: str, token: dict) -> str:
        properties = [f"fontFamily: AppTypeFaces.{token['face']}", "fontFamilyFallback: [AppTypeFaces.emoji]"]
        if "weight" in token:
            properties.append(f"fontWeight: FontWeight.w{token['weight']}")
        properties.append(f"fontSize: {_number(token['size'])}")
        if "letterSpacing" in token:
            properties.append(f"letterSpacing: {_number(token['letterSpacing'])}")
        if "lineHeight" in token:
            properties.append(f"height: {_number(token['lineHeight'])}")
        body = "".join(f"    {item},\n" for item in properties)
        return f"  static const TextStyle {name} = TextStyle(\n{body}  );"

    return _class("AppTypeScale", group, _members(group["tokens"], style))


def main(arguments: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=("check", "generate", "fetch"))
    parser.add_argument("--root", type=Path, default=REPO_ROOT, help="the repository to work on")
    options = parser.parse_args(arguments)
    try:
        {"check": check, "generate": generate, "fetch": fetch}[options.command](options.root)
    except (HouseStyleError, OSError, KeyError, ValueError) as error:
        print(f"FAIL: {type(error).__name__}: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
