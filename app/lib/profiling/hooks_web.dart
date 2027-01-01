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
// limitations under the License.

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/scheduler.dart';

import '../data/git_provider.dart';

/// Installs page-visible profiling hooks consumed ONLY by the offline Puppeteer
/// frame-timing harness. Active solely when built with
/// `--dart-define=PROFILE_HOOKS=true`; a normal build compiles this in but the
/// guard below returns immediately, so nothing is exposed and there is no cost.
///
/// Exposes on `window`:
///  - `__atlasGetFrames()`  -> [[buildMs, rasterMs, totalMs, vsyncMs], ...]
///  - `__atlasResetFrames()`
///  - `__atlasDrift()`       -> fire one live-mode drift (same repaint path)
///  - `__atlasReady`         -> true once installed
void installProfilingHooks(GitProvider provider) {
  const enabled = bool.fromEnvironment('PROFILE_HOOKS');
  if (!enabled) {
    return;
  }

  final frames = <List<double>>[];

  SchedulerBinding.instance.addTimingsCallback((timings) {
    for (final timing in timings) {
      frames.add(<double>[
        timing.buildDuration.inMicroseconds / 1000.0,
        timing.rasterDuration.inMicroseconds / 1000.0,
        timing.totalSpan.inMicroseconds / 1000.0,
        timing.vsyncOverhead.inMicroseconds / 1000.0,
      ]);
    }
  });

  globalContext['__atlasGetFrames'] = (() => frames.jsify()).toJS;
  globalContext['__atlasResetFrames'] = (() => frames.clear()).toJS;
  // Only the offline mock can synthesize a drift; the WebSocket-backed provider
  // receives real deltas over its subscription, so the hook is a no-op there.
  globalContext['__atlasDrift'] = (() =>
      provider is LiveSimulator ? (provider as LiveSimulator).drift() : null).toJS;
  globalContext['__atlasReady'] = true.toJS;
}
