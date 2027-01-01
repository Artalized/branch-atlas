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
import 'package:branch_atlas/data/artalized/websocket_git_provider.dart';
import 'package:branch_atlas/data/git_provider.dart';
import 'package:branch_atlas/data/optimistic.dart';
import 'package:flutter_test/flutter_test.dart';

/// Records every envelope sent over the wrapped transport so a test can assert
/// the exact write verb binding without changing behavior.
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

/// Wraps a transport so a test can assert the executor tore it down (no leaked
/// half-open connection) rather than leaving it live after a failed connect.
class _TrackingTransport implements ArtalizedTransport {
  _TrackingTransport(this._inner);

  final ArtalizedTransport _inner;
  bool closed = false;

  @override
  Stream<Map<String, dynamic>> get messages => _inner.messages;

  @override
  void send(Map<String, dynamic> message) => _inner.send(message);

  @override
  Future<void> close() {
    closed = true;
    return _inner.close();
  }
}

Future<WebSocketGitProvider> _startProvider(
  FakeArtalizedSocket socket, {
  List<Map<String, dynamic>>? sent,
}) async {
  final provider = WebSocketGitProvider(
    transportFactory: sent == null
        ? socket.connect
        : () => _RecordingTransport(socket.connect(), sent),
    discovery: socket.discovery,
    credential: 'addon_write_test',
    projectId: socket.projectId,
    reconnectBackoff: Duration.zero,
  );
  await provider.start();
  return provider;
}

Future<WebSocketGitExecutor> _startExecutor(
  FakeArtalizedSocket socket, {
  List<Map<String, dynamic>>? sent,
  RunSettleMode settleMode = RunSettleMode.onCompleted,
  BranchDeltaObserver? deltaObserver,
  HitlHandler? onHitl,
  Duration reBaselineTimeout = const Duration(seconds: 5),
  ArtalizedTransportFactory? transportFactory,
  String? projectId,
  ApprovalMode Function(String kind)? approvalFor,
}) async {
  final executor = WebSocketGitExecutor(
    transportFactory: transportFactory ??
        (sent == null
            ? socket.connect
            : () => _RecordingTransport(socket.connect(), sent)),
    discovery: socket.discovery,
    credential: 'addon_write_test',
    projectId: projectId ?? socket.projectId,
    settleMode: settleMode,
    approvalFor: approvalFor,
    deltaObserver: deltaObserver,
    onHitl: onHitl,
    reBaselineTimeout: reBaselineTimeout,
    reconnectBackoff: Duration.zero,
  );
  await executor.start();
  return executor;
}

/// Minimal stand-in for `atlas_screen.dart`'s `_runAction` / `_settle` loop,
/// which is reused UNCHANGED. It exercises the real [Optimistic] prediction
/// helpers against the real executor: predict a patch, apply it as an overlay,
/// call the executor, and remove the overlay on settle (success OR failure).
/// The displayed model is authoritative truth merged with the live overlay.
class _LoopHarness {
  _LoopHarness(this.provider, this.executor);

  final GitProvider provider;
  final GitExecutor executor;
  final List<OptimisticAction> actions = [];
  int _counter = 0;

  Map<String, Branch> get displayed =>
      Optimistic.displayed(provider.getGraph().branches, actions);

  Future<void> run(String kind, String id) {
    final actionId = 'a${++_counter}';
    final patch = Optimistic.predict(kind, id, displayed);
    actions.add(OptimisticAction(
      id: actionId,
      kind: kind,
      branchId: id,
      patch: patch,
    ));
    final call =
        kind == 'integrate' ? executor.integrate(id) : executor.update(id);
    return call.then((_) {
      actions.removeWhere((a) => a.id == actionId);
    }).catchError((_) {
      actions.removeWhere((a) => a.id == actionId);
    });
  }
}

/// The escalation prompt the pack's interactive node writes. Its decision
/// options live in the text itself — there is no options array on the wire.
const String _escalationPrompt =
    "Supervised integrate: the review's confidence did not clear the pack's "
    "threshold. Choose 'proceed' to apply the merge anyway, or 'abort' to end "
    'the run without writing.';

void main() {
  group('TC-001: pipelines are discovered and addressed by registration id',
      () {
    test(
        'discovery matches on pack provenance and deployed config path, not on '
        'a name', () async {
      final socket = FakeArtalizedSocket.demo();
      final sent = <Map<String, dynamic>>[];
      final executor = await _startExecutor(socket, sent: sent);

      // Discovery is the first thing after the handshake — nothing can be
      // triggered before it resolves.
      expect(
        sent.any((m) =>
            m['type'] == Verbs.listPipelines &&
            m['project_id'] == socket.projectId),
        isTrue,
      );
      expect(executor.pipelines.keys.toSet(), {
        PipelineKind.integrate,
        PipelineKind.update,
        PipelineKind.cleanUp,
      });
      expect(executor.pipelines[PipelineKind.integrate]!.id,
          socket.pipelineIds[PipelineKind.integrate]);
      // The identically-named registration of another pack is not selected.
      expect(
        executor.pipelines.values.any((p) => p.id == socket.foreignPipeline.id),
        isFalse,
      );

      await executor.close();
    });

    test(
        'integrate triggers by registration id with a flat inputs map keyed by '
        'branch_id', () async {
      final socket = FakeArtalizedSocket.demo();
      final sent = <Map<String, dynamic>>[];
      final executor = await _startExecutor(socket, sent: sent);

      final future = executor.integrate('t-login');
      await pumpEventQueue();

      final trigger =
          sent.firstWhere((m) => m['type'] == Verbs.triggerPipeline);
      expect(trigger['pipeline_id'], socket.pipelineIds[PipelineKind.integrate]);
      // The retired namespaced name is never sent, and the input is flat and
      // keyed by the pipeline's own declared name.
      expect(trigger.containsKey('pipeline'), isFalse);
      expect(trigger.containsKey('input'), isFalse);
      expect(trigger['inputs'], {'branch_id': 't-login'});
      // Only the target branch id is sent; the strategy is the pack's to own.
      expect((trigger['inputs'] as Map).containsKey('strategy'), isFalse);

      socket.completeRun('t-login');
      await future;

      await executor.close();
    });

    test('update maps to the update registration and resolves on completed',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final sent = <Map<String, dynamic>>[];
      final executor = await _startExecutor(socket, sent: sent);

      final future = executor.update('t-session');
      await pumpEventQueue();

      final trigger =
          sent.firstWhere((m) => m['type'] == Verbs.triggerPipeline);
      expect(trigger['pipeline_id'], socket.pipelineIds[PipelineKind.update]);
      expect(trigger['inputs'], {'branch_id': 't-session'});

      socket.completeRun('t-session');
      await future;

      await executor.close();
    });
  });

  test('a run carries the chosen approval, and nothing for the default',
      () async {
    final socket = FakeArtalizedSocket.demo();
    final sent = <Map<String, dynamic>>[];
    final executor = await _startExecutor(
      socket,
      sent: sent,
      approvalFor: (kind) => kind == PipelineKind.update
          ? ApprovalMode.never
          : ApprovalMode.whenUnsure,
    );
    Object? lastInputs() => sent
        .lastWhere((m) => m['type'] == Verbs.triggerPipeline)['inputs'];

    final update = executor.update('t-session');
    await pumpEventQueue();
    expect(lastInputs(), {'branch_id': 't-session', 'approval': 'never'});
    socket.completeRun('t-session');
    await update;

    final integrate = executor.integrate('t-login');
    await pumpEventQueue();
    expect(lastInputs(), {'branch_id': 't-login'});
    socket.completeRun('t-login');
    await integrate;

    await executor.close();
  });

  group('TC-002: correlation is by run_id; the retired verbs are gone', () {
    test('the trigger correlates by the run_id on pipeline_triggered', () async {
      final socket = FakeArtalizedSocket.demo();
      final sent = <Map<String, dynamic>>[];
      final executor = await _startExecutor(socket, sent: sent);

      final future = executor.integrate('t-login');
      await pumpEventQueue();

      // No per-request correlation id rides on the trigger; the run is
      // addressed by what the acknowledgement returned.
      final trigger =
          sent.firstWhere((m) => m['type'] == Verbs.triggerPipeline);
      expect(trigger.containsKey('id'), isFalse);

      final runId = socket.latestRunId('t-login');
      expect(runId, isNotNull);
      final subscribe =
          sent.firstWhere((m) => m['type'] == Verbs.runsSubscribe);
      expect(subscribe['scope'], RunScope.run);
      expect(subscribe['scope_id'], runId);

      socket.completeRun('t-login');
      await future;

      await executor.close();
    });

    test('a declared-input refusal arrives as the generic error frame', () async {
      final socket = FakeArtalizedSocket.demo()
        ..triggerOutcome = TriggerOutcome.invalidInput;
      final executor = await _startExecutor(socket);

      await expectLater(
        executor.integrate('t-login'),
        throwsA(isA<ArtalizedRefusedException>()
            .having((e) => e.code, 'code', RequestErrorCode.invalidInput)),
      );
      // No run row was ever created.
      expect(socket.latestRunId('t-login'), isNull);

      await executor.close();
    });

    test('the retired verbs are absent from the client protocol', () {
      // The provisional accept/error reply verbs and the single runs.event
      // frame are removed outright rather than kept behind a flag.
      const surface = [
        Verbs.triggerPipeline,
        Verbs.pipelineTriggered,
        Verbs.runsSubscribe,
        Verbs.runsSubscribed,
        Verbs.runStateChanged,
        Verbs.nodeRunStateChanged,
        Verbs.nodeOutputChunk,
        Verbs.runsGet,
        Verbs.hitlPending,
        Verbs.hitlGet,
        Verbs.hitlGetChunk,
        Verbs.hitlRespondMessage,
        Verbs.hitlRespondAccept,
      ];
      expect(
        surface.any((verb) => const [
              'trigger_pipeline.accepted',
              'trigger_pipeline.error',
              'runs.event',
              'runs.progress',
            ].contains(verb)),
        isFalse,
      );
      // The run vocabulary is the delivered one: no `succeeded`, no
      // `awaiting_hitl`, `completed` is terminal success.
      expect(RunState.terminal,
          {RunState.completed, RunState.failed, RunState.cancelled});
      expect(RunState.isTerminal('succeeded'), isFalse);
      expect(RunState.isTerminal(RunState.paused), isFalse);
    });
  });

  group('TC-003: run_state_changed reconciles the optimistic action', () {
    test('terminal completed resolves the write and truth has moved', () async {
      final socket = FakeArtalizedSocket.demo();
      final provider = await _startProvider(socket);
      final executor = await _startExecutor(socket);
      final harness = _LoopHarness(provider, executor);

      final before =
          provider.getGraph().branches.firstWhere((b) => b.id == 't-login');
      expect(before.ahead, greaterThan(0));

      final future = harness.run('integrate', 't-login');
      // Optimistic overlay: the branch's ahead is predicted to 0 immediately.
      expect(harness.displayed['t-login']!.ahead, 0);
      await pumpEventQueue();

      socket.completeRun('t-login');
      await future;
      await pumpEventQueue();

      // The overlay is gone and authoritative truth now equals the prediction.
      expect(harness.actions, isEmpty);
      expect(
        provider.getGraph().branches.firstWhere((b) => b.id == 't-login').ahead,
        0,
      );
      expect(harness.displayed['t-login']!.ahead, 0);

      await executor.close();
      await provider.close();
    });

    test('a non-terminal paused transition never settles the write', () async {
      final socket = FakeArtalizedSocket.demo();
      final executor = await _startExecutor(socket);

      var settled = false;
      final future = executor
          .integrate('t-login')
          .then((_) => settled = true)
          .catchError((_) => settled = true);
      await pumpEventQueue();

      socket.emitRunning('t-login');
      socket.emitPaused('t-login');
      await pumpEventQueue();
      expect(settled, isFalse);

      socket.completeRun('t-login');
      await future;
      expect(settled, isTrue);

      await executor.close();
    });

    test('terminal failed rejects the write and rolls the prediction back',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final provider = await _startProvider(socket);
      final executor = await _startExecutor(socket);
      final harness = _LoopHarness(provider, executor);

      final before =
          provider.getGraph().branches.firstWhere((b) => b.id == 't-login');

      final future = harness.run('integrate', 't-login');
      expect(harness.displayed['t-login']!.ahead, 0); // optimistic
      await pumpEventQueue();

      socket.failRun('t-login', 'conflict in app/lib/data/optimistic.dart');
      await future;
      await pumpEventQueue();

      // Rolled back: the overlay is removed and truth is unchanged.
      expect(harness.actions, isEmpty);
      expect(harness.displayed['t-login']!.ahead, before.ahead);

      await executor.close();
      await provider.close();
    });

    test('failed and cancelled both reject with the mapped taxonomy error',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final executor = await _startExecutor(socket);

      final failed = executor.integrate('t-login');
      await pumpEventQueue();
      socket.failRun('t-login', 'merge conflict', failureKind: 'merge_conflict');
      await expectLater(
        failed,
        throwsA(isA<ArtalizedRefusedException>()
            .having((e) => e.code, 'code', 'merge_conflict')),
      );

      final cancelled = executor.integrate('t-oauth');
      await pumpEventQueue();
      socket.cancelRun('t-oauth', 'cancelled by the operator');
      await expectLater(cancelled, throwsA(isA<ArtalizedRefusedException>()));

      await executor.close();
    });
  });

  group('TC-003b: cross-stream ordering (no flicker)', () {
    test('delta-before-completed: truth moves before the write settles',
        () async {
      final socket = FakeArtalizedSocket.demo()
        ..runOrdering = RunDeltaOrdering.deltaBeforeCompleted;
      final provider = await _startProvider(socket);
      final executor = await _startExecutor(socket);

      int aheadOf(String id) =>
          provider.getGraph().branches.firstWhere((b) => b.id == id).ahead;

      int? truthAtSettle;
      final future = executor
          .integrate('t-login')
          .then((_) => truthAtSettle = aheadOf('t-login'));
      await pumpEventQueue();
      socket.completeRun('t-login');
      await future;
      await pumpEventQueue();

      expect(truthAtSettle, 0);
      expect(aheadOf('t-login'), 0);

      await executor.close();
      await provider.close();
    });

    test(
        'completed-before-delta: settle-on-delta holds the overlay until the '
        'correlated delta lands', () async {
      final socket = FakeArtalizedSocket.demo()
        ..runOrdering = RunDeltaOrdering.completedBeforeDelta
        // Emit the completed state but suppress its truth delta, so the write
        // cannot settle on completed alone — it must wait for the delta.
        ..emitSuccessDelta = false;
      final provider = await _startProvider(socket);
      final executor = await _startExecutor(
        socket,
        settleMode: RunSettleMode.onDelta,
        deltaObserver: provider,
      );

      var settled = false;
      final future = executor.integrate('t-login').then((_) => settled = true);
      await pumpEventQueue();

      socket.completeRun('t-login'); // completed, but no delta yet
      await pumpEventQueue();
      expect(settled, isFalse);

      // The authoritative delta finally lands and the write settles.
      socket.emitDelta('t-login', ahead: 0);
      await pumpEventQueue();
      await future;
      expect(settled, isTrue);

      await executor.close();
      await provider.close();
    });

    test(
        'an integrate that deletes its target branch settles on the delta, '
        'not on the re-baseline timeout', () async {
      final socket = FakeArtalizedSocket.demo()
        ..runOrdering = RunDeltaOrdering.completedBeforeDelta
        ..integrateDeletesBranch = true;
      final provider = await _startProvider(socket);
      final executor = await _startExecutor(
        socket,
        settleMode: RunSettleMode.onDelta,
        deltaObserver: provider,
        // Long enough that settling can only have come from the delta.
        reBaselineTimeout: const Duration(seconds: 30),
      );

      var settled = false;
      final future = executor.integrate('t-login').then((_) => settled = true);
      await pumpEventQueue();

      socket.completeRun('t-login');
      await pumpEventQueue();
      await future;

      expect(settled, isTrue);

      await executor.close();
      await provider.close();
    });

    test('the bounded re-baseline timeout resolves a stranded overlay',
        () async {
      final socket = FakeArtalizedSocket.demo()..emitSuccessDelta = false;
      final providerSent = <Map<String, dynamic>>[];
      final provider = await _startProvider(socket, sent: providerSent);
      final executor = await _startExecutor(
        socket,
        settleMode: RunSettleMode.onDelta,
        deltaObserver: provider,
        reBaselineTimeout: const Duration(milliseconds: 20),
      );

      var settled = false;
      final future = executor.integrate('t-login').then((_) => settled = true);
      await pumpEventQueue();
      socket.completeRun('t-login'); // completed, delta suppressed indefinitely
      await pumpEventQueue();
      expect(settled, isFalse);

      final graphQueriesBefore = providerSent
          .where((m) =>
              m['type'] == Verbs.packQuery &&
              m['capability'] == PackCapability.graph)
          .length;

      await Future<void>.delayed(const Duration(milliseconds: 60));
      await future;
      expect(settled, isTrue);

      final graphQueriesAfter = providerSent
          .where((m) =>
              m['type'] == Verbs.packQuery &&
              m['capability'] == PackCapability.graph)
          .length;
      expect(graphQueriesAfter, greaterThan(graphQueriesBefore));
      expect(
        provider.getGraph().branches.firstWhere((b) => b.id == 't-login').ahead,
        0,
      );

      await executor.close();
      await provider.close();
    });
  });

  group('TC-004: a human turn is keyed on hitl.pending plus the node run', () {
    test('the four-verb exchange answers the turn and the run proceeds',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final sent = <Map<String, dynamic>>[];
      HitlInteraction? surfaced;
      final executor = await _startExecutor(socket,
          sent: sent, onHitl: (i) => surfaced = i);

      final future = executor.integrate('t-login');
      await pumpEventQueue();
      socket.requestHitl('t-login', _escalationPrompt);
      await pumpEventQueue();

      // The prompt is read with hitl.get, keyed by (run_id, node_run_id).
      final get = sent.firstWhere((m) => m['type'] == Verbs.hitlGet);
      expect(get['run_id'], socket.latestRunId('t-login'));
      expect(get['node_run_id'], 'node-run-escalate');

      expect(surfaced, isNotNull);
      // The options are carried in the prompt text, not in an options array.
      expect(surfaced!.prompt, contains("'proceed'"));
      expect(surfaced!.turnIndex, 0);

      surfaced!.proceed();
      await pumpEventQueue();

      final message =
          sent.firstWhere((m) => m['type'] == Verbs.hitlRespondMessage);
      expect(message['response'], 'proceed');
      expect(message['turn_index'], 0);
      // Both verbs are required: accept closes the turn after the message.
      expect(sent.any((m) => m['type'] == Verbs.hitlRespondAccept), isTrue);

      await future; // the run continued and completed

      await executor.close();
    });

    test('abort rejects the write and rolls back', () async {
      final socket = FakeArtalizedSocket.demo();
      final provider = await _startProvider(socket);
      HitlInteraction? surfaced;
      final executor =
          await _startExecutor(socket, onHitl: (i) => surfaced = i);
      final harness = _LoopHarness(provider, executor);

      final before =
          provider.getGraph().branches.firstWhere((b) => b.id == 't-login');
      final future = harness.run('integrate', 't-login');
      await pumpEventQueue();
      socket.requestHitl('t-login', _escalationPrompt);
      await pumpEventQueue();

      expect(surfaced, isNotNull);
      surfaced!.abort();
      await future;
      await pumpEventQueue();

      // Aborted → rejected → the overlay is rolled back to authoritative truth.
      expect(harness.actions, isEmpty);
      expect(harness.displayed['t-login']!.ahead, before.ahead);

      await executor.close();
      await provider.close();
    });

    test('a non-member answer is re-prompted rather than decided unilaterally',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final surfaced = <HitlInteraction>[];
      final executor =
          await _startExecutor(socket, onHitl: surfaced.add);

      final future = executor.integrate('t-login');
      await pumpEventQueue();
      socket.requestHitl('t-login', _escalationPrompt);
      await pumpEventQueue();
      expect(surfaced, hasLength(1));

      // The client passes the human's text through; the engine validates it
      // against the options in the prompt and opens the next turn.
      surfaced.first.respond('nuke');
      await pumpEventQueue();
      expect(surfaced, hasLength(2));
      expect(surfaced.last.turnIndex, 1);

      surfaced.last.abort();
      await expectLater(future, throwsA(isA<ArtalizedRefusedException>()));

      await executor.close();
    });

    test('an unanswered turn stays pending indefinitely (D1: no client timeout)',
        () async {
      final socket = FakeArtalizedSocket.demo();
      HitlInteraction? surfaced;
      final executor =
          await _startExecutor(socket, onHitl: (i) => surfaced = i);

      var done = false;
      unawaited(executor
          .integrate('t-login')
          .then((_) => done = true)
          .catchError((_) => done = true));
      await pumpEventQueue();
      socket.requestHitl('t-login', _escalationPrompt);
      await pumpEventQueue();

      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(done, isFalse);

      surfaced!.abort();
      await pumpEventQueue();

      await executor.close();
    });
  });

  group('TC-005: executor failures map to the three-way error taxonomy', () {
    test('refused → domain refusal exception and rollback', () async {
      final socket = FakeArtalizedSocket.demo()
        ..triggerOutcome = TriggerOutcome.refused;
      final provider = await _startProvider(socket);
      final executor = await _startExecutor(socket);
      final harness = _LoopHarness(provider, executor);

      final before =
          provider.getGraph().branches.firstWhere((b) => b.id == 't-login');

      await expectLater(
        executor.integrate('t-login'),
        throwsA(isA<ArtalizedRefusedException>()),
      );

      final looped = harness.run('integrate', 't-oauth');
      expect(harness.displayed['t-oauth']!.ahead, 0);
      await looped;
      expect(harness.actions, isEmpty);
      expect(harness.displayed['t-login']!.ahead, before.ahead);

      await executor.close();
      await provider.close();
    });

    test(
        'not_authorized → per-request denial maps to the refused taxonomy '
        'and rolls back', () async {
      final socket = FakeArtalizedSocket.demo()
        ..triggerOutcome = TriggerOutcome.notAuthorized;
      final provider = await _startProvider(socket);
      final executor = await _startExecutor(socket);
      final harness = _LoopHarness(provider, executor);

      final before =
          provider.getGraph().branches.firstWhere((b) => b.id == 't-login');

      await expectLater(
        executor.integrate('t-login'),
        throwsA(isA<ArtalizedRefusedException>()
            .having((e) => e.code, 'code', 'capability_not_granted')),
      );

      // The denial is evaluated before any capability is resolved, so the
      // published frame carries nothing identifying the refused verb.
      final denial = socket.lastDenial;
      expect(denial, isNotNull);
      expect(denial!.containsKey('verb'), isFalse);

      final looped = harness.run('integrate', 't-login');
      expect(harness.displayed['t-login']!.ahead, 0);
      await looped;
      expect(harness.actions, isEmpty);
      expect(harness.displayed['t-login']!.ahead, before.ahead);

      await executor.close();
      await provider.close();
    });

    test('version → fail-closed exception, no retry', () async {
      final socket = FakeArtalizedSocket.demo()
        ..triggerOutcome = TriggerOutcome.version;
      var opens = 0;
      final executor = await _startExecutor(
        socket,
        transportFactory: () {
          opens++;
          return socket.connect();
        },
      );
      expect(opens, 1);

      await expectLater(
        executor.integrate('t-login'),
        throwsA(isA<ArtalizedVersionException>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(opens, 1);

      await executor.close();
    });

    test('transport → reconnect-and-reconcile, write rejects with transport',
        () async {
      final socket = FakeArtalizedSocket.demo()
        ..triggerOutcome = TriggerOutcome.transport;
      var opens = 0;
      final executor = await _startExecutor(
        socket,
        transportFactory: () {
          opens++;
          return socket.connect();
        },
      );
      expect(opens, 1);

      await expectLater(
        executor.integrate('t-login'),
        throwsA(isA<ArtalizedTransportException>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(opens, greaterThanOrEqualTo(2));

      await executor.close();
    });

    test('an unknown project fails discovery, so nothing can be triggered',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final executor = WebSocketGitExecutor(
        transportFactory: socket.connect,
        discovery: socket.discovery,
        credential: 'addon_write_test',
        projectId: 'proj-does-not-exist',
        reconnectBackoff: Duration.zero,
      );

      await expectLater(
        executor.start(),
        throwsA(isA<ArtalizedRefusedException>()),
      );

      await executor.close();
    });
  });

  group(
      'TC-006: connect-time terminal rejection fails closed — no background '
      'reconnect, no leaked half-open transport', () {
    test(
        'a terminal auth_error rejection that closes the socket does '
        'not trigger a background reconnect', () async {
      final socket =
          FakeArtalizedSocket.demo(authOutcome: AuthOutcome.invalidCredential);
      var opens = 0;
      final executor = WebSocketGitExecutor(
        transportFactory: () {
          opens++;
          return socket.connect();
        },
        discovery: socket.discovery,
        credential: 'addon_write_test',
        projectId: socket.projectId,
        reconnectBackoff: Duration.zero,
      );

      await expectLater(
        executor.start(),
        throwsA(isA<ArtalizedAuthException>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(opens, 1);

      await executor.close();
    });

    test(
        'a major mismatch fails closed at discovery — no transport is ever '
        'opened and the credential is never presented', () async {
      final socket = FakeArtalizedSocket.demo(advertisedApiVersion: '2.0.0');
      final opened = <_TrackingTransport>[];
      final executor = WebSocketGitExecutor(
        transportFactory: () {
          final transport = _TrackingTransport(socket.connect());
          opened.add(transport);
          return transport;
        },
        discovery: socket.discovery,
        credential: 'addon_write_test',
        projectId: socket.projectId,
        reconnectBackoff: Duration.zero,
      );

      await expectLater(
        executor.start(),
        throwsA(isA<ArtalizedVersionException>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(opened, isEmpty);

      await executor.close();
    });
  });
}
