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

import 'package:branch_atlas/data/artalized/fake_artalized_socket.dart';
import 'package:branch_atlas/data/artalized/protocol.dart';
import 'package:branch_atlas/data/artalized/websocket_git_executor.dart';
import 'package:branch_atlas/data/artalized/websocket_git_provider.dart';
import 'package:branch_atlas/data/git_provider.dart';
import 'package:branch_atlas/ui/atlas_screen.dart';
import 'package:branch_atlas/ui/clean_up_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/merged_branch.dart';

class _MergedProvider extends MockGitProvider {
  _MergedProvider(this.merged);

  final List<Branch> merged;

  @override
  Graph getGraph() => Graph([...super.getGraph().branches, ...merged]);
}

class _RecordingExecutor implements GitExecutor {
  _RecordingExecutor({this.error});

  final Object? error;
  final List<List<String>> cleanUps = [];

  @override
  Future<void> cleanUp(List<String> ids) async {
    cleanUps.add(ids);
    if (error != null) {
      throw error!;
    }
  }

  @override
  Future<void> integrate(String id) => throw UnimplementedError();

  @override
  Future<void> update(String id) => throw UnimplementedError();
}

const _button = 'Clean up merged branches';

void main() {
  Future<void> open(WidgetTester tester, List<Branch> merged,
      _RecordingExecutor executor) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: AtlasScreen(provider: _MergedProvider(merged), executor: executor),
    ));
    await tester.pump();
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
  }

  testWidgets('deletes only what stays ticked, after the confirmation',
      (tester) async {
    final executor = _RecordingExecutor();
    await open(tester, [
      mergedBranch(name: 'a/one'),
      mergedBranch(name: 'a/two'),
      mergedBranch(name: 'requirements', keptBecause: 'long-lived'),
    ], executor);

    await tester.tap(find.text(_button));
    await settle(tester);
    expect(find.text('requirements: long-lived'), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsNWidgets(2));
    await tester.tap(find.text('a/one'));
    await tester.pump();
    expect(executor.cleanUps, isEmpty);
    await tester.tap(find.text('Delete 1 branch'));
    await settle(tester);

    expect(executor.cleanUps, [
      ['a/two']
    ]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Cancel deletes nothing', (tester) async {
    final executor = _RecordingExecutor();
    await open(tester, [mergedBranch()], executor);
    await tester.tap(find.text(_button));
    await settle(tester);
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(find.byType(CleanUpDialog), findsNothing);
    expect(executor.cleanUps, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('is offered only when there is something to delete',
      (tester) async {
    await open(tester, [mergedBranch(keptBecause: 'long-lived')],
        _RecordingExecutor());
    expect(find.text(_button), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a refusal is shown', (tester) async {
    await open(tester, [mergedBranch()],
        _RecordingExecutor(error: Exception('git refused')));
    await tester.tap(find.text(_button));
    await settle(tester);
    await tester.tap(find.text('Delete 1 branch'));
    await settle(tester);
    expect(find.text('The merged branches were not deleted'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('the run names the branches, and settles when they are gone', () async {
    final socket = FakeArtalizedSocket.demo();
    final provider = WebSocketGitProvider(
      transportFactory: socket.connect,
      discovery: socket.discovery,
      credential: 'addon_test',
      projectId: socket.projectId,
    );
    await provider.start();
    final executor = WebSocketGitExecutor(
      transportFactory: socket.connect,
      discovery: socket.discovery,
      credential: 'addon_test',
      projectId: socket.projectId,
      deltaObserver: provider,
      reBaselineTimeout: const Duration(minutes: 1),
    );
    await executor.start();

    final done = executor.cleanUp(['t-invoice', 't-index']);
    await pumpEventQueue();
    socket.completeRun(kMergedBranches);
    await done;

    final left = provider.getGraph().branches.map((branch) => branch.id);
    expect(left, isNot(contains('t-invoice')));
    expect(left, isNot(contains('t-index')));
    expect(left, contains('t-login'));
    await executor.close();
    await provider.close();
  });
}
