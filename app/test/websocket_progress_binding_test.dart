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

import 'dart:async';

import 'package:branch_atlas/data/artalized/fake_artalized_socket.dart';
import 'package:branch_atlas/data/artalized/protocol.dart';
import 'package:branch_atlas/data/artalized/transport.dart';
import 'package:branch_atlas/data/artalized/websocket_git_executor.dart';
import 'package:branch_atlas/data/run_activity.dart';
import 'package:flutter_test/flutter_test.dart';

/// Records every envelope sent so a test can assert the recovery pull actually
/// went out rather than inferring it from the resulting state.
class _RecordingTransport implements ArtalizedTransport {
  _RecordingTransport(this._inner, this.sent);

  final ArtalizedTransport _inner;
  final List<Map<String, dynamic>> sent;

  @override
  Stream<Map<String, dynamic>> get messages => _inner.messages;

  @override
  void send(Map<String, dynamic> message) {
    sent.add(message);
    _inner.send(message);
  }

  @override
  Future<void> close() => _inner.close();
}

/// Sits between the executor and the fake server so a test can reproduce the
/// conditions the uncorrelated verb family creates on a real connection: a
/// request whose reply never arrives, a frame the client never sees, and a
/// server frame injected at a chosen moment.
class _InterceptTransport implements ArtalizedTransport {
  _InterceptTransport(this._inner, this.sent) {
    _subscription = _inner.messages.listen(
      (frame) {
        final type = frame['type'] as String?;
        if (dropIncoming.contains(type)) {
          return;
        }
        if (holdIncoming.contains(type)) {
          _held.add(frame);
          return;
        }
        _incoming.add(frame);
      },
      onDone: () {
        if (!_incoming.isClosed) {
          _incoming.close();
        }
      },
    );
  }

  final ArtalizedTransport _inner;
  final List<Map<String, dynamic>> sent;
  final StreamController<Map<String, dynamic>> _incoming =
      StreamController<Map<String, dynamic>>.broadcast();
  final List<Map<String, dynamic>> _held = [];
  late final StreamSubscription<Map<String, dynamic>> _subscription;

  /// Verbs swallowed on the way out, so the server never answers them.
  final Set<String> holdOutgoing = {};

  /// Verbs buffered on the way in until [releaseIncoming].
  final Set<String> holdIncoming = {};

  /// Verbs discarded on the way in, as if lost in transit.
  final Set<String> dropIncoming = {};

  @override
  Stream<Map<String, dynamic>> get messages => _incoming.stream;

  @override
  void send(Map<String, dynamic> message) {
    sent.add(message);
    if (holdOutgoing.contains(message['type'])) {
      return;
    }
    _inner.send(message);
  }

  /// Deliver a server frame of the test's own making.
  void inject(Map<String, dynamic> frame) => _incoming.add(frame);

  /// Deliver everything buffered by [holdIncoming] so far.
  void releaseIncoming() {
    final buffered = [..._held];
    _held.clear();
    for (final frame in buffered) {
      _incoming.add(frame);
    }
  }

  @override
  Future<void> close() async {
    await _subscription.cancel();
    if (!_incoming.isClosed) {
      await _incoming.close();
    }
    await _inner.close();
  }
}

/// Wire the run/write binding to a [RunActivityController] the way the app does,
/// so the whole run path — fake socket -> executor -> controller — is exercised
/// end-to-end with no live server.
Future<WebSocketGitExecutor> _startExecutor(
  FakeArtalizedSocket socket,
  RunActivityController controller, {
  HitlHandler? onHitl,
  List<Map<String, dynamic>>? sent,
  ArtalizedTransportFactory? transportFactory,
  Duration triggerAckTimeout = const Duration(seconds: 30),
  Duration hitlPromptTimeout = const Duration(seconds: 10),
}) async {
  final executor = WebSocketGitExecutor(
    transportFactory: transportFactory ??
        (sent == null
            ? socket.connect
            : () => _RecordingTransport(socket.connect(), sent)),
    discovery: socket.discovery,
    credential: 'addon_progress_test',
    projectId: socket.projectId,
    reconnectBackoff: Duration.zero,
    triggerAckTimeout: triggerAckTimeout,
    hitlPromptTimeout: hitlPromptTimeout,
    onNodeRunState: controller.onNodeRunState,
    onNodeOutput: controller.onNodeOutput,
    onRunSnapshot: controller.onRunSnapshot,
    onRunState: controller.onState,
    onHitl: onHitl,
  );
  await executor.start();
  return executor;
}

const String _prompt =
    "The review's confidence did not clear the threshold. Choose 'proceed' or "
    "'abort'.";

void main() {
  group('TC-005: the run is a flat list of node runs with streamed output', () {
    test('node runs and their output stream into the activity', () async {
      final socket = FakeArtalizedSocket.demo();
      final controller = RunActivityController();
      final executor = await _startExecutor(socket, controller);

      final future = executor.integrate('t-login');
      await pumpEventQueue();

      socket.emitRunning('t-login');
      socket.emitNodeRun('t-login', 'nr-tests', NodeRunStatus.running,
          shortId: 'tests', nodeName: 'Repository tests');
      socket.emitOutput('t-login', 'nr-tests', 'Running the test suite...');
      socket.emitOutput('t-login', 'nr-tests', 'All tests passed');
      socket.emitNodeRun('t-login', 'nr-tests', NodeRunStatus.completed,
          shortId: 'tests');
      socket.emitNodeRun('t-login', 'nr-review', NodeRunStatus.running,
          shortId: 'review', nodeName: 'AI review');
      await pumpEventQueue();

      final activity = controller.forBranch('t-login')!;
      expect(activity.kind, PipelineKind.integrate);
      expect(activity.overallState, RunState.running);
      // A flat list of node runs — there is no phase tier to descend through.
      expect([for (final node in activity.nodeRuns) node.shortId],
          ['tests', 'review']);
      final tests = activity.nodeRuns.first;
      expect(tests.status, NodeRunStatus.completed);
      expect([for (final chunk in tests.tail.chunks) chunk.content],
          ['Running the test suite...', 'All tests passed']);

      socket.completeRun('t-login');
      await future;
      expect(activity.overallState, RunState.completed);
      expect(activity.isTerminal, isTrue);

      await executor.close();
      controller.dispose();
    });

    test('a lost output chunk is recovered by an active runs.get pull',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final controller = RunActivityController();
      final sent = <Map<String, dynamic>>[];
      final executor = await _startExecutor(socket, controller, sent: sent);

      final future = executor.integrate('t-login');
      await pumpEventQueue();

      socket.emitNodeRun('t-login', 'nr-tests', NodeRunStatus.running,
          shortId: 'tests');
      socket.emitOutput('t-login', 'nr-tests', 'chunk 0');
      // Two chunks are recorded server-side but never pushed: the next chunk
      // therefore carries a non-contiguous seq.
      socket.dropOutputChunks('t-login', 'nr-tests', 2);
      socket.emitOutput('t-login', 'nr-tests', 'chunk 3');
      await pumpEventQueue();

      // Recovery is active — the client re-issues runs.get rather than waiting
      // for a server-pushed snapshot.
      final pull = sent.firstWhere((m) => m['type'] == Verbs.runsGet);
      expect(pull['run_id'], socket.latestRunId('t-login'));
      expect(pull['project_id'], socket.projectId);

      final tail = controller.forBranch('t-login')!.nodeRuns.first.tail;
      // The snapshot converges the tail to the server's truth, in seq order and
      // with no duplicate of the chunks already held.
      expect([for (final chunk in tail.chunks) chunk.seq], [0, 1, 2, 3]);

      socket.completeRun('t-login');
      await future;

      await executor.close();
      controller.dispose();
    });

    test('a run-scope subscription replays state, node runs and output',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final controller = RunActivityController();
      final executor = await _startExecutor(socket, controller);

      final future = executor.integrate('t-login');
      await pumpEventQueue();

      // Everything emitted before the client re-subscribes is replayed to the
      // joining subscriber, so subscribing after the trigger loses nothing.
      socket.emitNodeRun('t-login', 'nr-tests', NodeRunStatus.completed,
          shortId: 'tests');
      socket.emitOutput('t-login', 'nr-tests', 'replayed');
      await pumpEventQueue();

      final activity = controller.forBranch('t-login')!;
      expect(activity.nodeRuns.single.tail.chunks.single.content, 'replayed');

      socket.completeRun('t-login');
      await future;

      await executor.close();
      controller.dispose();
    });
  });

  group('TC-005b: terminal failure is reflected as the overall run result', () {
    test('a failed run marks the activity failed with a failed node run',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final controller = RunActivityController();
      final executor = await _startExecutor(socket, controller);

      final future = executor.integrate('t-login');
      await pumpEventQueue();
      socket.emitNodeRun('t-login', 'nr-integrate', NodeRunStatus.failed,
          shortId: 'integrate');
      socket.failRun('t-login', 'merge conflict in optimistic.dart');
      await expectLater(future, throwsA(isA<ArtalizedRefusedException>()));
      await pumpEventQueue();

      final activity = controller.forBranch('t-login')!;
      expect(activity.overallState, RunState.failed);
      expect(activity.nodeRuns.single.status, NodeRunStatus.failed);

      await executor.close();
      controller.dispose();
    });
  });

  group('TC-004b: the human turn surfaces inline in the activity', () {
    test('the node run turns hitl_needed while the run keeps its status',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final controller = RunActivityController();
      HitlInteraction? surfaced;
      final executor = await _startExecutor(socket, controller,
          onHitl: (interaction) {
        surfaced = interaction;
        controller.onHitl(
          interaction.branchId,
          interaction.runId,
          interaction.request,
          interaction.respond,
        );
      });

      final future = executor.integrate('t-login');
      await pumpEventQueue();
      socket.emitRunning('t-login');
      socket.requestHitl('t-login', _prompt);
      await pumpEventQueue();

      final activity = controller.forBranch('t-login')!;
      // There is no run-level human-turn state: the run keeps `running` and the
      // node run is what turns `hitl_needed`.
      expect(activity.overallState, RunState.running);
      expect(activity.nodeRuns.single.status, NodeRunStatus.hitlNeeded);
      expect(activity.isAwaitingHitl, isTrue);
      expect(activity.hitlRequest!.prompt, _prompt);
      expect(surfaced!.nodeRunId, 'node-run-escalate');

      activity.respondHitl('proceed');
      await future;
      expect(activity.hitlRequest, isNull);
      expect(activity.overallState, RunState.completed);

      await executor.close();
      controller.dispose();
    });
  });

  group('TC-005c: auto-drive streams a run end-to-end with no manual steps', () {
    test('an accepted trigger auto-drives node runs and a terminal completed',
        () async {
      final socket = FakeArtalizedSocket.demo()
        ..autoDriveRuns = true
        ..autoDriveStep = const Duration(milliseconds: 1);
      final controller = RunActivityController();
      final executor = await _startExecutor(socket, controller);

      await executor.integrate('t-login');
      await pumpEventQueue();

      final activity = controller.forBranch('t-login')!;
      expect(activity.overallState, RunState.completed);
      expect([for (final node in activity.nodeRuns) node.shortId],
          ['precheck', 'tests', 'review', 'gate']);
      expect(activity.nodeRuns.every((node) => node.tail.length >= 0), isTrue);
      expect(
        activity.nodeRuns
            .firstWhere((node) => node.shortId == 'tests')
            .tail
            .chunks
            .length,
        2,
      );

      socket.cancelAutoDrive();
      await executor.close();
      controller.dispose();
    });
  });

  group('TC-005d: recovery survives uncorrelated replies and late frames', () {
    test(
        'an error answering an in-flight runs.get leaves an unacknowledged '
        'trigger alone', () async {
      final socket = FakeArtalizedSocket.demo();
      final controller = RunActivityController();
      final sent = <Map<String, dynamic>>[];
      late _InterceptTransport intercept;
      final executor = await _startExecutor(
        socket,
        controller,
        transportFactory: () {
          intercept = _InterceptTransport(socket.connect(), sent);
          return intercept;
        },
      );

      final first = executor.integrate('t-login');
      await pumpEventQueue();

      // A gap puts a runs.get in flight that the server never answers.
      intercept.holdOutgoing.add(Verbs.runsGet);
      socket.emitNodeRun('t-login', 'nr-tests', NodeRunStatus.running,
          shortId: 'tests');
      socket.emitOutput('t-login', 'nr-tests', 'chunk 0');
      socket.dropOutputChunks('t-login', 'nr-tests', 2);
      socket.emitOutput('t-login', 'nr-tests', 'chunk 3');
      await pumpEventQueue();
      expect(sent.where((m) => m['type'] == Verbs.runsGet), hasLength(1));

      // A second write is triggered and its acknowledgement withheld, so the
      // trigger is unacknowledged when the pull's refusal lands.
      intercept.holdIncoming.add(Verbs.pipelineTriggered);
      Object? secondError;
      final second = executor.update('t-search')
        ..catchError((Object error) => secondError = error);
      await pumpEventQueue();

      intercept.inject({
        'type': Verbs.error,
        'code': PackErrorCode.notFound,
        'message': 'Run not found',
      });
      await pumpEventQueue();
      // The refusal answered the pull, not the trigger the server accepted.
      expect(secondError, isNull);

      intercept.releaseIncoming();
      await pumpEventQueue();
      socket.completeRun('t-search');
      await second;

      socket.completeRun('t-login');
      await first;

      await executor.close();
      controller.dispose();
    });

    test('a refused runs.get does not disable recovery for the rest of the run',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final controller = RunActivityController();
      final sent = <Map<String, dynamic>>[];
      late _InterceptTransport intercept;
      final executor = await _startExecutor(
        socket,
        controller,
        transportFactory: () {
          intercept = _InterceptTransport(socket.connect(), sent);
          return intercept;
        },
      );

      final future = executor.integrate('t-login');
      await pumpEventQueue();

      intercept.holdOutgoing.add(Verbs.runsGet);
      socket.emitNodeRun('t-login', 'nr-tests', NodeRunStatus.running,
          shortId: 'tests');
      socket.emitOutput('t-login', 'nr-tests', 'chunk 0');
      socket.dropOutputChunks('t-login', 'nr-tests', 2);
      socket.emitOutput('t-login', 'nr-tests', 'chunk 3');
      await pumpEventQueue();
      expect(sent.where((m) => m['type'] == Verbs.runsGet), hasLength(1));

      // The server refuses the pull.
      intercept.inject({
        'type': Verbs.error,
        'code': PackErrorCode.notFound,
        'message': 'Run not found',
      });
      await pumpEventQueue();

      // A later gap must pull again rather than be swallowed by a latched
      // in-flight guard.
      socket.dropOutputChunks('t-login', 'nr-tests', 2);
      socket.emitOutput('t-login', 'nr-tests', 'chunk 6');
      await pumpEventQueue();
      expect(sent.where((m) => m['type'] == Verbs.runsGet), hasLength(2));

      socket.completeRun('t-login');
      await future;

      await executor.close();
      controller.dispose();
    });

    test('a late frame from a settled run never resurrects it over the live run',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final controller = RunActivityController();
      final sent = <Map<String, dynamic>>[];
      late _InterceptTransport intercept;
      final executor = await _startExecutor(
        socket,
        controller,
        transportFactory: () {
          intercept = _InterceptTransport(socket.connect(), sent);
          return intercept;
        },
      );

      final first = executor.integrate('t-login');
      await pumpEventQueue();
      socket.emitNodeRun('t-login', 'nr-tests', NodeRunStatus.completed,
          shortId: 'tests');
      await pumpEventQueue();
      final firstRunId = controller.forBranch('t-login')!.runId;
      socket.completeRun('t-login');
      await first;

      // A second run on the same branch supersedes the first.
      final second = executor.update('t-login');
      await pumpEventQueue();
      socket.emitNodeRun('t-login', 'nr-update', NodeRunStatus.running,
          shortId: 'update');
      await pumpEventQueue();
      final secondRunId = controller.forBranch('t-login')!.runId;
      expect(secondRunId, isNot(firstRunId));

      // The settled run's subscription is still open, so a trailing chunk for
      // it can still arrive.
      intercept.inject(NodeOutputChunk(
        runId: firstRunId,
        nodeRunId: 'nr-tests',
        seq: 9,
        content: 'trailing chunk from the settled run',
      ).toWire());
      await pumpEventQueue();

      final activity = controller.forBranch('t-login')!;
      expect(activity.runId, secondRunId);
      expect([for (final node in activity.nodeRuns) node.shortId], ['update']);

      socket.completeRun('t-login');
      await second;

      await executor.close();
      controller.dispose();
    });

    test('a later run reusing a node run id still detects its own output gap',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final controller = RunActivityController();
      final sent = <Map<String, dynamic>>[];
      final executor = await _startExecutor(socket, controller, sent: sent);

      // The first run is deliberately left unsettled, so its high-water marks
      // are still held when the second run restarts the same node run id.
      final first = executor.integrate('t-login');
      unawaited(first.catchError((Object _) {}));
      await pumpEventQueue();
      socket.emitNodeRun('t-login', 'nr-tests', NodeRunStatus.running,
          shortId: 'tests');
      for (var index = 0; index < 5; index++) {
        socket.emitOutput('t-login', 'nr-tests', 'first run chunk $index');
      }
      await pumpEventQueue();
      final firstRunId = controller.forBranch('t-login')!.runId;

      final second = executor.update('t-login');
      await pumpEventQueue();
      socket.emitNodeRun('t-login', 'nr-tests', NodeRunStatus.running,
          shortId: 'tests');
      socket.emitOutput('t-login', 'nr-tests', 'second run chunk 0');
      socket.dropOutputChunks('t-login', 'nr-tests', 2);
      socket.emitOutput('t-login', 'nr-tests', 'second run chunk 3');
      await pumpEventQueue();

      final secondRunId = controller.forBranch('t-login')!.runId;
      expect(secondRunId, isNot(firstRunId));
      final pulls = sent.where((m) => m['type'] == Verbs.runsGet).toList();
      expect(pulls, hasLength(1));
      expect(pulls.single['run_id'], secondRunId);

      socket.completeRun('t-login');
      await second;

      await executor.close();
      controller.dispose();
    });

    test(
        'a snapshot carrying the terminal status settles the write whose '
        'run_state_changed was lost', () async {
      final socket = FakeArtalizedSocket.demo();
      final controller = RunActivityController();
      final sent = <Map<String, dynamic>>[];
      late _InterceptTransport intercept;
      final executor = await _startExecutor(
        socket,
        controller,
        transportFactory: () {
          intercept = _InterceptTransport(socket.connect(), sent);
          return intercept;
        },
      );

      final future = executor.integrate('t-login');
      await pumpEventQueue();

      socket.emitNodeRun('t-login', 'nr-tests', NodeRunStatus.running,
          shortId: 'tests');
      socket.emitOutput('t-login', 'nr-tests', 'chunk 0');
      // The terminal transition is lost in the same gap the pull recovers.
      intercept.dropIncoming.add(Verbs.runStateChanged);
      socket.completeRun('t-login');
      socket.dropOutputChunks('t-login', 'nr-tests', 2);
      socket.emitOutput('t-login', 'nr-tests', 'chunk 3');
      await pumpEventQueue();

      expect(sent.where((m) => m['type'] == Verbs.runsGet), hasLength(1));
      // Only the snapshot can settle it — no run_state_changed ever arrived.
      await future;
      expect(controller.forBranch('t-login')!.overallState, RunState.completed);

      await executor.close();
      controller.dispose();
    });

    test(
        'a failed run settled from the snapshot rejects with the same code the '
        'run_state_changed path produces', () async {
      final socket = FakeArtalizedSocket.demo();
      final controller = RunActivityController();
      final sent = <Map<String, dynamic>>[];
      late _InterceptTransport intercept;
      final executor = await _startExecutor(
        socket,
        controller,
        transportFactory: () {
          intercept = _InterceptTransport(socket.connect(), sent);
          return intercept;
        },
      );

      // Control: the pushed terminal frame names the node that stopped the run.
      Object? pushedError;
      executor.integrate('t-login').catchError((Object error) {
        pushedError = error;
      });
      await pumpEventQueue();
      socket.failRun('t-login', 'the review declined the merge',
          failureKind: 'review_declined');
      await pumpEventQueue();
      expect(pushedError, isA<ArtalizedRefusedException>());
      expect((pushedError! as ArtalizedRefusedException).code,
          'review_declined');

      // The same failure recovered from the snapshot must carry that code too.
      Object? recoveredError;
      executor.update('t-search').catchError((Object error) {
        recoveredError = error;
      });
      await pumpEventQueue();
      socket.emitNodeRun('t-search', 'nr-review', NodeRunStatus.running,
          shortId: 'review');
      socket.emitOutput('t-search', 'nr-review', 'chunk 0');
      intercept.dropIncoming.add(Verbs.runStateChanged);
      socket.failRun('t-search', 'the review declined the merge',
          failureKind: 'review_declined');
      socket.dropOutputChunks('t-search', 'nr-review', 2);
      socket.emitOutput('t-search', 'nr-review', 'chunk 3');
      await pumpEventQueue();

      expect(sent.where((m) => m['type'] == Verbs.runsGet), hasLength(1));
      expect(recoveredError, isA<ArtalizedRefusedException>());
      expect((recoveredError! as ArtalizedRefusedException).code,
          'review_declined');

      await executor.close();
      controller.dispose();
    });
  });

  group('TC-005e: no outstanding request can strand a trigger', () {
    test(
        'an error absorbed by an older request still bounds the unacknowledged '
        'trigger and drains the queue', () async {
      final socket = FakeArtalizedSocket.demo();
      final controller = RunActivityController();
      final sent = <Map<String, dynamic>>[];
      late _InterceptTransport intercept;
      final executor = await _startExecutor(
        socket,
        controller,
        triggerAckTimeout: const Duration(milliseconds: 20),
        transportFactory: () {
          intercept = _InterceptTransport(socket.connect(), sent);
          return intercept;
        },
      );

      final first = executor.integrate('t-login');
      await pumpEventQueue();

      // A gap registers a runs.get the server never answers, so it sits ahead
      // of the trigger in send order.
      intercept.holdOutgoing.add(Verbs.runsGet);
      socket.emitNodeRun('t-login', 'nr-tests', NodeRunStatus.running,
          shortId: 'tests');
      socket.emitOutput('t-login', 'nr-tests', 'chunk 0');
      socket.dropOutputChunks('t-login', 'nr-tests', 2);
      socket.emitOutput('t-login', 'nr-tests', 'chunk 3');
      await pumpEventQueue();

      // The trigger the server refuses is the newer request, so the refusal is
      // attributed to the older pull instead.
      intercept.holdOutgoing.add(Verbs.triggerPipeline);
      final refused = executor.update('t-search');
      final queued = executor.update('t-docs');
      // Listen for the queued write's outcome from the moment it is queued: it
      // is dispatched only once the abandoned trigger's quarantine lapses, and
      // its own rejection must not land as an unhandled async error meanwhile.
      final queuedRejects =
          expectLater(queued, throwsA(isA<ArtalizedTransportException>()));
      await pumpEventQueue();
      intercept.inject({
        'type': Verbs.error,
        'code': RequestErrorCode.invalidInput,
        'message': "Missing required input: 'branch_id'",
      });
      await pumpEventQueue();

      // The bound rejects the stranded write rather than leaving it pending for
      // the rest of the session.
      await expectLater(refused, throwsA(isA<ArtalizedTransportException>()));
      // The abandoned trigger quarantines the channel, so the queued write is
      // not dispatched into the ambiguity straight away...
      await pumpEventQueue();
      expect(
        sent.where((m) => m['type'] == Verbs.triggerPipeline),
        hasLength(2),
      );
      // ...but the quarantine is bounded, so the queue still drains.
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(
        sent.where((m) => m['type'] == Verbs.triggerPipeline),
        hasLength(3),
      );
      await queuedRejects;

      socket.completeRun('t-login');
      await first;

      await executor.close();
      controller.dispose();
    });

    test(
        'a re-notified human turn registers one bounded prompt read, so no '
        'stale absorber swallows a later refusal', () async {
      final socket = FakeArtalizedSocket.demo();
      final controller = RunActivityController();
      final sent = <Map<String, dynamic>>[];
      late _InterceptTransport intercept;
      final executor = await _startExecutor(
        socket,
        controller,
        hitlPromptTimeout: const Duration(milliseconds: 20),
        transportFactory: () {
          intercept = _InterceptTransport(socket.connect(), sent);
          return intercept;
        },
      );

      final first = executor.integrate('t-login');
      await pumpEventQueue();
      socket.emitNodeRun('t-login', 'nr-review', NodeRunStatus.hitlNeeded,
          shortId: 'review');
      await pumpEventQueue();
      final runId = controller.forBranch('t-login')!.runId;

      // The prompt read is never answered, and the server re-notifies the same
      // open turn repeatedly.
      intercept.holdOutgoing.add(Verbs.hitlGet);
      for (var attempt = 0; attempt < 3; attempt++) {
        intercept.inject(HitlPending(
          runId: runId,
          nodeRunId: 'nr-review',
          turnIndex: 0,
          shortId: 'review',
        ).toWire());
      }
      await pumpEventQueue();
      // One turn, one read — a re-notification registers nothing new.
      expect(sent.where((m) => m['type'] == Verbs.hitlGet), hasLength(1));

      // The unanswered read releases on its bound.
      await Future<void>.delayed(const Duration(milliseconds: 60));

      // A refusal of the next trigger is therefore attributed to that trigger.
      intercept.holdOutgoing.add(Verbs.triggerPipeline);
      final refused = executor.update('t-search');
      await pumpEventQueue();
      intercept.inject({
        'type': Verbs.error,
        'code': RequestErrorCode.invalidInput,
        'message': "Missing required input: 'branch_id'",
      });
      await expectLater(
        refused,
        throwsA(isA<ArtalizedRefusedException>()
            .having((e) => e.code, 'code', RequestErrorCode.invalidInput)),
      );

      socket.completeRun('t-login');
      await first;

      await executor.close();
      controller.dispose();
    });

    test(
        'a trigger abandoned by the acknowledgement bound cannot bind the next '
        'write to the run it left behind', () async {
      final socket = FakeArtalizedSocket.demo();
      final controller = RunActivityController();
      final sent = <Map<String, dynamic>>[];
      late _InterceptTransport intercept;
      final executor = await _startExecutor(
        socket,
        controller,
        triggerAckTimeout: const Duration(milliseconds: 20),
        transportFactory: () {
          intercept = _InterceptTransport(socket.connect(), sent);
          return intercept;
        },
      );

      // The trigger never reaches the server, so its acknowledgement bound
      // fires and the write is rejected.
      intercept.holdOutgoing.add(Verbs.triggerPipeline);
      final abandoned = executor.integrate('t-login');
      await expectLater(
          abandoned, throwsA(isA<ArtalizedTransportException>()));

      // The next write is dispatched for real, but its own acknowledgement is
      // held back so the abandoned trigger's late reply arrives first.
      intercept.holdOutgoing.remove(Verbs.triggerPipeline);
      intercept.holdIncoming.add(Verbs.pipelineTriggered);
      final next = executor.update('t-search');
      await pumpEventQueue();
      intercept.inject({
        'type': Verbs.pipelineTriggered,
        'run_id': 'run-of-the-abandoned-trigger',
      });
      await pumpEventQueue();

      // The stale run is disowned, not adopted: nothing subscribes to it.
      expect(
        sent.where((m) =>
            m['type'] == Verbs.runsSubscribe &&
            m['scope_id'] == 'run-of-the-abandoned-trigger'),
        isEmpty,
      );
      expect(controller.forBranch('t-search'), isNull);

      // The real acknowledgement still binds the write to its own run.
      intercept.releaseIncoming();
      await pumpEventQueue();
      final runId = controller.forBranch('t-search')!.runId;
      expect(runId, isNot('run-of-the-abandoned-trigger'));
      expect(
        sent.where((m) =>
            m['type'] == Verbs.runsSubscribe && m['scope_id'] == runId),
        hasLength(1),
      );

      socket.completeRun('t-search');
      await next;

      await executor.close();
      controller.dispose();
    });

    test(
        'a trigger abandoned with no reply ever coming still lets the next '
        'write bind its own run', () async {
      final socket = FakeArtalizedSocket.demo();
      final controller = RunActivityController();
      final sent = <Map<String, dynamic>>[];
      late _InterceptTransport intercept;
      final executor = await _startExecutor(
        socket,
        controller,
        triggerAckTimeout: const Duration(milliseconds: 20),
        transportFactory: () {
          intercept = _InterceptTransport(socket.connect(), sent);
          return intercept;
        },
      );

      final first = executor.integrate('t-login');
      await pumpEventQueue();

      // A gap registers a runs.get the server never answers, so it sits ahead
      // of the trigger in send order and absorbs the next generic error.
      intercept.holdOutgoing.add(Verbs.runsGet);
      socket.emitNodeRun('t-login', 'nr-tests', NodeRunStatus.running,
          shortId: 'tests');
      socket.emitOutput('t-login', 'nr-tests', 'chunk 0');
      socket.dropOutputChunks('t-login', 'nr-tests', 2);
      socket.emitOutput('t-login', 'nr-tests', 'chunk 3');
      await pumpEventQueue();

      // The trigger is refused rather than merely slow, and that refusal is
      // attributed to the older pull — so no `pipeline_triggered` is ever
      // coming and nothing can repay the abandonment.
      intercept.holdOutgoing.add(Verbs.triggerPipeline);
      final abandoned = executor.update('t-docs');
      await pumpEventQueue();
      intercept.inject({
        'type': Verbs.error,
        'code': RequestErrorCode.invalidInput,
        'message': "Missing required input: 'branch_id'",
      });
      await expectLater(
          abandoned, throwsA(isA<ArtalizedTransportException>()));

      // Once the quarantine lapses the channel is clean again: the next write
      // binds its own run and subscribes to it, rather than having its
      // acknowledgement swallowed as a stale reply.
      intercept.holdOutgoing.remove(Verbs.triggerPipeline);
      final next = executor.update('t-search');
      await Future<void>.delayed(const Duration(milliseconds: 60));

      final runId = controller.forBranch('t-search')!.runId;
      expect(
        sent.where((m) =>
            m['type'] == Verbs.runsSubscribe && m['scope_id'] == runId),
        hasLength(1),
      );

      socket.completeRun('t-search');
      await next;

      // ...and so does the write after it, so the recovery is not one-shot.
      final third = executor.update('t-session');
      await pumpEventQueue();
      final thirdRunId = controller.forBranch('t-session')!.runId;
      expect(thirdRunId, isNot(runId));
      socket.completeRun('t-session');
      await third;

      socket.completeRun('t-login');
      await first;

      await executor.close();
      controller.dispose();
    });

    test(
        'a hitl.get reply that arrives after the prompt bound still surfaces '
        'the turn exactly once', () async {
      final socket = FakeArtalizedSocket.demo();
      final controller = RunActivityController();
      final sent = <Map<String, dynamic>>[];
      final surfaced = <HitlInteraction>[];
      late _InterceptTransport intercept;
      final executor = await _startExecutor(
        socket,
        controller,
        hitlPromptTimeout: const Duration(milliseconds: 20),
        onHitl: surfaced.add,
        transportFactory: () {
          intercept = _InterceptTransport(socket.connect(), sent);
          return intercept;
        },
      );

      final future = executor.integrate('t-login');
      await pumpEventQueue();

      // The prompt is answered, but its chunks are stuck in transit for longer
      // than the bound the read is held under.
      intercept.holdIncoming.add(Verbs.hitlGetChunk);
      socket.requestHitl('t-login', _prompt, nodeRunId: 'nr-review');
      await pumpEventQueue();
      expect(sent.where((m) => m['type'] == Verbs.hitlGet), hasLength(1));

      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(surfaced, isEmpty);

      // The bound releases only the outstanding slot: the turn is still being
      // assembled, so the late reply surfaces it rather than being dropped.
      intercept.releaseIncoming();
      await pumpEventQueue();
      expect(surfaced, hasLength(1));
      expect(surfaced.single.prompt, _prompt);

      surfaced.single.proceed();
      await pumpEventQueue();
      socket.completeRun('t-login');
      await future;

      await executor.close();
      controller.dispose();
    });

    test(
        'a refused hitl.get releases the turn, so the next notification reads '
        'it again without waiting for the bound', () async {
      final socket = FakeArtalizedSocket.demo();
      final controller = RunActivityController();
      final sent = <Map<String, dynamic>>[];
      late _InterceptTransport intercept;
      final executor = await _startExecutor(
        socket,
        controller,
        // Long enough that only the refusal, never the bound, can release it.
        hitlPromptTimeout: const Duration(seconds: 30),
        transportFactory: () {
          intercept = _InterceptTransport(socket.connect(), sent);
          return intercept;
        },
      );

      final future = executor.integrate('t-login');
      await pumpEventQueue();
      intercept.holdOutgoing.add(Verbs.hitlGet);
      socket.requestHitl('t-login', _prompt, nodeRunId: 'nr-review');
      await pumpEventQueue();
      final runId = controller.forBranch('t-login')!.runId;
      expect(sent.where((m) => m['type'] == Verbs.hitlGet), hasLength(1));

      // The server refuses the read; the turn itself stays open.
      intercept.inject({
        'type': Verbs.error,
        'code': PackErrorCode.notFound,
        'message': 'No pending request for that node run',
      });
      await pumpEventQueue();

      // A re-notification of the same turn reads it again immediately.
      intercept.inject(HitlPending(
        runId: runId,
        nodeRunId: 'nr-review',
        turnIndex: 0,
        shortId: 'review',
      ).toWire());
      await pumpEventQueue();
      expect(sent.where((m) => m['type'] == Verbs.hitlGet), hasLength(2));

      socket.completeRun('t-login');
      await future;

      await executor.close();
      controller.dispose();
    });

    test(
        'a prompt read that is never answered is recovered by the next '
        'notification, and the turn still surfaces exactly once', () async {
      final socket = FakeArtalizedSocket.demo();
      final controller = RunActivityController();
      final sent = <Map<String, dynamic>>[];
      final surfaced = <HitlInteraction>[];
      late _InterceptTransport intercept;
      final executor = await _startExecutor(
        socket,
        controller,
        hitlPromptTimeout: const Duration(milliseconds: 20),
        onHitl: surfaced.add,
        transportFactory: () {
          intercept = _InterceptTransport(socket.connect(), sent);
          return intercept;
        },
      );

      final future = executor.integrate('t-login');
      await pumpEventQueue();

      // The read never reaches the server, so its reply never arrives and the
      // prompt bound releases the turn with nothing assembled.
      intercept.holdOutgoing.add(Verbs.hitlGet);
      socket.requestHitl('t-login', _prompt, nodeRunId: 'nr-review');
      await pumpEventQueue();
      final runId = controller.forBranch('t-login')!.runId;
      expect(sent.where((m) => m['type'] == Verbs.hitlGet), hasLength(1));

      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(surfaced, isEmpty);

      // The server re-notifies the still-open turn: the read is re-issued
      // rather than swallowed by a latched registration.
      intercept.holdOutgoing.remove(Verbs.hitlGet);
      final pendingFrame = HitlPending(
        runId: runId,
        nodeRunId: 'nr-review',
        turnIndex: 0,
        shortId: 'review',
      ).toWire();
      intercept.inject(pendingFrame);
      await pumpEventQueue();
      expect(sent.where((m) => m['type'] == Verbs.hitlGet), hasLength(2));
      expect(surfaced, hasLength(1));
      expect(surfaced.single.prompt, _prompt);

      // A further re-notification of the surfaced turn neither re-reads it nor
      // prompts a second time.
      intercept.inject(pendingFrame);
      await pumpEventQueue();
      expect(sent.where((m) => m['type'] == Verbs.hitlGet), hasLength(2));
      expect(surfaced, hasLength(1));

      surfaced.single.proceed();
      await pumpEventQueue();
      socket.completeRun('t-login');
      await future;

      await executor.close();
      controller.dispose();
    });
  });
}
