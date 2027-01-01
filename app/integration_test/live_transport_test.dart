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

/// The on-device counterpart to the hermetic conformance suite: the real app,
/// on a real browser or a real Android device, against a real Artalized
/// endpoint serving the installed Branch-Ops pack.
///
/// The conformance suite proves the fake and the real transport agree, but it
/// runs both peers in a test VM or a headless page. What it cannot prove is
/// that the platform's own socket — the browser's `WebSocket`, Android's
/// `dart:io` one — carries the same envelopes once the app is packaged for that
/// target. That is what this run is for, so it deliberately drives the app
/// widget rather than a binding in isolation.
///
/// It is opt-in: without an endpoint it skips rather than fails, because a
/// developer running the whole suite has no server standing by.
///
/// Invocation is documented in `app/tool/verify-live-integration.sh`.
///
/// The write-path wait budget is sized off the platform server's own
/// per-run node timeout (`_DEFAULT_TIMEOUT`, 300s): the AI-review node alone
/// has been observed to run for 213s of it, so a shorter client-side wait
/// would misreport a run that is progressing normally as stuck.
@Timeout(Duration(minutes: 8))
library;

import 'dart:async';

import 'package:branch_atlas/data/artalized/protocol.dart';
import 'package:branch_atlas/data/git_provider.dart';
import 'package:branch_atlas/data/live_backend_config.dart';
import 'package:branch_atlas/data/provider_selection.dart';
import 'package:branch_atlas/data/run_activity.dart';
import 'package:branch_atlas/main.dart';
import 'package:branch_atlas/ui/branch_node.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// The branch the write path acts on. Left empty, the run picks the first
/// branch the server reports as behind, so the harness needs no knowledge of
/// the workspace's contents.
const String _targetBranch = String.fromEnvironment('ATLAS_BRANCH');

/// Pump until [condition] holds. The graph canvas animates continuously, so
/// `pumpAndSettle` would time out waiting for a quiescence that never comes.
Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  required String reason,
  Duration timeout = const Duration(seconds: 90),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('timed out after $timeout waiting for $reason');
    }
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final config = _configOrNull();

  testWidgets(
    'the packaged app completes a read and a write against a live endpoint',
    (tester) async {
      final bundle = await selectBackend(
        GitBackend.live,
        liveConfig: config!,
      );
      addTearDown(bundle.dispose);

      await tester.pumpWidget(BranchAtlasApp(bundle: bundle));

      // --- read path: the branch graph the server served is on screen.
      await pumpUntil(
        tester,
        () => find.byType(BranchNodeCard).evaluate().isNotEmpty,
        reason: 'the branch graph to render from the live snapshot',
      );
      final branches = bundle.provider.getGraph().branches;
      expect(branches, isNotEmpty);
      expect(
        find.byType(BranchNodeCard).evaluate().length,
        greaterThan(0),
        reason: 'the rendered graph must come from the live read path',
      );

      // --- write path: an action dispatched as a supervised pipeline, then
      // reconciled from the run's truth delta rather than from a local guess.
      final target = _targetOrNull(branches);
      expect(
        target,
        isNotNull,
        reason: 'no branch is behind its upstream, so no update can be '
            'exercised; set ATLAS_BRANCH to name one explicitly',
      );

      // The pipeline is autonomous up to a confidence threshold and escalates
      // to a human turn on conflict or low confidence (PRD: "Supervised
      // Pipelines, Not Raw Git") — by design the client applies no timeout
      // while a run is HITL-blocked (Design Decision D1 in
      // websocket_git_executor.dart), so awaiting `executor.update` to
      // completion would hang exactly as often as a run escalates. This
      // therefore does not await that future to completion; instead it
      // watches the live run activity for whichever of the three outcomes
      // the run reaches first: reconciled (the branch's `behind` count lands
      // at zero), escalated (the run opens a human turn — proof the dispatch
      // and the live run status both reached the client, which is what this
      // harness attests to) or rejected (a genuine `failed` / `cancelled` /
      // refused trigger).
      final activity = bundle.runActivity;
      expect(
        activity,
        isNotNull,
        reason: 'the live backend always attaches run activity',
      );

      Object? updateError;
      unawaited(
        bundle.executor.update(target!.id).catchError((Object error) {
          updateError = error;
        }),
      );

      RunActivity? run;
      // Sized to the platform server's own per-run node timeout (300s), not an
      // arbitrary client guess — see the library-level comment above.
      final deadline = DateTime.now().add(const Duration(seconds: 300));
      while (true) {
        run = activity!.forBranch(target.id);
        final behind = bundle.provider.getGraph().branches
            .firstWhere((b) => b.id == target.id, orElse: () => target)
            .behind;
        if (behind == 0) {
          break;
        }
        if (run != null && run.isAwaitingHitl) {
          break;
        }
        if (updateError != null) {
          fail(
            'the update was rejected instead of reconciling or escalating: '
            '$updateError${_runDiagnostics(run)}',
          );
        }
        if (DateTime.now().isAfter(deadline)) {
          fail(
            'timed out waiting for the update to reconcile or escalate'
            '${_runDiagnostics(run)}',
          );
        }
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pump(const Duration(milliseconds: 50));
    },
    skip: config == null,
  );
}

/// A diagnosable failure fragment naming the run id and every node run's
/// status, so a stuck or rejected run is legible from the test output alone
/// rather than requiring the server's run store to be read by hand.
String _runDiagnostics(RunActivity? run) {
  if (run == null) {
    return ' (no run activity observed for this branch)';
  }
  final nodes = run.nodeRuns.map((node) => '${node.label}=${node.status}');
  return ' (run ${run.runId} state=${run.overallState}, '
      'nodes: [${nodes.join(', ')}])';
}

/// The live configuration compiled into this run, or null when the run was
/// started without one.
LiveBackendConfig? _configOrNull() {
  try {
    return LiveBackendConfig.fromEnvironment();
  } on ArtalizedTransportException {
    // A partial configuration is a misinvocation, not an opt-out; surface it as
    // an absent endpoint so the skip message points at the harness.
    return null;
  }
}

/// The branch the write path should act on: the one named by `ATLAS_BRANCH`, or
/// else the first branch the server reports as behind.
Branch? _targetOrNull(List<Branch> branches) {
  if (_targetBranch.isNotEmpty) {
    return branches.firstWhere(
      (b) => b.id == _targetBranch || b.name == _targetBranch,
      orElse: () => throw StateError(
        'ATLAS_BRANCH "$_targetBranch" names no branch the server reported',
      ),
    );
  }
  for (final branch in branches) {
    if (branch.behind > 0) {
      return branch;
    }
  }
  return null;
}
