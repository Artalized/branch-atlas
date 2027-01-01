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

/// The offline development backend is the seam's practical payoff: it is the
/// configuration a developer runs the app in every day, and it is entirely
/// transport-shaped. If the fake and the real socket were not interchangeable
/// behind [ArtalizedTransport], this backend would be the first thing to break
/// on a target the fake was never exercised on — so it is asserted on the VM
/// and in the browser alike.
@TestOn('vm || browser')
library;

import 'package:branch_atlas/data/artalized/websocket_git_executor.dart';
import 'package:branch_atlas/data/artalized/websocket_git_provider.dart';
import 'package:branch_atlas/data/git_provider.dart';
import 'package:branch_atlas/data/provider_selection.dart';
import 'package:flutter_test/flutter_test.dart';
import '../support/load_commits.dart';

import 'transport_conformance.dart';

void main() {
  group('TC-004: the fake-backed backend serves both paths on every platform',
      () {
    test('starts fully connected and binds the WebSocket read/write pair',
        () async {
      // GitBackend.webSocket is the fake-backed offline backend: the same
      // bindings the live backend uses, opened onto FakeArtalizedSocket rather
      // than onto a server.
      final bundle = await selectBackend(GitBackend.webSocket);
      addTearDown(bundle.dispose);

      expect(bundle.provider, isA<WebSocketGitProvider>());
      expect(bundle.executor, isA<WebSocketGitExecutor>());
      // The mock is the offline backend's provider; the fake-backed one must
      // not fall back to it on any platform.
      expect(bundle.provider, isNot(isA<MockGitProvider>()));
      expect(bundle.runActivity, isNotNull);
    });

    test('the read path serves the graph, commits and config', () async {
      final bundle = await selectBackend(GitBackend.webSocket);
      addTearDown(bundle.dispose);

      final graph = bundle.provider.getGraph();
      expect(graph.branches, isNotEmpty);
      final login = graph.branches.firstWhere((b) => b.id == 't-login');
      expect(login.name, 'task/login-form');
      expect(login.type, 'task');
      expect(await loadCommits(bundle.provider, 't-login'), isNotEmpty);
      expect(bundle.provider.getConfig().repoLabel, 'acme / web-platform');
    });

    test('the write path dispatches an action and reconciles server truth',
        () async {
      final bundle = await selectBackend(GitBackend.webSocket);
      addTearDown(bundle.dispose);

      final target = bundle.provider
          .getGraph()
          .branches
          .firstWhere((b) => b.id == 't-login' && b.behind > 0,
              orElse: () =>
                  bundle.provider.getGraph().branches.firstWhere((b) => b.behind > 0));

      final updates = <Graph>[];
      final unsubscribe = bundle.provider.subscribe(updates.add);
      addTearDown(unsubscribe);

      await bundle.executor.update(target.id);

      // The action is reconciled from server truth, not from a local guess:
      // the branch it targeted is no longer behind once the run has landed.
      await waitUntil(
        () => bundle.provider
                .getGraph()
                .branches
                .firstWhere((b) => b.id == target.id, orElse: () => target)
                .behind ==
            0,
        reason: 'the update to be reconciled from the run\'s truth delta',
      );
      expect(updates, isNotEmpty);
    });

    test('the offline mock backend is unaffected by the transport seam',
        () async {
      // The in-memory backend touches no transport at all; it is asserted here
      // so a regression in the seam cannot be mistaken for a mock regression.
      final bundle = await selectBackend(GitBackend.offline);
      addTearDown(bundle.dispose);

      expect(bundle.provider, isA<MockGitProvider>());
      expect(bundle.provider.getGraph().branches, isNotEmpty);
    });
  });
}
