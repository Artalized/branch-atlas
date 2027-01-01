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

/// The one set of envelope expectations every [ArtalizedTransport] must satisfy.
///
/// The seam only pays for itself if the fake and the real socket are actually
/// interchangeable, and that is a claim about observable behavior rather than
/// about either implementation. So the expectations live here once and are run
/// twice — against [FakeArtalizedSocket] and against [WebSocketChannelTransport]
/// carrying the same fake as its server — instead of being written per
/// implementation and drifting apart.
///
/// This library imports nothing platform-bound, so the web test platform can
/// run it. Peers that need a native-only server (the in-process `HttpServer`
/// standing in for a real socket) live in their own `dart:io` library and are
/// wired up by a VM-only test.
library;

import 'package:branch_atlas/data/artalized/fake_artalized_socket.dart';
import 'package:branch_atlas/data/artalized/protocol.dart';
import 'package:branch_atlas/data/artalized/transport.dart';
import 'package:branch_atlas/data/artalized/websocket_git_provider.dart';
import 'package:branch_atlas/data/git_provider.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/load_commits.dart';

/// One transport implementation under test, together with the fake Artalized
/// server that answers it. The server is the same class in both cases, so any
/// behavioral difference the suite observes is the transport's.
abstract class ConformancePeer {
  /// The server truth both peers drive: the source of deltas and of the
  /// simulated transport drop.
  FakeArtalizedSocket get server;

  /// Open a fresh connection. Used for the initial connect and for every
  /// reconnect, so it is handed to the provider as its transport factory.
  ArtalizedTransport openTransport();

  /// Release anything the peer holds open beyond the transports themselves.
  Future<void> dispose();
}

/// Records every envelope the provider sends without altering it, so the suite
/// can pin the wire framing rather than infer it from the server's answers.
class RecordingTransport implements ArtalizedTransport {
  RecordingTransport(this._inner, this.sent);

  final ArtalizedTransport _inner;
  final List<Map<String, dynamic>> sent;

  @override
  Stream<Map<String, dynamic>> get messages => _inner.messages;

  @override
  void send(Map<String, dynamic> message) {
    sent.add(message);
    _inner.send(message);
  }

  @override
  Future<void> close() => _inner.close();
}

/// Poll [condition] until it holds. A real socket settles after an actual
/// network round trip, so the suite cannot drain the event queue once and
/// assume the peer has answered; polling is the one wait that is correct for
/// both peers.
Future<void> waitUntil(
  bool Function() condition, {
  required String reason,
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('timed out after $timeout waiting for $reason');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// Register the shared expectations for the transport [label] opens.
///
/// [openPeer] is called per test with a freshly seeded server, so no state
/// leaks between cases.
void runTransportConformance({
  required String label,
  required Future<ConformancePeer> Function(FakeArtalizedSocket server)
      openPeer,
}) {
  group('transport conformance ($label)', () {
    late FakeArtalizedSocket server;
    late ConformancePeer peer;
    late List<Map<String, dynamic>> sent;

    Future<WebSocketGitProvider> startProvider() async {
      final provider = WebSocketGitProvider(
        transportFactory: () => RecordingTransport(peer.openTransport(), sent),
        discovery: server.discovery,
        credential: 'addon_conformance_test',
        projectId: server.projectId,
        reconnectBackoff: const Duration(milliseconds: 10),
      );
      await provider.start();
      return provider;
    }

    setUp(() async {
      server = FakeArtalizedSocket.demo();
      sent = <Map<String, dynamic>>[];
      peer = await openPeer(server);
    });

    tearDown(() async {
      server.cancelAutoDrive();
      await peer.dispose();
    });

    test('connect: the baseline snapshot resolves every synchronous read',
        () async {
      final provider = await startProvider();
      addTearDown(provider.close);

      final graph = provider.getGraph();
      expect(graph.branches, isNotEmpty);
      final login = graph.branches.firstWhere((b) => b.id == 't-login');
      expect(login.name, 'task/login-form');
      // Topology arrives server-derived, so both transports must carry it
      // through untouched.
      expect(login.type, 'task');
      expect(login.parentId, isNotNull);
      expect(await loadCommits(provider, 't-login'), isNotEmpty);
      expect(provider.getConfig().repoLabel, 'acme / web-platform');
    });

    test('connect: request envelopes cross the transport unchanged', () async {
      final provider = await startProvider();
      addTearDown(provider.close);
      await loadCommits(provider, 't-login');

      Map<String, dynamic> queryFor(String capability) => sent.firstWhere(
            (m) =>
                m['type'] == Verbs.packQuery && m['capability'] == capability,
            orElse: () => fail('no pack.query for $capability in $sent'),
          );

      for (final capability in const [
        PackCapability.graph,
        PackCapability.commits,
        PackCapability.config,
      ]) {
        final query = queryFor(capability);
        expect(query['project_id'], server.projectId);
        expect(query['pack'], kBranchOpsPack);
        expect(query['capability'], capability);
        expect(query['api_version'], kPackCapabilityApiVersion);
      }

      final subscribe = sent.firstWhere(
        (m) => m['type'] == Verbs.packSubscribe,
        orElse: () => fail('no pack.subscribe in $sent'),
      );
      expect(subscribe['capability'], PackCapability.graphLive);
      expect(subscribe['pack'], kBranchOpsPack);
    });

    test('subscription: a server delta reaches the subscriber as a whole graph',
        () async {
      final provider = await startProvider();
      addTearDown(provider.close);

      final before =
          provider.getGraph().branches.firstWhere((b) => b.id == 't-oauth');
      final updates = <Graph>[];
      final unsubscribe = provider.subscribe(updates.add);
      addTearDown(unsubscribe);

      server.emitDelta('t-oauth', ahead: before.ahead + 7);
      await waitUntil(
        () =>
            updates.isNotEmpty &&
            updates.last.branches
                    .firstWhere((b) => b.id == 't-oauth')
                    .ahead ==
                before.ahead + 7,
        reason: 'the pushed delta to reach the subscriber',
      );

      // The pushed frame carries the whole graph, not just the moved branch.
      expect(updates.last.branches, hasLength(provider.getGraph().branches.length));
    });

    test('subscription: a branch deletion is carried by its omission',
        () async {
      final provider = await startProvider();
      addTearDown(provider.close);

      final updates = <Graph>[];
      final unsubscribe = provider.subscribe(updates.add);
      addTearDown(unsubscribe);

      server.removeBranch('t-oauth');
      await waitUntil(
        () =>
            updates.isNotEmpty &&
            updates.last.branches.every((b) => b.id != 't-oauth'),
        reason: 'the deletion to reach the subscriber',
      );
    });

    test('reconnect: a transport drop re-baselines from a fresh snapshot',
        () async {
      final provider = await startProvider();
      addTearDown(provider.close);

      final before = provider
          .getGraph()
          .branches
          .firstWhere((b) => b.id == 't-login')
          .ahead;

      // Drop the connection, then move server truth while disconnected, so the
      // only way the client can catch up is a fresh snapshot after reconnect —
      // no delta was deliverable.
      server.drop();
      server.emitDelta('t-login', ahead: before + 50);

      await waitUntil(
        () =>
            provider
                .getGraph()
                .branches
                .firstWhere((b) => b.id == 't-login')
                .ahead ==
            before + 50,
        reason: 're-baselined truth after reconnect',
      );
    });

    test('reconnect: every branch\'s commits load again',
        () async {
      final provider = await startProvider();
      addTearDown(provider.close);

      final branchIds =
          provider.getGraph().branches.map((b) => b.id).toList(growable: false);
      server.drop();

      await waitUntil(
        () => sent
                .where((m) =>
                    m['type'] == Verbs.packQuery &&
                    m['capability'] == PackCapability.graph)
                .length >=
            2,
        reason: 'a second baseline snapshot after reconnect',
      );
      await waitUntil(
        () => branchIds.every((id) => provider.getCommits(id).isNotEmpty),
        reason: 'commits repopulated for every branch',
      );
    });
  });
}
