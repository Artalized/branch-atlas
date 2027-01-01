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

import 'package:branch_atlas/data/artalized/protocol.dart';
import 'package:branch_atlas/data/run_activity.dart';
import 'package:flutter_test/flutter_test.dart';

NodeRunEvent _nodeRun(
  String nodeRunId,
  String status, {
  String runId = 'run-1',
  String? shortId,
  String? nodeName,
}) =>
    NodeRunEvent(
      runId: runId,
      nodeRunId: nodeRunId,
      status: status,
      shortId: shortId ?? nodeRunId,
      nodeName: nodeName,
    );

NodeOutputChunk _chunk(
  String nodeRunId,
  int seq,
  String content, {
  String runId = 'run-1',
  String? stream,
}) =>
    NodeOutputChunk(
      runId: runId,
      nodeRunId: nodeRunId,
      seq: seq,
      content: content,
      stream: stream,
    );

RunActivity _activity() => RunActivity(
      runId: 'run-1',
      branchId: 't-login',
      kind: PipelineKind.integrate,
    );

void main() {
  group('TC-005a: the delivered frames decode as the contract specifies', () {
    test('run_state_changed decodes its status and failure detail', () {
      final event = RunStateEvent.fromWire({
        'type': Verbs.runStateChanged,
        'pipeline_id': 'pipe-1',
        'run_id': 'run-1',
        'status': RunState.failed,
        'failure_reason': "aborted: the human answered 'abort'",
        'failure_kind': 'node_failure',
      });

      expect(event.runId, 'run-1');
      expect(event.status, RunState.failed);
      expect(event.isTerminal, isTrue);
      expect(event.error.category, ErrorCategory.refused);
      expect(event.error.code, 'node_failure');
      expect(event.error.message, contains('abort'));
    });

    test('node_run_state_changed and node.output_chunk decode their keys', () {
      final node = NodeRunEvent.fromWire({
        'type': Verbs.nodeRunStateChanged,
        'run_id': 'run-1',
        'node_run_id': 'nr-1',
        'node_id': 'uuid-1',
        'short_id': 'review',
        'node_name': 'AI review',
        'status': NodeRunStatus.running,
        'variable_scope': 'run-1',
      });
      expect(node.shortId, 'review');
      expect(node.nodeName, 'AI review');
      expect(node.variableScope, 'run-1');

      final chunk = NodeOutputChunk.fromWire({
        'type': Verbs.nodeOutputChunk,
        'run_id': 'run-1',
        'node_run_id': 'nr-1',
        'seq': 0,
        'stream': 'stdout',
        'content': 'Reviewing...',
      });
      expect(chunk.seq, 0);
      expect(chunk.content, 'Reviewing...');
      expect(chunk.stream, 'stdout');
    });

    test('hitl.pending and hitl.get_chunk decode the turn keys', () {
      final pending = HitlPending.fromWire({
        'type': Verbs.hitlPending,
        'run_id': 'run-1',
        'node_id': 'escalate',
        'short_id': 'escalate',
        'node_run_id': 'nr-escalate',
        'node_label': 'Human decision required',
        'turn_index': 0,
      });
      expect(pending.nodeRunId, 'nr-escalate');
      expect(pending.turnIndex, 0);
      expect(pending.nodeLabel, 'Human decision required');

      final chunk = HitlPromptChunk.fromWire({
        'type': Verbs.hitlGetChunk,
        'run_id': 'run-1',
        'node_run_id': 'nr-escalate',
        'index': 0,
        'content': "Choose 'proceed' or 'abort'.",
        'turn_index': 0,
        'final': true,
      });
      expect(chunk.isFinal, isTrue);
      expect(chunk.content, contains('proceed'));
    });

    test('the runs.get reply decodes the flat node-run tree', () {
      final snapshot = RunSnapshot.fromWire({
        'id': 'run-1',
        'status': RunState.running,
        'node_runs': [
          {
            'node_run_id': 'nr-1',
            'short_id': 'tests',
            'status': NodeRunStatus.completed,
            'output_chunks': [
              {'seq': 0, 'content': 'first', 'stream': 'stdout'},
              {'seq': 1, 'content': 'second'},
            ],
          },
        ],
      });

      expect(snapshot.runId, 'run-1');
      expect(snapshot.nodeRuns.single.shortId, 'tests');
      expect(snapshot.nodeRuns.single.outputChunks.map((c) => c.content),
          ['first', 'second']);
      // A snapshot entry converts to the same event shape a pushed frame has,
      // so both merge through one path.
      expect(snapshot.nodeRuns.single.asEvent('run-1').status,
          NodeRunStatus.completed);
    });

    test('toWire round-trips back through fromWire without loss', () {
      const event = NodeRunEvent(
        runId: 'run-1',
        nodeRunId: 'nr-1',
        status: NodeRunStatus.hitlNeeded,
        shortId: 'escalate',
        nodeName: 'Human decision required',
      );
      final round = NodeRunEvent.fromWire(event.toWire());
      expect(round.status, event.status);
      expect(round.shortId, event.shortId);
      expect(round.nodeName, event.nodeName);
    });
  });

  group('TC-005b: node runs merge by node_run_id in arrival order', () {
    test('a repeated node run transitions in place rather than duplicating', () {
      final activity = _activity();
      activity.applyNodeRun(_nodeRun('nr-1', NodeRunStatus.running,
          shortId: 'tests', nodeName: 'Repository tests'));
      activity.applyNodeRun(_nodeRun('nr-1', NodeRunStatus.completed));
      activity.applyNodeRun(_nodeRun('nr-2', NodeRunStatus.running,
          shortId: 'review'));

      expect(activity.nodeRuns, hasLength(2));
      expect(activity.nodeRuns.first.status, NodeRunStatus.completed);
      // The later frame carried no name; the known one is retained.
      expect(activity.nodeRuns.first.label, 'Repository tests');
      expect(activity.nodeRuns.last.shortId, 'review');
    });

    test('an unknown node status is retained and rendered inertly', () {
      final activity = _activity();
      activity.applyNodeRun(_nodeRun('nr-1', 'quarantined'));

      expect(activity.nodeRuns.single.status, 'quarantined');
      expect(activity.isAwaitingHitl, isFalse);
    });

    test('output for an unseen node run still creates its card', () {
      final activity = _activity();
      activity.appendOutput(_chunk('nr-late', 0, 'early output'));

      expect(activity.nodeRuns.single.nodeRunId, 'nr-late');
      expect(activity.nodeRuns.single.tail.chunks.single.content,
          'early output');
    });
  });

  group('TC-005c: output append is incremental, append-only, and bounded', () {
    test('re-sending a seen chunk is idempotent and never rewrites it', () {
      final activity = _activity();
      activity.applyNodeRun(_nodeRun('nr-1', NodeRunStatus.running));
      activity.appendOutput(_chunk('nr-1', 0, 'first'));
      activity.appendOutput(_chunk('nr-1', 1, 'second'));
      activity.appendOutput(_chunk('nr-1', 0, 'REWRITTEN'));

      final tail = activity.nodeRuns.single.tail;
      expect([for (final chunk in tail.chunks) chunk.content],
          ['first', 'second']);
    });

    test('the ring buffer keeps the most recent kNodeOutputTailChunks chunks',
        () {
      final tail = NodeOutputTail(capacity: 3);
      tail.append([
        for (var seq = 0; seq < 6; seq++) _chunk('nr-1', seq, 'chunk $seq'),
      ]);

      expect([for (final chunk in tail.chunks) chunk.content],
          ['chunk 3', 'chunk 4', 'chunk 5']);
      expect(tail.truncatedCount, 3);
      expect(tail.isTruncated, isTrue);
    });

    test('out-of-order chunks within one append are ordered by seq', () {
      final tail = NodeOutputTail();
      tail.append([
        _chunk('nr-1', 2, 'third'),
        _chunk('nr-1', 0, 'first'),
        _chunk('nr-1', 1, 'second'),
      ]);

      expect([for (final chunk in tail.chunks) chunk.content],
          ['first', 'second', 'third']);
    });
  });

  group('TC-005d: a runs.get snapshot is the authoritative rebuild point', () {
    test('the snapshot restores chunks the gap lost, in seq order', () {
      final activity = _activity();
      activity.applyNodeRun(_nodeRun('nr-1', NodeRunStatus.running));
      activity.appendOutput(_chunk('nr-1', 0, 'chunk 0'));
      // A gap: chunks 1 and 2 never arrived, and 3 pushed the tail past them.
      activity.appendOutput(_chunk('nr-1', 3, 'chunk 3'));

      activity.applySnapshot(RunSnapshot(
        runId: 'run-1',
        status: RunState.running,
        nodeRuns: [
          NodeRunSnapshot(
            nodeRunId: 'nr-1',
            status: NodeRunStatus.completed,
            shortId: 'tests',
            outputChunks: [
              for (var seq = 0; seq < 4; seq++)
                _chunk('nr-1', seq, 'chunk $seq'),
            ],
          ),
        ],
      ));

      final node = activity.nodeRuns.single;
      expect([for (final chunk in node.tail.chunks) chunk.seq], [0, 1, 2, 3]);
      expect(node.status, NodeRunStatus.completed);
      expect(activity.overallState, RunState.running);
    });

    test('a snapshot adds node runs the client never saw', () {
      final activity = _activity();
      activity.applySnapshot(const RunSnapshot(
        runId: 'run-1',
        status: RunState.completed,
        nodeRuns: [
          NodeRunSnapshot(
              nodeRunId: 'nr-1',
              status: NodeRunStatus.completed,
              shortId: 'precheck'),
          NodeRunSnapshot(
              nodeRunId: 'nr-2',
              status: NodeRunStatus.completed,
              shortId: 'tests'),
        ],
      ));

      expect([for (final node in activity.nodeRuns) node.shortId],
          ['precheck', 'tests']);
      expect(activity.isTerminal, isTrue);
    });
  });

  group('TC-004c: the human turn is keyed on the node run, not the run', () {
    const request = HitlRequest(
      runId: 'run-1',
      nodeRunId: 'nr-escalate',
      turnIndex: 0,
      prompt: "Choose 'proceed' or 'abort'.",
      nodeLabel: 'Human decision required',
    );

    test('a hitl_needed node run marks the activity as awaiting a human', () {
      final activity = _activity();
      activity.applyState(RunState.running);
      activity.applyNodeRun(_nodeRun('nr-escalate', NodeRunStatus.hitlNeeded));

      // The run keeps the status it had — there is no run-level human state.
      expect(activity.overallState, RunState.running);
      expect(activity.isAwaitingHitl, isTrue);
    });

    test('answering clears the prompt and forwards the response', () {
      final activity = _activity();
      String? answered;
      activity.applyHitl(request, (response) => answered = response);
      expect(activity.hitlRequest, request);

      activity.respondHitl('proceed');
      expect(activity.hitlRequest, isNull);
      expect(answered, 'proceed');
    });

    test('a terminal run clears an outstanding prompt', () {
      final activity = _activity();
      activity.applyHitl(request, (_) {});
      activity.applyState(RunState.failed);

      expect(activity.hitlRequest, isNull);
      expect(activity.isTerminal, isTrue);
    });
  });

  group('TC-005e: the controller correlates runs to branches', () {
    test('a run is surfaced per branch and a new run supersedes the prior', () {
      final controller = RunActivityController();
      controller.onNodeRunState('t-login', 'run-1', PipelineKind.integrate,
          _nodeRun('nr-1', NodeRunStatus.running));
      controller.onNodeRunState('t-session', 'run-2', PipelineKind.update,
          _nodeRun('nr-2', NodeRunStatus.running, runId: 'run-2'));

      expect(controller.activities, hasLength(2));
      expect(controller.forBranch('t-login')!.kindLabel, 'Integrate');
      expect(controller.forBranch('t-session')!.kindLabel, 'Update');

      controller.onState('t-login', 'run-3', PipelineKind.integrate,
          RunState.running);
      expect(controller.forBranch('t-login')!.runId, 'run-3');
      expect(controller.forBranch('t-login')!.nodeRuns, isEmpty);

      controller.dispose();
    });
  });
}
