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
import 'package:branch_atlas/data/provider_selection.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

/// Made for this test only: `openssl req -x509 -newkey ec ... -days 3650`.
const _key = '''
-----BEGIN PRIVATE KEY-----
MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgXN3Fbtg1GI6Mg4MN
8Hrz7/ErJc2R2lCG3ED47cVuIIWhRANCAATe1psRgTbqY1BD1DpIuxe5vMTnrijj
2TZeroyeZZNOFAPb3v8cV+U5I7LO4T3SrB/ivdh3czzXB67c53HN5QTN
-----END PRIVATE KEY-----
''';
const _certificate = '''
-----BEGIN CERTIFICATE-----
MIIBgzCCASmgAwIBAgIUGN4ofbuDb2RC5VkU/hkZ71tC7VswCgYIKoZIzj0EAwIw
FzEVMBMGA1UEAwwMQnJhbmNoIEF0bGFzMB4XDTI2MTIyNTExNDQ1OVoXDTM2MTIy
MjExNDQ1OVowFzEVMBMGA1UEAwwMQnJhbmNoIEF0bGFzMFkwEwYHKoZIzj0CAQYI
KoZIzj0DAQcDQgAE3tabEYE26mNQQ9Q6SLsXubzE564o49k2Xq6MnmWTThQD297/
HFflOSOyzuE90qwf4r3Yd3M81weu3OdxzeUEzaNTMFEwHQYDVR0OBBYEFDwAnI2+
MEQW135Gmu84vm6HtBssMB8GA1UdIwQYMBaAFDwAnI2+MEQW135Gmu84vm6HtBss
MA8GA1UdEwEB/wQFMAMBAf8wCgYIKoZIzj0EAwIDSAAwRQIgVsWkMSJX4jkD0zmu
iboQnHLkK9MAsVQWNc8DQuRhKK8CIQDv59t6dGAYmBI13M4hP97x7K1PguM/XiZp
lY0eMnfh4w==
-----END CERTIFICATE-----
''';
const _otherCertificate = '''
-----BEGIN CERTIFICATE-----
MIIBhDCCASmgAwIBAgIUcnimGR9hZebCiZS8MsNIU6or/O0wCgYIKoZIzj0EAwIw
FzEVMBMGA1UEAwwMQnJhbmNoIEF0bGFzMB4XDTI2MTIyNTExNDQ1OVoXDTM2MTIy
MjExNDQ1OVowFzEVMBMGA1UEAwwMQnJhbmNoIEF0bGFzMFkwEwYHKoZIzj0CAQYI
KoZIzj0DAQcDQgAE6EX2+S8QTXNl9wLy7YfpR/9n6UR4vtDpt7pEYKAFnK/FqOZ3
LnveaV685/Oezi+/PtHG8OR7s6vg+VpeGFv3PqNTMFEwHQYDVR0OBBYEFP8CLd2R
xPERpZT5GYDWyurPHGRnMB8GA1UdIwQYMBaAFP8CLd2RxPERpZT5GYDWyurPHGRn
MA8GA1UdEwEB/wQFMAMBAf8wCgYIKoZIzj0EAwIDSQAwRgIhAO1ZM1ndou9GMod+
dJHQKpO53B1EoYhQYqWliyrdpkIMAiEAiuHcvvbrd7iDDRkz0WZsriU1zTeba10+
y6Ur8Tui7iY=
-----END CERTIFICATE-----
''';

String _fingerprint(String pem) {
  final body = pem.split('\n').where((line) => !line.startsWith('-')).join();
  return base64Url
      .encode(sha256.convert(base64.decode(body)).bytes)
      .replaceAll('=', '');
}

/// The check that stands between the credential and an impostor in the network,
/// over real TLS.
void main() {
  late HttpServer server;
  late List<String> requests;

  setUp(() async {
    requests = [];
    server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      SecurityContext()
        ..useCertificateChainBytes(utf8.encode(_certificate))
        ..usePrivateKeyBytes(utf8.encode(_key)),
    );
    server.listen((request) async {
      requests.add(request.uri.path);
      if (WebSocketTransformer.isUpgradeRequest(request)) {
        final socket = await WebSocketTransformer.upgrade(request);
        socket.listen((message) => socket.add(message as String));
        return;
      }
      request.response.write(jsonEncode(
          {'public_api_version': '1.0.0', 'public_api_major': 1}));
      await request.response.close();
    });
  });
  tearDown(() => server.close(force: true));

  LiveLink link(String certificate) =>
      openLiveLink(Uri.parse('wss://127.0.0.1:${server.port}'), certificate);

  test('talks to the server whose certificate the code named', () async {
    final pinned = link(_fingerprint(_certificate));
    expect((await pinned.discovery.fetch()).publicApiMajor, 1);

    final transport = pinned.transportFactory()..send({'type': 'ping'});
    expect(await transport.messages.first, {'type': 'ping'});
    await transport.close();
  });

  for (final (name, certificate) in [
    ('another certificate', _fingerprint(_otherCertificate)),
    ('no certificate', ''),
  ]) {
    test('refuses the server when the connection names $name', () async {
      final other = link(certificate);
      await expectLater(
          other.discovery.fetch(), throwsA(isA<ArtalizedTransportException>()));

      final transport = other.transportFactory()
        ..send({'type': 'auth', 'addon_token': 'secret'});
      expect(await transport.messages.toList(), isEmpty);
      expect(requests, isEmpty);
    });
  }
}
