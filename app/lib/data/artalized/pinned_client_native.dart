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

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// A client that accepts the certificate with the SHA-256 fingerprint
/// [certificate] and no other, whoever signed it and whatever host it names.
HttpClient _pinnedClient(String certificate) =>
    // Without trusted roots, every certificate goes through the callback.
    HttpClient(context: SecurityContext(withTrustedRoots: false))
      // It is the person's own computer, which a web proxy cannot reach.
      ..findProxy = ((_) => 'DIRECT')
      ..badCertificateCallback = (presented, _, _) =>
          base64Url
              .encode(sha256.convert(presented.der).bytes)
              .replaceAll('=', '') ==
          certificate;

http.Client pinnedHttpClient(String certificate) =>
    IOClient(_pinnedClient(certificate));

WebSocketChannel connectPinned(Uri url, String certificate) =>
    IOWebSocketChannel.connect(url, customClient: _pinnedClient(certificate));
