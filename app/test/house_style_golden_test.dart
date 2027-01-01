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
import 'package:branch_atlas/data/connection_store.dart';
import 'package:branch_atlas/data/git_provider.dart';
import 'package:branch_atlas/data/provider_selection.dart';
import 'package:branch_atlas/data/run_activity.dart';
import 'package:branch_atlas/live_app.dart';
import 'package:branch_atlas/main.dart';
import 'package:branch_atlas/theme/atlas_theme.dart';
import 'package:branch_atlas/theme/theme_choice.dart';
import 'package:branch_atlas/ui/atlas_screen.dart';
import 'package:branch_atlas/ui/clean_up_dialog.dart';
import 'package:branch_atlas/ui/connect_screen.dart';
import 'package:branch_atlas/ui/run_activity_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/app_fonts.dart';
import 'support/merged_branch.dart';

/// Pixel baselines of the app in both house-style themes. Regenerate them with
/// `flutter test --update-goldens test/house_style_golden_test.dart`, and look
/// at every changed image.
void main() {
  setUpAll(loadAppFonts);

  void useView(WidgetTester tester, Size size, Brightness brightness) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    themeChoice.value = ThemeMode.values.byName(brightness.name);
    addTearDown(tester.view.reset);
    addTearDown(() => themeChoice.value = ThemeMode.system);
  }

  for (final brightness in Brightness.values) {
    final theme = brightness.name;

    Future<dynamic> pumpApp(WidgetTester tester, Size size) async {
      useView(tester, size, brightness);
      final provider = MockGitProvider();
      await tester.pumpWidget(BranchAtlasApp(
        bundle: ProviderBundle(
          provider: provider,
          executor: MockGitExecutor(provider),
        ),
      ));
      await tester.pump();
      return tester.state(find.byType(AtlasScreen));
    }

    testWidgets('atlas screen, $theme', (tester) async {
      final state = await pumpApp(tester, const Size(1440, 900));
      state.selectForTest('ms-auth');
      await tester.pump();
      await tester.pump();
      await expectLater(find.byType(AtlasScreen),
          matchesGoldenFile('goldens/atlas_screen_$theme.png'));
      await tester.pumpWidget(const SizedBox());
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('atlas screen on a phone, $theme', (tester) async {
      final state = await pumpApp(tester, const Size(412, 860));
      state.selectForTest('ms-auth');
      await tester.pump();
      await tester.pump();
      await expectLater(find.byType(AtlasScreen),
          matchesGoldenFile('goldens/atlas_phone_$theme.png'));
      await tester.pumpWidget(const SizedBox());
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    for (final (name, size, platform) in const [
      ('screen', Size(1440, 900), TargetPlatform.linux),
      ('phone', Size(360, 740), TargetPlatform.android),
    ]) {
      testWidgets('settings, $name, $theme', (tester) async {
        await pumpApp(tester, size);
        await tester.tap(find.byTooltip('Settings'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile('goldens/settings_${name}_$theme.png'));
        await tester.pumpWidget(const SizedBox());
      }, variant: TargetPlatformVariant.only(platform));
    }

    testWidgets('a merged branch, $theme', (tester) async {
      useView(tester, const Size(340, 420), brightness);
      await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildAtlasTheme(brightness),
        home: Scaffold(body: mergedInspector()),
      ));
      await expectLater(find.byType(Scaffold),
          matchesGoldenFile('goldens/merged_branch_$theme.png'));
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    for (final (name, size, platform) in const [
      ('screen', Size(720, 520), TargetPlatform.linux),
      ('phone', Size(360, 640), TargetPlatform.android),
    ]) {
      testWidgets('clean-up dialog, $name, $theme', (tester) async {
        useView(tester, size, brightness);
        await tester.pumpWidget(atlasMaterialApp(
          home: CleanUpDialog(branches: [
            mergedBranch(),
            mergedBranch(name: 'REQ-BUG-016-incidents-by-project'),
            mergedBranch(name: 'requirements', keptBecause: 'long-lived'),
            mergedBranch(
                name: 'task/login-form',
                keptBecause: 'open in /home/sam/shop/.worktrees/login-form'),
          ]),
        ));
        await tester.tap(find.text('chore/pin-tools'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await expectLater(find.byType(MaterialApp),
            matchesGoldenFile('goldens/clean_up_${name}_$theme.png'));
      }, variant: TargetPlatformVariant.only(platform));
    }

    testWidgets('actions in flight, $theme', (tester) async {
      final state = await pumpApp(tester, const Size(1440, 900));
      state.settleForTest('t-login');
      await tester.pump();
      state.settleForTest('t-stripe', error: 'merge conflict in checkout.dart');
      state.selectForTest('t-oauth');
      await tester.pump();
      await tester.pump();
      await tester.tap(find.textContaining('Integrate into'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await expectLater(find.byType(AtlasScreen),
          matchesGoldenFile('goldens/atlas_actions_$theme.png'));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    for (final (name, size, platform) in const [
      ('screen', Size(1440, 900), TargetPlatform.linux),
      ('phone', Size(412, 860), TargetPlatform.android),
    ]) {
      testWidgets('connect screen, $name, $theme', (tester) async {
        useView(tester, size, brightness);
        Future<void> pump({
          ConnectionValues build = const ConnectionValues(),
          ConnectionValues values = const ConnectionValues(),
          String? notice,
        }) =>
            tester.pumpWidget(atlasMaterialApp(
              home: ConnectScreen(
                build: build,
                values: values,
                keepsCredential: platform == TargetPlatform.android,
                connecting: false,
                notice: notice,
                onConnect: (_) {},
                scanner: platform == TargetPlatform.android
                    ? (_) async => null
                    : null,
              ),
            ));
        await pump();
        await expectLater(find.byType(ConnectScreen),
            matchesGoldenFile('goldens/connect_${name}_$theme.png'));

        const packaged = ConnectionValues(
            serverUrl: 'wss://atlas.example.com/ws',
            projectId: 'acme-web-platform');
        await pump(
          build: packaged,
          values: packaged.withCredential('credential'),
          notice: connectionFailureText(
              const ArtalizedTransportException('refused'), packaged),
        );
        await expectLater(find.byType(ConnectScreen),
            matchesGoldenFile('goldens/connect_${name}_error_$theme.png'));
      }, variant: TargetPlatformVariant.only(platform));
    }

    testWidgets('every run state, $theme', (tester) async {
      useView(tester, const Size(340, 620), brightness);
      final controller = RunActivityController();
      const states = [
        NodeRunStatus.running,
        NodeRunStatus.completed,
        NodeRunStatus.failed,
        NodeRunStatus.hitlNeeded,
        RunState.paused,
        NodeRunStatus.skipped,
        NodeRunStatus.cancelled,
        'recovering',
        RunState.pending,
      ];
      for (final state in states) {
        controller.onNodeRunState(
          'b',
          'run-1',
          PipelineKind.integrate,
          NodeRunEvent(
              runId: 'run-1',
              nodeRunId: state,
              status: state,
              nodeName: 'Node $state'),
        );
      }
      controller.onNodeOutput(
        'b',
        'run-1',
        PipelineKind.integrate,
        const NodeOutputChunk(
            runId: 'run-1',
            nodeRunId: NodeRunStatus.running,
            seq: 0,
            content: 'Running the test suite ✅'),
      );
      controller.onState(
          'b', 'run-1', PipelineKind.integrate, RunState.running);
      controller.onHitl(
        'b',
        'run-1',
        const HitlRequest(
          runId: 'run-1',
          nodeRunId: NodeRunStatus.hitlNeeded,
          turnIndex: 0,
          prompt: "Confidence below threshold. Choose 'proceed' or 'abort'.",
          nodeLabel: 'Human decision required',
        ),
        (_) {},
      );
      await tester.pumpWidget(MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildAtlasTheme(brightness),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(20),
            child: RunActivityView(
                controller: controller, branchLabel: (_) => 'login-form'),
          ),
        ),
      ));
      await expectLater(find.byType(Scaffold),
          matchesGoldenFile('goldens/run_states_$theme.png'));
      controller.dispose();
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  }
}
