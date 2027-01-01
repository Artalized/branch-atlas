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

@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:branch_atlas/data/artalized/protocol.dart';
import 'package:branch_atlas/data/live_backend_config.dart';
import 'package:branch_atlas/data/provider_selection.dart';
import 'package:flutter_test/flutter_test.dart';

/// How a start on the live backend fails over a real socket. The connect screen
/// words these; `connect_screen_test.dart` covers that against the fake server.
void main() {
  late HttpServer server;
  late List<String> requests;
  late int advertisedMajor;
  late String url;
  const credential = 'secret-credential-value';

  setUp(() async {
    requests = [];
    advertisedMajor = kArtalizedApiMajor;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    url = 'ws://127.0.0.1:${server.port}/ws';
    server.listen((request) {
      if (request.uri.path != '/api') {
        // Not the WebSocket path: a wrong address on the right host.
        request.response.statusCode = HttpStatus.notFound;
        request.response.close();
        return;
      }
      requests.add('${request.method} ${request.uri.path}');
      request.response.write(jsonEncode({
        'public_api_version': '$advertisedMajor.0.0',
        'public_api_major': advertisedMajor,
      }));
      request.response.close();
    });
  });
  tearDown(() => server.close(force: true));

  Future<ProviderBundle> start() => selectBackend(
        GitBackend.live,
        liveConfig: LiveBackendConfig.parse(
          url: url,
          credential: credential,
          projectId: 'acme-web-platform',
        ),
      );

  test('reports a server without a WebSocket there as unreachable', () async {
    await expectLater(
      start(),
      throwsA(isA<ArtalizedTransportException>().having(
          (error) => '$error', 'text', isNot(contains(credential)))),
    );
    expect(requests, ['GET /api']);
  });

  test('reports an incompatible server as such', () async {
    advertisedMajor = kArtalizedApiMajor + 1;
    await expectLater(start(), throwsA(isA<ArtalizedVersionException>()));
    expect(requests, ['GET /api']);
  });

  test('reports an unreachable endpoint as such', () async {
    await server.close(force: true);
    await expectLater(start(), throwsA(isA<ArtalizedTransportException>()));
  });
}
