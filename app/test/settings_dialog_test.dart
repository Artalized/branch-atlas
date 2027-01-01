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

import 'package:branch_atlas/data/approval_choice.dart';
import 'package:branch_atlas/data/artalized/protocol.dart';
import 'package:branch_atlas/main.dart';
import 'package:branch_atlas/ui/settings_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  void reset() {
    for (final choice in approvalChoices.values) {
      choice.value = ApprovalMode.whenUnsure;
    }
  }

  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(reset);

  testWidgets('update and integrate each remember when to ask', (tester) async {
    await tester.pumpWidget(atlasMaterialApp(home: const SettingsDialog()));
    await tester.tap(find.text('Never').first);
    await tester.tap(find.text('Always').last);
    await tester.pump();

    expect(approvalFor(PipelineKind.update), ApprovalMode.never);
    expect(approvalFor(PipelineKind.integrate), ApprovalMode.always);

    reset();
    await loadApprovalChoices();
    expect(approvalFor(PipelineKind.update), ApprovalMode.never);
    expect(approvalFor(PipelineKind.integrate), ApprovalMode.always);
  });

  test('an unknown stored choice counts as the default', () async {
    SharedPreferences.setMockInitialValues({'atlas.approval.update': 'maybe'});
    await loadApprovalChoices();
    expect(approvalFor(PipelineKind.update), ApprovalMode.whenUnsure);
  });
}
