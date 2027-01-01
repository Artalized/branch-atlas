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
import 'package:branch_atlas/ui/run_activity_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _harness(RunActivityController controller) => MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: RunActivityView(
            controller: controller,
            branchLabel: (id) => id,
          ),
        ),
      ),
    );

NodeRunEvent _nodeRun(
  String nodeRunId,
  String status, {
  String? shortId,
  String? nodeName,
}) =>
    NodeRunEvent(
      runId: 'run-1',
      nodeRunId: nodeRunId,
      status: status,
      shortId: shortId ?? nodeRunId,
      nodeName: nodeName,
    );

NodeOutputChunk _chunk(String nodeRunId, int seq, String content) =>
    NodeOutputChunk(
      runId: 'run-1',
      nodeRunId: nodeRunId,
      seq: seq,
      content: content,
    );

void main() {
  testWidgets('renders the flat list of node runs with their status',
      (tester) async {
    final controller = RunActivityController();
    await tester.pumpWidget(_harness(controller));

    controller.onNodeRunState('t-login', 'run-1', PipelineKind.integrate,
        _nodeRun('nr-tests', NodeRunStatus.running,
            shortId: 'tests', nodeName: 'Repository tests'));
    controller.onNodeRunState('t-login', 'run-1', PipelineKind.integrate,
        _nodeRun('nr-review', NodeRunStatus.completed,
            shortId: 'review', nodeName: 'AI review'));
    controller.onState(
        't-login', 'run-1', PipelineKind.integrate, RunState.running);
    await tester.pump();

    expect(find.text('Integrate t-login'), findsOneWidget);
    expect(find.text('Repository tests'), findsOneWidget);
    expect(find.text('AI review'), findsOneWidget);
    expect(find.text('Succeeded'), findsOneWidget);

    controller.dispose();
  });

  testWidgets('streamed output appends incrementally', (tester) async {
    final controller = RunActivityController();
    await tester.pumpWidget(_harness(controller));

    controller.onNodeRunState('t-login', 'run-1', PipelineKind.integrate,
        _nodeRun('nr-tests', NodeRunStatus.running, nodeName: 'tests'));
    controller.onNodeOutput('t-login', 'run-1', PipelineKind.integrate,
        _chunk('nr-tests', 0, 'Running the test suite...'));
    await tester.pump();
    expect(find.text('Running the test suite...'), findsOneWidget);

    controller.onNodeOutput('t-login', 'run-1', PipelineKind.integrate,
        _chunk('nr-tests', 1, 'All tests passed'));
    await tester.pump();
    expect(find.text('Running the test suite...'), findsOneWidget);
    expect(find.text('All tests passed'), findsOneWidget);

    controller.dispose();
  });

  testWidgets('the terminal run state shows the overall result',
      (tester) async {
    final controller = RunActivityController();
    await tester.pumpWidget(_harness(controller));

    controller.onNodeRunState('t-login', 'run-1', PipelineKind.integrate,
        _nodeRun('nr-integrate', NodeRunStatus.failed, nodeName: 'integrate'));
    controller.onState(
        't-login', 'run-1', PipelineKind.integrate, RunState.failed);
    await tester.pump();

    // The run's own chip and the node run's chip both read `failed`.
    expect(find.text('Failed'), findsNWidgets(2));

    controller.dispose();
  });

  testWidgets('a completed run folds to its header, and can be dismissed',
      (tester) async {
    final controller = RunActivityController();
    await tester.pumpWidget(_harness(controller));
    controller.onNodeRunState('t-login', 'run-1', PipelineKind.integrate,
        _nodeRun('nr-review', NodeRunStatus.completed, nodeName: 'AI review'));
    await tester.pump();
    expect(find.text('AI review'), findsOneWidget);
    expect(find.byTooltip('Dismiss run'), findsNothing);

    controller.onState(
        't-login', 'run-1', PipelineKind.integrate, RunState.completed);
    await tester.pump();
    expect(find.text('AI review'), findsNothing);

    await tester.tap(find.byTooltip('Show steps'));
    await tester.pump();
    expect(find.text('AI review'), findsOneWidget);

    await tester.tap(find.byTooltip('Dismiss run'));
    await tester.pump();
    // A late frame does not bring the run back.
    controller.onNodeRunState('t-login', 'run-1', PipelineKind.integrate,
        _nodeRun('nr-late', NodeRunStatus.completed));
    await tester.pump();
    expect(find.text('Integrate t-login'), findsNothing);
    expect(controller.activities, isEmpty);

    controller.dispose();
  });

  testWidgets('the human turn renders its prompt and sends a free-text answer',
      (tester) async {
    final controller = RunActivityController();
    await tester.pumpWidget(_harness(controller));

    String? answered;
    controller.onNodeRunState('t-login', 'run-1', PipelineKind.integrate,
        _nodeRun('nr-escalate', NodeRunStatus.hitlNeeded));
    controller.onHitl(
      't-login',
      'run-1',
      const HitlRequest(
        runId: 'run-1',
        nodeRunId: 'nr-escalate',
        turnIndex: 0,
        prompt: "Confidence below threshold. Choose 'proceed' or 'abort'.",
        nodeLabel: 'Human decision required',
      ),
      (response) => answered = response,
    );
    await tester.pump();

    expect(find.text('Human decision required'), findsOneWidget);
    // The options are part of the prompt text, not separate buttons bound to a
    // wire-level options array.
    expect(
      find.text("Confidence below threshold. Choose 'proceed' or 'abort'."),
      findsOneWidget,
    );

    await tester.enterText(find.byType(TextField), 'proceed');
    await tester.tap(find.text('Send'));
    await tester.pump();

    expect(answered, 'proceed');
    expect(find.byType(TextField), findsNothing);

    controller.dispose();
  });

  testWidgets('an overflowing node run shows the truncation marker',
      (tester) async {
    final controller = RunActivityController();
    await tester.pumpWidget(_harness(controller));

    controller.onNodeRunState('t-login', 'run-1', PipelineKind.integrate,
        _nodeRun('nr-tests', NodeRunStatus.running, nodeName: 'tests'));
    for (var seq = 0; seq < kNodeOutputTailChunks + 3; seq++) {
      controller.onNodeOutput('t-login', 'run-1', PipelineKind.integrate,
          _chunk('nr-tests', seq, 'line $seq'));
    }
    await tester.pump();

    expect(find.textContaining('earlier chunks'), findsOneWidget);

    controller.dispose();
  });

  testWidgets('a finished result is readable whole', (tester) async {
    final controller = RunActivityController();
    await tester.pumpWidget(_harness(controller));

    controller.onNodeRunState('t-login', 'run-1', PipelineKind.cleanUp,
        _nodeRun('nr-delete', NodeRunStatus.running, nodeName: 'delete'));
    controller.onNodeOutput(
        't-login',
        'run-1',
        PipelineKind.cleanUp,
        _chunk('nr-delete', 0,
            'Deleted feature/a-rather-long-name. To bring it back: '
            'git branch feature/a-rather-long-name 350cf9b'));
    controller.onNodeRunState('t-login', 'run-1', PipelineKind.cleanUp,
        _nodeRun('nr-delete', NodeRunStatus.completed, nodeName: 'delete'));
    await tester.pump();

    final list = find.byType(ListView);
    final position = tester
        .state<ScrollableState>(
            find.descendant(of: list, matching: find.byType(Scrollable)))
        .position;
    expect(position.maxScrollExtent, 0);

    controller.dispose();
  });

  testWidgets('a node run card keeps its own scroll state across a rebuild',
      (tester) async {
    final controller = RunActivityController();
    await tester.pumpWidget(_harness(controller));

    controller.onNodeRunState('t-login', 'run-1', PipelineKind.integrate,
        _nodeRun('nr-a', NodeRunStatus.running, nodeName: 'node a'));
    controller.onNodeRunState('t-login', 'run-1', PipelineKind.integrate,
        _nodeRun('nr-b', NodeRunStatus.running, nodeName: 'node b'));
    await tester.pump();

    final firstStates = tester.stateList(find.byType(ListView)).toList();

    // A later transition of the first node run must not rebind the second
    // card's state to a different node run.
    controller.onNodeRunState('t-login', 'run-1', PipelineKind.integrate,
        _nodeRun('nr-a', NodeRunStatus.completed, nodeName: 'node a'));
    await tester.pump();

    expect(find.text('node a'), findsOneWidget);
    expect(find.text('node b'), findsOneWidget);
    expect(tester.stateList(find.byType(ListView)).toList(), firstStates);

    controller.dispose();
  });
}
