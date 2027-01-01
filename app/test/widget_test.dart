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

import 'package:branch_atlas/data/git_provider.dart';
import 'package:branch_atlas/data/topology_config.dart';
import 'package:branch_atlas/ui/branch_node.dart';
import 'package:branch_atlas/ui/edge_painter.dart';
import 'package:branch_atlas/ui/inspector_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:branch_atlas/ui/atlas_screen.dart';

Widget _wrapNode(Branch branch,
    {bool evaluating = false,
    PulseKind pulse = PulseKind.none,
    double textScale = 1.0}) {
  return MaterialApp(
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: Scaffold(
          body: BranchNodeCard(
            branch: branch,
            typeLabel: branch.type,
            selected: false,
            evaluating: evaluating,
            pulse: pulse,
            dimmed: false,
            onTap: () {},
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('AC-001: screen renders header, node cards, and bezier edges',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final provider = MockGitProvider();
    await tester.pumpWidget(MaterialApp(
      home: AtlasScreen(provider: provider, executor: MockGitExecutor(provider)),
    ));
    await tester.pump();

    // Header
    expect(find.text('Branch Atlas'), findsOneWidget);
    expect(find.text('acme / web-platform'), findsOneWidget);

    // At least three branch node cards
    expect(
      tester.widgetList(find.byType(BranchNodeCard)).length,
      greaterThanOrEqualTo(3),
    );

    // Bezier edges are painted
    final painters = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((c) => c.painter)
        .whereType<EdgePainter>();
    expect(painters, isNotEmpty);

    // Dispose to cancel the live-sync ticker.
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('AC-002: wheel zoom-to-cursor stays within the clamp range',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final provider = MockGitProvider();
    await tester.pumpWidget(MaterialApp(
      home: AtlasScreen(provider: provider, executor: MockGitExecutor(provider)),
    ));
    await tester.pump();

    final dynamic state = tester.state(find.byType(AtlasScreen));
    // Zoom in hard, then out hard; the scale must clamp within [0.35, 2.4].
    for (var i = 0; i < 40; i++) {
      state.zoomToCursorForTest(100.0, 100.0, 1.11);
    }
    await tester.pump();
    expect(state.scaleForTest, lessThanOrEqualTo(2.4 + 1e-9));

    for (var i = 0; i < 60; i++) {
      state.zoomToCursorForTest(100.0, 100.0, 0.9);
    }
    await tester.pump();
    expect(state.scaleForTest, greaterThanOrEqualTo(0.35 - 1e-9));

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('AC-003: an evaluating node reproduces the pulse badge',
      (tester) async {
    final branch = Branch(
      id: 't-oauth',
      name: 'task/oauth-google',
      type: 'task',
      parentId: 'ms-auth',
      ahead: 7,
      behind: 2,
      strategy: 'squash',
    );
    await tester.pumpWidget(_wrapNode(branch, evaluating: true));
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('Evaluating'), findsOneWidget);
    // Breathing controller advances the frame without settling (infinite anim).
    await tester.pump(const Duration(milliseconds: 550));
    expect(find.text('Evaluating'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('AC-001: non-root node shows count chips, trunk shows none',
      (tester) async {
    final task = Branch(
      id: 't-oauth',
      name: 'task/oauth-google',
      type: 'task',
      parentId: 'ms-auth',
      ahead: 7,
      behind: 2,
      strategy: 'squash',
    );
    await tester.pumpWidget(_wrapNode(task));
    expect(find.text('↑ 7'), findsOneWidget);
    expect(find.text('↓ 2'), findsOneWidget);

    final trunk = Branch(
      id: 'master',
      name: 'master',
      type: 'master',
      parentId: null,
      ahead: 0,
      behind: 0,
      strategy: null,
    );
    await tester.pumpWidget(_wrapNode(trunk));
    expect(find.textContaining('↑'), findsNothing);
    expect(find.textContaining('↓'), findsNothing);
  });

  testWidgets(
      'node card renders without overflow at an elevated text scale and keeps '
      'its count chips visible (bug-001 regression)', (tester) async {
    final task = Branch(
      id: 't-oauth',
      name: 'task/oauth-google',
      type: 'task',
      parentId: 'ms-auth',
      ahead: 7,
      behind: 2,
      strategy: 'squash',
    );

    // 1.1 is the scale observed on the device that failed the Android
    // integration run; 1.3 guards a wider accessibility setting.
    for (final scale in <double>[1.1, 1.3, 2.0]) {
      await tester.pumpWidget(_wrapNode(task, textScale: scale));
      await tester.pump();

      expect(tester.takeException(), isNull,
          reason: 'node card overflowed at text scale $scale');
      expect(find.text('↑ 7'), findsOneWidget);
      expect(find.text('↓ 2'), findsOneWidget);
    }
  });

  testWidgets(
      'flash-clear timer coalesces: a later settle keeps its full pulse '
      'when an earlier settle is still pending (bug-003 regression)',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final provider = MockGitProvider();
    await tester.pumpWidget(MaterialApp(
      home: AtlasScreen(provider: provider, executor: MockGitExecutor(provider)),
    ));
    await tester.pump();

    final dynamic state = tester.state(find.byType(AtlasScreen));
    final branches = provider.getGraph().branches;
    final first = branches[1].id;
    final second = branches[2].id;

    // First node settles ok, then 800ms later a second node settles ok — inside
    // the first settle's 1200ms clear window.
    state.settleForTest(first);
    await tester.pump(const Duration(milliseconds: 800));
    state.settleForTest(second);
    await tester.pump();

    // 800ms after the second settle (1600ms after the first): without coalescing
    // the first settle's clear timer would have fired at 1200ms and nulled the
    // flash, cutting the second pulse short. With coalescing it is still active.
    await tester.pump(const Duration(milliseconds: 800));
    expect(state.pulseForTest(second), PulseKind.ok);

    // After the full 1200ms window from the second settle the pulse clears.
    await tester.pump(const Duration(milliseconds: 500));
    expect(state.pulseForTest(second), PulseKind.none);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'narrow (phone) layout renders the graph full-width and hosts the '
      'inspector as a bottom sheet (responsive regression)', (tester) async {
    // A 360dp-wide phone: the old fixed 360dp side inspector left the canvas
    // 0dp wide, so fitView produced a negative scale and no branches drew.
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final provider = MockGitProvider();
    await tester.pumpWidget(MaterialApp(
      home: AtlasScreen(provider: provider, executor: MockGitExecutor(provider)),
    ));
    await tester.pump(); // layout + post-frame auto-fit
    await tester.pump();

    // The graph actually renders (canvas got real width, not 0).
    expect(
      tester.widgetList(find.byType(BranchNodeCard)).length,
      greaterThanOrEqualTo(3),
    );

    final dynamic state = tester.state(find.byType(AtlasScreen));
    // Auto-fit yields a positive scale — the bug produced a negative/flipped one.
    expect(state.scaleForTest, greaterThan(0));

    // With nothing selected the inspector is absent on a narrow screen.
    expect(find.byType(InspectorPanel), findsNothing);

    // Selecting a node opens the bottom-sheet inspector.
    state.selectForTest(provider.getGraph().branches[1].id);
    await tester.pump();
    expect(find.byType(InspectorPanel), findsOneWidget);

    // Back closes an open drawer, then the inspector, and only then the app.
    tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(Drawer), findsNothing);
    expect(find.byType(InspectorPanel), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.byType(InspectorPanel), findsNothing);
    final route = ModalRoute.of(tester.element(find.byType(AtlasScreen)))!;
    expect(route.popDisposition, RoutePopDisposition.bubble);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'narrow layout: the graph scene keeps its full canvas width instead of '
      'being clamped to the viewport, so off-screen branches still render '
      '(bug-001 "right half of the canvas is empty" regression)',
      (tester) async {
    // A 360dp-wide phone. The scene SizedBox is far wider than the pane; when it
    // was a plain child of the canvas Stack, Flutter clamped it to the pane width
    // and every branch positioned past that edge (all milestones + tasks) was
    // clipped. An OverflowBox now lets it take its natural canvasSize.
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3.0; // 360dp logical wide
    addTearDown(tester.view.reset);
    final provider = MockGitProvider();
    await tester.pumpWidget(MaterialApp(
      home: AtlasScreen(provider: provider, executor: MockGitExecutor(provider)),
    ));
    await tester.pump();
    await tester.pump();

    final paneWidth =
        tester.view.physicalSize.width / tester.view.devicePixelRatio; // 360dp
    final sceneWidth = tester
        .renderObject<RenderBox>(find.byKey(const ValueKey<String>('graph-scene')))
        .size
        .width;
    // The scene must overflow the 360dp pane (the demo graph is ~1040dp wide);
    // a clamped scene would report the pane width and clip the right-hand tree.
    expect(sceneWidth, greaterThan(paneWidth));
    expect(sceneWidth, greaterThan(900));
  });

  testWidgets('on a phone, every branch opens when it is tapped',
      (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final provider = MockGitProvider();
    await tester.pumpWidget(MaterialApp(
      home: AtlasScreen(provider: provider, executor: MockGitExecutor(provider)),
    ));
    await tester.pump();
    await tester.pump();

    final dynamic state = tester.state(find.byType(AtlasScreen));
    for (final branch in provider.getGraph().branches) {
      state.centreOnForTest(branch.id);
      await tester.pump();
      await tester.tapAt(tester.getCenter(find.byKey(ValueKey(branch.id))));
      await tester.pump();
      final panel = find.byType(InspectorPanel);
      expect(panel, findsOneWidget, reason: '${branch.name} did not open');
      expect(
        find.descendant(of: panel, matching: find.byIcon(Icons.close)),
        findsOneWidget,
      );
      await tester
          .tap(find.descendant(of: panel, matching: find.byIcon(Icons.close)));
      await tester.pump();
      expect(panel, findsNothing);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a graph too large to fit opens readable, with the trunk in view',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    Branch branch(String id, String? parent) => Branch(
        id: id, name: id, type: 'task', parentId: parent, ahead: 1, behind: 0, strategy: null);
    final provider = _FixedProvider(Graph([
      branch('main', null),
      for (var index = 0; index < 100; index++) branch('task-$index', 'main'),
    ]));
    await tester.pumpWidget(MaterialApp(
      home: AtlasScreen(
        provider: provider,
        executor: MockGitExecutor(MockGitProvider()),
      ),
    ));
    await tester.pump();
    await tester.pump();

    final dynamic state = tester.state(find.byType(AtlasScreen));
    expect(state.scaleForTest, 0.6);
    final trunk = tester.getCenter(find.byKey(const ValueKey('main')));
    expect(const Rect.fromLTWH(256, 40, 1024, 200).contains(trunk), isTrue);

    // A branch outside the view comes into it from the list.
    await tester.enterText(find.byType(TextField), 'task-99');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('row-task-99')));
    await tester.pump();
    await tester.pump();
    final card = tester.getRect(find.byKey(const ValueKey('task-99')));
    expect(card.left, greaterThan(256));
    expect(card.right, lessThan(920));
    expect(card.bottom, lessThan(694));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('on a phone, the branch list opens from the toolbar',
      (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final provider = MockGitProvider();
    await tester.pumpWidget(MaterialApp(
      home: AtlasScreen(provider: provider, executor: MockGitExecutor(provider)),
    ));
    await tester.pump();
    await tester.tap(find.byTooltip('Branches'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const ValueKey('row-t-login')));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(find.byType(InspectorPanel), findsOneWidget);
    // Above the inspector, not behind it.
    final card = tester.getRect(find.byKey(const ValueKey('t-login')));
    final panel = tester.getRect(find.byType(InspectorPanel));
    expect(card.bottom, lessThan(panel.top));
    await tester.pumpWidget(const SizedBox());
  });
}

class _FixedProvider implements GitProvider {
  _FixedProvider(this._graph);

  final Graph _graph;

  @override
  Graph getGraph() => _graph;

  @override
  List<Commit> getCommits(String id) => const [];

  @override
  AtlasConfig getConfig() => AtlasConfig.demo();

  @override
  void Function() subscribe(void Function(Graph graph) listener) => () {};
}
