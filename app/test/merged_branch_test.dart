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
import 'package:branch_atlas/data/topology_config.dart';
import 'package:branch_atlas/theme/atlas_theme.dart';
import 'package:branch_atlas/ui/branch_sidebar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/merged_branch.dart';

void main() {
  Future<void> show(WidgetTester tester, Widget child) =>
      tester.pumpWidget(MaterialApp(
        theme: buildAtlasTheme(Brightness.dark),
        home: Scaffold(body: child),
      ));

  testWidgets('a merged branch offers its deletion and no action',
      (tester) async {
    await show(tester, mergedInspector());
    expect(find.text('Already merged'), findsOneWidget);
    expect(find.textContaining('Update from'), findsNothing);
    expect(find.textContaining('Integrate into'), findsNothing);

    await show(tester, mergedInspector(merged: false));
    expect(find.text('Already merged'), findsNothing);
    expect(find.textContaining('Update from'), findsOneWidget);
  });

  testWidgets('the copied command quotes the branch name', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    await show(tester, mergedInspector(name: "fix/a&b's"));
    await tester.tap(find.byTooltip('Copy the command'));
    expect(copied, r"git branch -D 'fix/a&b'\''s'");
  });

  testWidgets('the branch list names it instead of its counts', (tester) async {
    await show(
      tester,
      BranchSidebar(
        branches: [mergedBranch()],
        config: AtlasConfig.demo(),
        query: '',
        selectedId: null,
        onQuery: (_) {},
        onSelect: (_) {},
        onCleanUp: () {},
      ),
    );
    expect(find.text('merged'), findsOneWidget);
    expect(find.text('↓12'), findsNothing);
  });

  test('the mark survives the wire, and an older pack sends none', () {
    final wire = branchToWire(mergedBranch());
    expect(branchFromWire(wire).merged, isTrue);
    expect(branchFromWire(wire..remove('merged')).merged, isFalse);
  });
}
