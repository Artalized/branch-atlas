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
import 'package:branch_atlas/data/artalized/websocket_git_provider.dart';
import 'package:branch_atlas/data/git_provider.dart';
import 'package:branch_atlas/data/topology_config.dart';
import 'package:branch_atlas/ui/branch_node.dart';
import 'package:branch_atlas/ui/inspector_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A base config no served table shares anything with, so a value reaching the
/// rendered model from here is unambiguously a compiled-in rule leaking.
AtlasConfig _compiledInConfig() => AtlasConfig(
      repoLabel: 'compiled-in',
      root: 'compiled-in-root',
      types: [
        BranchType(
          id: 'compiled-in-type',
          label: 'Compiled in',
          match: RegExp(r'^'),
          upstream: 'compiled-in-root',
          strategy: 'compiled-in-strategy',
        ),
      ],
      fallbackTypeId: 'compiled-in-type',
    );

Future<WebSocketGitProvider> _startProvider(
  FakeArtalizedSocket socket, {
  void Function(Object error)? onConnectionError,
}) async {
  final provider = WebSocketGitProvider(
    transportFactory: socket.connect,
    discovery: socket.discovery,
    credential: 'addon_live_test',
    projectId: socket.projectId,
    config: _compiledInConfig(),
    reconnectBackoff: Duration.zero,
    onConnectionError: onConnectionError,
  );
  await provider.start();
  return provider;
}

/// The served table with `release` re-pointed at the OAuth task branch and
/// moved ahead of `task`, since types are matched top to bottom. A pack
/// redeployed with this `topology.json` reclassifies `task/oauth-google` as a
/// release: a different type, a different upstream and a different strategy.
List<Map<String, dynamic>> _tableWithOauthAsRelease() {
  final release = demoTypeTable.firstWhere((type) => type['id'] == 'release');
  return [
    for (final type in demoTypeTable)
      if (type['id'] == 'task') ...[
        {...release, 'match': r'^task/oauth-'},
        type,
      ] else if (type['id'] != 'release')
        type,
  ];
}

void main() {
  group('TC-002: the WebSocket path adopts the served type table', () {
    test('getConfig().types is the served table, not the injected base',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final provider = await _startProvider(socket);

      final config = provider.getConfig();
      expect(
        config.types.map((type) => type.id),
        ['master', 'develop', 'milestone', 'task', 'release', 'hotfix'],
      );
      expect(config.fallbackTypeId, 'task');
      expect(config.types.map((type) => type.id), isNot(contains('compiled-in-type')));

      final task = config.types.firstWhere((type) => type.id == 'task');
      expect(task.label, 'Task');
      expect(task.strategy, 'squash');
      expect(task.match.hasMatch('task/login-form'), isTrue);
      // The structured upstream rule is carried verbatim, never reinterpreted.
      expect(task.upstream, isA<Map<String, dynamic>>());

      await provider.close();
    });

    test('no compiled-in rule reaches the rendered graph', () async {
      final socket = FakeArtalizedSocket.demo();
      final provider = await _startProvider(socket);

      // The base config classifies every branch as `compiled-in-type` with a
      // `compiled-in-strategy`; the rendered records show neither.
      final branches = provider.getGraph().branches;
      expect(branches, isNotEmpty);
      for (final branch in branches) {
        expect(branch.type, isNot('compiled-in-type'));
        expect(branch.strategy, isNot('compiled-in-strategy'));
      }
      expect(provider.getConfig().root, 'master');

      await provider.close();
    });
  });

  group('TC-003: the strategy label follows the server-derived strategy', () {
    testWidgets('the inspector labels the record strategy, not the branch name',
        (tester) async {
      // A name that classifies as `task` (squash) locally, carrying a
      // server-derived `merge` strategy. A client that re-classified the name
      // would render "squash & merge".
      final branch = Branch(
        id: 't-oauth',
        name: 'task/oauth-google',
        type: 'release',
        parentId: 'master',
        ahead: 3,
        behind: 0,
        strategy: 'merge',
      );
      final parent = Branch(
        id: 'master',
        name: 'master',
        type: 'master',
        parentId: null,
        ahead: 0,
        behind: 0,
        strategy: null,
      );

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: InspectorPanel(
            branch: branch,
            parent: parent,
            config: AtlasConfig.demo(),
            commits: const [],
            busy: false,
            onIntegrate: () {},
            onUpdate: () {},
            onClose: () {},
          ),
        ),
      ));

      expect(find.textContaining('merge commit'), findsOneWidget);
      expect(find.textContaining('squash & merge'), findsNothing);
    });

    testWidgets('a record without a strategy renders no strategy label',
        (tester) async {
      final branch = Branch(
        id: 't-login',
        name: 'task/login-form',
        type: 'task',
        parentId: 'master',
        ahead: 1,
        behind: 0,
        strategy: null,
      );
      final parent = Branch(
        id: 'master',
        name: 'master',
        type: 'master',
        parentId: null,
        ahead: 0,
        behind: 0,
        strategy: null,
      );

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: InspectorPanel(
            branch: branch,
            parent: parent,
            config: AtlasConfig.demo(),
            commits: const [],
            busy: false,
            onIntegrate: () {},
            onUpdate: () {},
            onClose: () {},
          ),
        ),
      ));

      expect(find.textContaining('Integrate into master'), findsOneWidget);
      for (final label in AtlasConfig.demo().strategyLabels.values) {
        expect(find.textContaining(label), findsNothing);
      }
    });
  });

  group('TC-004: a pack-side pattern change reaches the UI unrebuilt', () {
    test('an altered match pattern moves the branch, its edge and its label',
        () async {
      final socket = FakeArtalizedSocket.demo();
      final before = await _startProvider(socket);
      final oauthBefore =
          before.getGraph().branches.firstWhere((b) => b.id == 't-oauth');
      expect(oauthBefore.type, 'task');
      expect(oauthBefore.strategy, 'squash');
      expect(oauthBefore.parentId, 'ms-auth');
      expect(before.getConfig().labelForStrategy(oauthBefore.strategy),
          'squash & merge');
      await before.close();

      // The pack is redeployed with an edited pattern. The client binary is
      // unchanged: the same provider class reconnects to the same fake.
      socket.applyTopology(_tableWithOauthAsRelease(), fallbackType: 'task');

      final after = await _startProvider(socket);
      final oauthAfter =
          after.getGraph().branches.firstWhere((b) => b.id == 't-oauth');
      expect(oauthAfter.type, 'release');
      expect(oauthAfter.strategy, 'merge');
      expect(oauthAfter.parentId, 'master');
      expect(
        after.getConfig().labelForStrategy(oauthAfter.strategy),
        'merge commit',
      );
      final release =
          after.getConfig().types.firstWhere((type) => type.id == 'release');
      expect(release.label, 'Release');
      expect(release.match.hasMatch('task/oauth-google'), isTrue);
      // Every other branch keeps its classification.
      final login =
          after.getGraph().branches.firstWhere((b) => b.id == 't-login');
      expect(login.type, 'task');

      await after.close();
    });

    testWidgets('a served label rename changes the rendered type text',
        (tester) async {
      // The provider drives real timers, so its connect runs outside the
      // widget tester's fake-async zone.
      final socket = FakeArtalizedSocket.demo();
      final before = (await tester.runAsync(() => _startProvider(socket)))!;
      final branch =
          before.getGraph().branches.firstWhere((b) => b.id == 't-login');
      expect(branch.type, 'task');
      expect(before.getConfig().labelForType(branch.type), 'Task');
      await tester.pumpWidget(_renderType(before.getConfig(), branch));
      expect(find.text('Task'), findsNWidgets(2));
      await tester.runAsync(before.close);

      // Only the served label changes — same patterns, same client binary.
      socket.applyTopology(
        [
          for (final type in demoTypeTable)
            if (type['id'] == 'task')
              {...type, 'label': 'Feature'}
            else
              type,
        ],
        fallbackType: 'task',
      );

      final after = (await tester.runAsync(() => _startProvider(socket)))!;
      final renamed =
          after.getGraph().branches.firstWhere((b) => b.id == 't-login');
      expect(renamed.type, 'task');
      await tester.pumpWidget(_renderType(after.getConfig(), renamed));
      expect(find.text('Feature'), findsNWidgets(2));
      expect(find.text('Task'), findsNothing);

      await tester.runAsync(after.close);
    });
  });

  group('a served type the client cannot decode never breaks the connection',
      () {
    test('an uncompilable pattern is reported and the rest is adopted',
        () async {
      final socket = FakeArtalizedSocket.demo();
      // Valid to Python `re`, not to Dart `RegExp`.
      socket.applyTopology(
        [
          for (final type in demoTypeTable)
            if (type['id'] == 'milestone')
              {...type, 'match': r'^milestone/(?P<name>.+)$'}
            else
              type,
        ],
        fallbackType: 'task',
      );

      final errors = <Object>[];
      final provider = await _startProvider(socket, onConnectionError: errors.add);

      final config = provider.getConfig();
      expect(
        config.types.map((type) => type.id),
        ['master', 'develop', 'milestone', 'task', 'release', 'hotfix'],
      );
      expect(config.types.map((type) => type.id),
          isNot(contains('compiled-in-type')));
      final milestone =
          config.types.firstWhere((type) => type.id == 'milestone');
      expect(milestone.label, 'Milestone');
      expect(milestone.match.hasMatch('milestone/v2-auth'), isFalse);
      expect(errors, hasLength(1));
      expect(errors.single.toString(), contains('milestone'));
      // The graph still came through; the server-derived records are unharmed.
      expect(provider.getGraph().branches, isNotEmpty);

      await provider.close();
    });

    test('a malformed entry is dropped rather than thrown', () {
      final errors = <Object>[];
      final types = AtlasConfig.typesFromWire(
        [
          {'id': 'task', 'label': 'Task', 'match': r'^task/'},
          'not-an-object',
          {'label': 'No id', 'match': r'^x/'},
        ],
        onError: errors.add,
      );

      expect(types.map((type) => type.id), ['task']);
      expect(errors, hasLength(2));
    });
  });
}

/// Renders both type-label surfaces (node card and inspector) for [branch]
/// against [config], so a served label rename is asserted where it is shown.
Widget _renderType(AtlasConfig config, Branch branch) {
  return MaterialApp(
    home: Scaffold(
      body: Column(
        children: [
          BranchNodeCard(
            branch: branch,
            typeLabel: config.labelForType(branch.type),
            selected: false,
            evaluating: false,
            pulse: PulseKind.none,
            dimmed: false,
            onTap: () {},
          ),
          Expanded(
            child: InspectorPanel(
              branch: branch,
              parent: null,
              config: config,
              commits: const [],
              busy: false,
              onIntegrate: () {},
              onUpdate: () {},
              onClose: () {},
            ),
          ),
        ],
      ),
    ),
  );
}
