# House style

Branch Atlas takes every colour, type face, font size, spacing step and icon role from the Artalized
house style. The Artalized client owns that style and publishes it as a versioned tokens artifact.
This repository pins one version of it and copies no value by hand.

## Files

| File | Holds |
|---|---|
| `house-style/pin.json` | The pinned version, its published URL and its SHA-256: the one place that sets the version |
| `house-style/tokens.json` | The artifact itself, byte for byte |
| `house-style/LICENSE` | The licence of the artifact, Apache-2.0 |
| `app/lib/theme/house_style.g.dart` | The Dart constants generated from the artifact |
| `tool/house_style.py` | Generates the Dart file, and checks it and the artifact against the pin |

Any package in this repository that needs the tokens reads the same pin: give it a generated file by
adding its path to `tool/house_style.py`, not by adding a second pin.

`sourceCommit` in the pin names the client commit that the artifact was taken from. Version 0.1.0
was vendored from there because its URL did not serve it yet.

## Rules

- Read a colour from `context.tokens`, and a size or type style from the generated constants. A test
  fails on a colour literal, a font family or a font size anywhere else in `app/lib`.
- The tokens alone do not make a screen look like Artalized. Its layout and components follow those of
  the Artalized client too: compare a new screen with the client before you call it done.
- The app follows the system theme. The settings can fix it to dark or light, and the app remembers
  that.
- The accent marks what is selected or focused, the primary action, links and active labels, and
  nothing else. Versions and counts stay neutral.
- A status hue means a run state, or in the status bar that the server is connected. Get one through `tokens.runStatus(state)`; a test fails when other
  code reads the status palette.
- A branch type has an icon and one hue of the node-kind palette, which are in
  `app/lib/ui/branch_type_style.dart`. The hue is for the outline of the card, the chip and the type
  label only. The label names the type, so the hue is never the only sign of it.

## Which client component a part follows

| Part of Atlas | In `lib/src/` of the client |
|---|---|
| Branch card | `widgets/node_card_widget.dart`, `widgets/node_state_badge.dart` |
| Graph layout and edges | `widgets/canvas_dag_layout.dart`, `widgets/canvas_dag_edges.dart` |
| Map and zoom controls | `widgets/canvas_minimap.dart`, `widgets/canvas_dag_renderer.dart` |
| Branch list | `shell/workbench_sidebar.dart` |
| Status bar | `shell/workbench_status_bar.dart` |

Atlas has one thing that the client has not: many branches of one parent wrap into rows, because a
repository often has more branches side by side than a pipeline has nodes.

## Upgrade to a newer version

1. In `house-style/pin.json`, set `version`, `url` and `sha256`. The checksum is in the `SHA256SUMS`
   file next to the published artifact. Remove `sourceCommit`, which only a version that was not
   downloaded needs.
2. Download the artifact, which fails on another checksum, and generate the Dart file:

   ```bash
   python3 tool/house_style.py fetch
   python3 tool/house_style.py generate
   ```

3. In `app/`, run the house-style tests, and fix what a renamed or removed token breaks:

   ```bash
   flutter test test/house_style_test.dart
   ```

4. Regenerate the goldens:

   ```bash
   flutter test --update-goldens test/house_style_golden_test.dart
   ```

5. Look at every changed image under `app/test/goldens/`, in both themes, and compare it with the
   changelog of the house style. Commit the pin, the artifact, the generated file and the goldens
   together.

`python3 tool/house_style.py check` fails when the artifact does not match the pin or the generated
file is stale. `app/test/house_style_test.dart` runs it too.

## Type faces

The type faces are not part of the artifact. They are in `app/assets/fonts/`, with their licence
texts, and come from the Artalized client repository. Each has the SIL Open Font License 1.1.

| Family | Use | Licence text |
|---|---|---|
| [IBM Plex Sans](https://github.com/IBM/plex) | Text | `IBM-Plex-Sans-OFL.txt` |
| [JetBrains Mono](https://github.com/JetBrains/JetBrainsMono) | Identifiers and output | `JetBrains-Mono-OFL.txt` |
| [Noto Emoji](https://github.com/googlefonts/noto-emoji), without its ASCII glyphs | Emoji in agent output | `Noto-Emoji-OFL.txt` |

The app never downloads a font. Flutter web would, in two cases:

- It fetches Roboto when the app has no family of that name, so `app/pubspec.yaml` declares one that
  is IBM Plex Sans.
- It fetches a fallback for a character that no bundled font has, so `app/web/flutter_bootstrap.js`
  points that lookup at the app's own origin. Such a character, for example a Chinese one, shows as
  an empty box on the web.
