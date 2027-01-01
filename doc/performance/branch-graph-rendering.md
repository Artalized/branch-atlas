# Branch graph rendering performance

How the pan/zoom canvas in `app/lib/ui/atlas_screen.dart` was profiled and
optimised so that dragging the graph, zooming, and live node updates hold a
steady frame rate instead of stuttering.

## Symptom

Dragging the graph scene felt less smooth than the DOM/CSS prototype. The
stutter was intermittent rather than a uniform low frame rate, and it got worse
in "live" mode, where a background node update landed roughly every three
seconds. The user's description — "a hiccup every time a node updates" — turned
out to be the sharpest clue.

## Root causes

The canvas was correct but rebuilt far more than a pan or a single node update
requires.

1. **Every pan frame ran a full `setState`.** A drag updated `_tx/_ty` inside
   `setState`, so each pointer move re-ran the whole `build()` — recomputing the
   optimistic `_displayed` model three times, rebuilding all node cards, the
   header, and the inspector, and recreating both `CustomPainter`s. The
   prototype merely mutates one CSS `transform`, letting the browser
   re-composite a cached layer and repaint nothing.

2. **The one-second clock rebuilt the canvas.** The "synced Xs ago" header label
   ticked through `setState` every second, re-rastering the entire scene. A drag
   crossing a second boundary hitched.

3. **Each live update rebuilt the whole tree.** A drift changed one branch's
   count, but `_onGraph` called `setState` and rebuilt the tidy-tree layout even
   though topology had not changed. `EdgePainter.shouldRepaint` compared the
   `branches` list and the ancestry `Set` by identity — and a fresh list and Set
   were allocated every frame, so it always returned `true` and repainted every
   edge plus the grid. A change that should have repainted one node card instead
   re-rastered the whole canvas about three times per drift.

## Fixes

All changes are in `app/lib/ui/atlas_screen.dart` and `app/lib/ui/edge_painter.dart`.

- **Pan/zoom transform hoisted into a `ValueNotifier<_ViewTransform>`.** A drag or
  zoom updates only that notifier; a `ValueListenableBuilder` re-applies the
  `Transform` with the scene passed as its retained `child`. No `setState`, so
  the scene subtree is never rebuilt during a gesture.

- **`RepaintBoundary` around the scene and around each node card.** The scene's
  rasterised layer is retained and merely re-composited at the new offset during
  a pan. Each node is its own layer, so an evaluating node's breathing pulse
  repaints only itself.

- **The clock isolated in its own `ValueNotifier<int>`.** Only the header label
  rebuilds each second; the canvas is untouched.

- **Layout reused when topology is unchanged.** `_onGraph` compares a topology
  signature (`id -> parentId` pairs) and rebuilds the tidy-tree layout only when
  the structure actually changes, keeping the layout object's identity stable.

- **`EdgePainter.shouldRepaint` compares by value.** It repaints only when the
  topology, node positions, or highlighted ancestry set changed — not on a
  count-only drift.

- **Per-node reactive view models.** Each card is a `ValueListenableBuilder` on
  its own `ValueNotifier<_NodeView>`; `_NodeView` equality is by rendered fields
  only. A drift updates only the affected node's notifier (and a lightweight
  revision notifier that the inspector alone listens to), so the hot paths —
  drift, live pulse, search dimming — never call `setState`. Only user-initiated,
  low-frequency actions (select, integrate/update, deselect) still do a full
  rebuild.

## Profiling method

Profiling was automated with Puppeteer driving the system Chrome against a
**profile** web build (`flutter run --profile`), reading Flutter's own per-frame
timings via `SchedulerBinding.addTimingsCallback`.

The timings are exposed to the page by a build-guarded hook in
`app/lib/profiling/` (`hooks.dart` is a no-op stub; `hooks_web.dart` is selected
by a conditional import in `main.dart` and is active only when built with
`--dart-define=PROFILE_HOOKS=true`). It publishes on `window`:

- `__atlasGetFrames()` -> `[[buildMs, rasterMs, totalMs, vsyncMs], ...]`
- `__atlasResetFrames()`
- `__atlasDrift()` — fire one live-mode drift on the same repaint path
- `__atlasReady` — `true` once installed

Separating **build** (UI-thread widget work) from **raster** (GPU/compositor) is
what made the diagnosis decisive: build time is CPU-bound and trustworthy on any
hardware, while raster time in the harness is not (see caveats).

### Reproducing a run

1. Serve a profile build with the hooks enabled:

   ```
   cd app
   flutter run --profile --dart-define=PROFILE_HOOKS=true \
     -d web-server --web-hostname 0.0.0.0 --web-port 8080
   ```

2. From a Node environment with `puppeteer-core` installed and pointed at the
   system Chrome, drive gestures/drifts and read `window.__atlasGetFrames()`. The
   throwaway harness used during this investigation lived outside the repo; the
   only in-repo dependency is the `PROFILE_HOOKS` build define and the hooks
   above. Keep the driver gentle — one frame every ~700ms rather than hammering
   pointer moves — so measurement contention does not swamp the signal.

## Results

Build time (UI-thread), the metric the work targeted, measured on a profile
build. Raster is omitted because the headless harness fell back to software GL.

| Frame type            | Before  | After            | 60Hz budget |
| --------------------- | ------- | ---------------- | ----------- |
| Drift (live) mean     | ~14 ms  | ~5.5 ms          | 16.7 ms     |
| Drift (live) max      | ~19 ms* | ~9.5 ms          | 16.7 ms     |
| Pan (drag step) mean  | ~3.4 ms | ~4.4 ms          | 16.7 ms     |

\* A drift landing mid-drag stacked with the pan frame and spiked to ~32 ms — a
guaranteed dropped frame. After the fix a drift is no longer a distinct heavy
frame and stays inside the frame budget.

## Caveats and remaining levers

- **Software-GL raster.** The automated harness ran headless Chrome, which in
  this environment falls back to SwiftShader (software) rasterisation. Absolute
  raster numbers are a lower bound and do not represent a GPU-accelerated
  browser; only build times and relative comparisons are trustworthy from the
  harness.

- **Web versus native.** The measured build wins apply everywhere, but the web
  target carries compositor overhead that the native Android/desktop builds — the
  actual product targets — do not. Native panning is expected to be smoother than
  the web preview for identical code.

- **Scene layer size (untaken).** The grid, edges, and nodes rasterise across the
  entire canvas, which is larger than the viewport, so a large texture is
  composited. Rendering the grid in viewport space and tightening paint bounds
  would shrink that texture. It was not pursued because it could not be measured
  reliably under software GL and the build-side cause was the dominant, provable
  one.
