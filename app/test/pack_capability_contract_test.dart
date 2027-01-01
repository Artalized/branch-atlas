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

import 'dart:async';

import 'package:branch_atlas/data/artalized/fake_artalized_socket.dart';
import 'package:branch_atlas/data/artalized/protocol.dart';
import 'package:branch_atlas/data/artalized/transport.dart';
import 'package:branch_atlas/data/artalized/websocket_git_provider.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/load_commits.dart';

/// A transport decorator that fails the moment two invocations of the same
/// capability are in flight at once. A `pack.query.result` carries no
/// correlation id, so two concurrent invocations of one capability would
/// produce two indistinguishable replies: the read binding must never create
/// that ambiguity.
class _CorrelationGuardTransport implements ArtalizedTransport {
  _CorrelationGuardTransport(this._inner, this.violations) {
    _messages = _inner.messages.map(_observe).asBroadcastStream();
  }

  final ArtalizedTransport _inner;
  final List<String> violations;
  final Set<String> _outstanding = {};
  late final Stream<Map<String, dynamic>> _messages;

  Map<String, dynamic> _observe(Map<String, dynamic> message) {
    if (message['type'] == Verbs.packQueryResult) {
      _outstanding.remove(message['capability'] as String);
    }
    return message;
  }

  @override
  Stream<Map<String, dynamic>> get messages => _messages;

  @override
  void send(Map<String, dynamic> message) {
    if (message['type'] == Verbs.packQuery) {
      final capability = message['capability'] as String;
      if (!_outstanding.add(capability)) {
        violations.add(capability);
      }
    }
    _inner.send(message);
  }

  @override
  Future<void> close() => _inner.close();
}

/// A transport that accepts the handshake and then answers nothing, so a
/// capability invocation stays outstanding until the socket drops.
class _SilentTransport implements ArtalizedTransport {
  final StreamController<Map<String, dynamic>> _controller =
      StreamController<Map<String, dynamic>>.broadcast();

  @override
  Stream<Map<String, dynamic>> get messages => _controller.stream;

  @override
  void send(Map<String, dynamic> message) {
    if (message['type'] == Verbs.auth) {
      _controller.add({'type': Verbs.authOk, 'principal': 'addon'});
    }
  }

  void drop() => _controller.close();

  @override
  Future<void> close() async {
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}

void main() {
  group('TC-001: pack.query request envelope matches the published contract',
      () {
    test('carries the addressing triple and the wire api_version, and nothing '
        'else', () {
      expect(
        Envelopes.packQuery('proj-1', PackCapability.graph),
        {
          'type': 'pack.query',
          'api_version': 1,
          'project_id': 'proj-1',
          'pack': kBranchOpsPack,
          'capability': PackCapability.graph,
        },
      );
    });

    test('capability parameters ride in the params object', () {
      expect(
        Envelopes.packQuery(
          'proj-1',
          PackCapability.commits,
          params: {'branchId': 't-login'},
        ),
        {
          'type': 'pack.query',
          'api_version': 1,
          'project_id': 'proj-1',
          'pack': kBranchOpsPack,
          'capability': PackCapability.commits,
          'params': {'branchId': 't-login'},
        },
      );
    });

    test('no correlation id is sent — a reply is addressed by the triple', () {
      expect(
        Envelopes.packQuery('proj-1', PackCapability.graph).containsKey('id'),
        isFalse,
      );
    });
  });

  group('TC-002: subscription envelopes match the published contract', () {
    test('pack.subscribe addresses the capability and sends no params', () {
      expect(
        Envelopes.packSubscribe('proj-1', PackCapability.graphLive),
        {
          'type': 'pack.subscribe',
          'api_version': 1,
          'project_id': 'proj-1',
          'pack': kBranchOpsPack,
          'capability': PackCapability.graphLive,
        },
      );
    });

    test('pack.unsubscribe validates only the three addressing fields', () {
      expect(
        Envelopes.packUnsubscribe('proj-1', PackCapability.graphLive),
        {
          'type': 'pack.unsubscribe',
          'project_id': 'proj-1',
          'pack': kBranchOpsPack,
          'capability': PackCapability.graphLive,
        },
      );
    });
  });

  group('TC-003: a governed refusal is distinguishable from a transport error',
      () {
    test('an ungranted caller is refused with the refused taxonomy', () async {
      final socket = FakeArtalizedSocket.demo()..denyPackQueries = true;
      final provider = WebSocketGitProvider(
        transportFactory: socket.connect,
        discovery: socket.discovery,
        credential: 'addon_contract_test',
        projectId: socket.projectId,
      );

      await expectLater(
        provider.start(),
        throwsA(isA<ArtalizedRefusedException>()),
      );
      await provider.close();
    });

    test('a dropped socket is a transport error, never a refusal', () async {
      final socket = FakeArtalizedSocket.demo();
      final transport = _SilentTransport();
      final provider = WebSocketGitProvider(
        transportFactory: () => transport,
        discovery: socket.discovery,
        credential: 'addon_contract_test',
        projectId: socket.projectId,
      );

      final start = provider.start();
      await pumpEventQueue();
      transport.drop();

      await expectLater(start, throwsA(isA<ArtalizedTransportException>()));
      await provider.close();
    });
  });

  group('TC-004: the read path stays unambiguous without a correlation id', () {
    test('never puts two invocations of one capability in flight', () async {
      final socket = FakeArtalizedSocket.demo();
      final violations = <String>[];
      final provider = WebSocketGitProvider(
        transportFactory: () =>
            _CorrelationGuardTransport(socket.connect(), violations),
        discovery: socket.discovery,
        credential: 'addon_contract_test',
        projectId: socket.projectId,
      );

      await provider.start();
      // The baseline reads commits for every branch through the one `commits`
      // capability, which is exactly where a naive concurrent batch would
      // create indistinguishable replies.
      expect(provider.getGraph().branches.length, greaterThan(1));
      expect(violations, isEmpty);

      await provider.close();
    });
  });

  group('TC-005: every read resolves through the two generic verbs', () {
    test('graph, commits and config need no verb beyond pack.query and '
        'pack.subscribe', () async {
      final socket = FakeArtalizedSocket.demo();
      final sent = <Map<String, dynamic>>[];
      final provider = WebSocketGitProvider(
        transportFactory: () => _RecordingTransport(socket.connect(), sent),
        discovery: socket.discovery,
        credential: 'addon_contract_test',
        projectId: socket.projectId,
      );
      await provider.start();

      expect(provider.getGraph().branches, isNotEmpty);
      expect(
        await loadCommits(provider, provider.getGraph().branches.first.id),
        isNotEmpty,
      );
      expect(provider.getConfig().repoLabel, isNotEmpty);

      final verbs = sent.map((message) => message['type']).toSet();
      expect(verbs, {Verbs.auth, Verbs.packQuery, Verbs.packSubscribe});
      // Each of the three reads is a separately declared capability of the one
      // pack, not a discriminator on a single capability.
      final capabilities = sent
          .where((message) => message['type'] == Verbs.packQuery)
          .map((message) => message['capability'])
          .toSet();
      expect(capabilities, {
        PackCapability.graph,
        PackCapability.commits,
        PackCapability.config,
      });

      await provider.close();
    });
  });
}

/// Records every envelope sent while passing it through unchanged.
class _RecordingTransport implements ArtalizedTransport {
  _RecordingTransport(this._inner, this.sent);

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
