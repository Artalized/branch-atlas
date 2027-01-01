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
import 'package:branch_atlas/data/failure_reason.dart';
import 'package:branch_atlas/data/git_provider.dart';
import 'package:branch_atlas/ui/atlas_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FailingExecutor implements GitExecutor {
  static const _error = ArtalizedRefusedException(
    'run_failed',
    "node 'tests_failed' failed: Script node 'tests_failed' exited with code 1: "
        'aborted: 3 tests failed\n\nsee the log\n',
  );

  @override
  Future<void> integrate(String branchId) => Future.error(_error);

  @override
  Future<void> update(String branchId) => Future.error(_error);

  @override
  Future<void> cleanUp(List<String> ids) => Future.error(_error);
}

void main() {
  test('the wrapping of the engine and blank lines are left out', () {
    expect(
      failureReason(_FailingExecutor._error),
      'aborted: 3 tests failed\nsee the log',
    );
  });

  testWidgets('a failed run shows its own reason until it is dismissed',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: AtlasScreen(
        provider: MockGitProvider(),
        executor: _FailingExecutor(),
      ),
    ));
    final dynamic state = tester.state(find.byType(AtlasScreen));
    state.selectForTest('ms-auth');
    await tester.pump();
    await tester.tap(find.textContaining('Integrate into'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 30));
    expect(find.textContaining('was not integrated'), findsOneWidget);
    expect(find.textContaining('3 tests failed'), findsOneWidget);
    expect(find.textContaining('conflict'), findsNothing);

    await tester.tap(find.byTooltip('Dismiss'));
    await tester.pump();
    expect(find.textContaining('was not integrated'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
