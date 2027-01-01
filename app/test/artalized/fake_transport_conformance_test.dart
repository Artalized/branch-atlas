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

/// The offline half of the shared conformance suite. It needs no server
/// process and nothing platform-bound, so it is the half that runs on the web
/// test platform as well as the VM — which is what proves the expectations
/// themselves are portable and that only the peer differs.
@TestOn('vm || browser')
library;

import 'package:branch_atlas/data/artalized/fake_artalized_socket.dart';
import 'package:branch_atlas/data/artalized/transport.dart';
import 'package:flutter_test/flutter_test.dart';

import 'transport_conformance.dart';

/// The in-process peer: [FakeArtalizedSocket] implements [ArtalizedTransport]
/// directly, so there is nothing between the client and server truth.
class _FakePeer implements ConformancePeer {
  _FakePeer(this.server);

  @override
  final FakeArtalizedSocket server;

  @override
  ArtalizedTransport openTransport() => server.connect();

  @override
  Future<void> dispose() async {}
}

void main() {
  runTransportConformance(
    label: 'FakeArtalizedSocket',
    openPeer: (server) async => _FakePeer(server),
  );
}
